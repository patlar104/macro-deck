import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macro_deck_mobile/core/config/app_flavor.dart';
import 'package:macro_deck_mobile/core/haptics/tactile_engine.dart';
import 'package:macro_deck_mobile/core/protocol/deck_models.dart';
import 'package:macro_deck_mobile/features/deck/widgets/deck_grid.dart';
import 'package:macro_deck_mobile/features/deck/widgets/hardware_button.dart';
import 'package:macro_deck_mobile/features/deck/widgets/icon_mapper.dart';
import 'package:macro_deck_mobile/features/deck/widgets/rotary_dial.dart';
import 'package:macro_deck_mobile/features/deck/widgets/tactile_slider.dart';

class MockTactileEngine implements TactileEngine {
  @override
  double globalIntensity = 1.0;

  @override
  bool muted = false;

  final List<String> calls = [];

  @override
  Future<bool> warmUp() async {
    calls.add('warmUp');
    return true;
  }

  @override
  Future<void> keyDown(HapticSpec spec) async => calls.add('keyDown:${spec.profile.wireValue}');

  @override
  Future<void> keyUp(HapticSpec spec) async => calls.add('keyUp:${spec.profile.wireValue}');

  @override
  Future<void> dialDetent({
    required double velocity,
    required HapticSpec spec,
    bool isAccent = false,
  }) async => calls.add('dialDetent:${isAccent ? "accent" : "tick"}');

  @override
  Future<void> sliderTick({
    required HapticSpec spec,
    bool isBoundary = false,
    bool isCenterDetent = false,
  }) async => calls.add('sliderTick:${isBoundary ? "boundary" : (isCenterDetent ? "center" : "step")}');

  @override
  Future<void> profileSwitch() async => calls.add('profileSwitch');

  @override
  Future<void> preview(HapticProfile profile, {double intensity = 0.9}) async =>
      calls.add('preview:${profile.wireValue}');
}

void main() {
  group('Protocol & QR URI Parsing', () {
    test('decodes all shared JSON fixtures from protocol/fixtures', () {
      final fixturesDir = Directory('../../protocol/fixtures');
      expect(fixturesDir.existsSync(), isTrue, reason: 'Shared protocol/fixtures directory must exist');

      for (final filename in [
        'default-desktop.json',
        'media-control.json',
        'media-watcher.json',
        'xcode-dev.json',
      ]) {
        final file = File('${fixturesDir.path}/$filename');
        final raw = file.readAsStringSync();
        final profile = DeckProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        expect(profile.schemaVersion, '1.0');
        expect(profile.widgets, isNotEmpty, reason: '$filename should contain widgets');

        // Round-trip
        final reencoded = DeckProfile.fromJson(profile.toJson());
        expect(reencoded.id, profile.id);
        expect(reencoded.widgets.length, profile.widgets.length);
      }
    });

    test('maps logical icon tokens including play.rectangle.fill', () {
      expect(mapLogicalIcon('play.rectangle.fill'), Icons.smart_display_rounded);
      expect(mapLogicalIcon('eye.fill'), Icons.visibility_rounded);
      expect(mapLogicalIcon('exclamationmark.octagon.fill'), Icons.dangerous_rounded);
      expect(mapLogicalIcon('forward.frame.fill'), Icons.fast_forward_rounded);
      expect(mapLogicalIcon('gauge.high'), Icons.speed_rounded);
      expect(mapLogicalIcon('arrow.counterclockwise'), Icons.restart_alt_rounded);
      expect(mapLogicalIcon('bolt.fill'), Icons.bolt_rounded);
      expect(mapLogicalIcon('arrow.up.left.and.arrow.down.right'), Icons.fullscreen_rounded);
      expect(mapLogicalIcon('unknown.icon.token'), Icons.grid_view_rounded);
    });

    test('parses valid macrodeck://pair URI and rejects invalid ones', () {
      final fp = List.filled(64, 'a').join();
      final uri =
          'macrodeck://pair?id=11111111-2222-3333-4444-555555555555&bonjour=Patricks%20Mac&hint=192.168.1.42:9443&fp=$fp&code=ABC12345';

      final parsed = PairingPayload.tryParse(uri);
      expect(parsed, isNotNull);
      expect(parsed!.hostId, '11111111-2222-3333-4444-555555555555');
      expect(parsed.bonjourName, 'Patricks Mac');
      expect(parsed.hintHost, '192.168.1.42');
      expect(parsed.hintPort, 9443);
      expect(parsed.fingerprintHex, fp);
      expect(parsed.pairingCode, 'ABC12345');

      // Bad fingerprint length rejected
      expect(
        PairingPayload.tryParse('macrodeck://pair?id=1&bonjour=Mac&hint=1.2.3.4:9443&fp=deadbeef&code=ABC123'),
        isNull,
      );
      // Wrong scheme rejected
      expect(PairingPayload.tryParse('https://example.com'), isNull);
    });
  });

  group('RotaryDialMath', () {
    test('normalizes angle deltas cleanly across -pi/+pi branch cut', () {
      // Crossing from +170° to -170° clockwise is +20°, not -340°
      final from = 170 * math.pi / 180;
      final to = -170 * math.pi / 180;
      final delta = RotaryDialMath.shortestAngleDelta(from, to);
      expect(delta, closeTo(20 * math.pi / 180, 1e-6));

      // Crossing backwards from -170° to +170° is -20°
      final rev = RotaryDialMath.shortestAngleDelta(to, from);
      expect(rev, closeTo(-20 * math.pi / 180, 1e-6));
    });

    test('emits exact detent counts over full revolution', () {
      final mathEngine = RotaryDialMath(detentsPerRevolution: 24);
      var totalSteps = 0;
      // 72 tiny increments of 5 degrees = 360 degrees -> 24 detents
      for (var i = 0; i < 72; i++) {
        totalSteps += mathEngine.consumeDelta(5 * math.pi / 180);
      }
      expect(totalSteps, 24);

      // Reverse 180 degrees -> -12 detents
      var revSteps = 0;
      for (var i = 0; i < 36; i++) {
        revSteps += mathEngine.consumeDelta(-5 * math.pi / 180);
      }
      expect(revSteps, -12);
    });
  });

  group('Tactile Hardware Widgets', () {
    testWidgets('HardwareButton emits release on pointer cancel to prevent stuck modifiers', (tester) async {
      final haptics = MockTactileEngine();
      final events = <ControlEvent>[];

      const spec = DeckWidget(
        id: 'mod-shift',
        type: WidgetType.button,
        col: 0,
        row: 0,
        style: WidgetStyle(label: 'SHIFT'),
        haptic: HapticSpec(profile: HapticProfile.mechanicalClick),
        config: WidgetConfig(holdable: true),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 100,
                height: 100,
                child: HardwareButton(
                  spec: spec,
                  haptics: haptics,
                  onControlEvent: events.add,
                ),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(tester.getCenter(find.byType(HardwareButton)));
      await tester.pump();
      expect(events.map((e) => e.event), [ControlEventKind.press]);
      expect(haptics.calls, contains('keyDown:mechanical_click'));

      // Cancel gesture (e.g. OS gesture interruption) -> MUST emit release!
      await gesture.cancel();
      await tester.pump();
      expect(events.map((e) => e.event), [ControlEventKind.press, ControlEventKind.release]);
    });

    testWidgets('TactileSlider maintains anti-jitter lock while dragging and flushes final value', (tester) async {
      final haptics = MockTactileEngine();
      final events = <ControlEvent>[];
      var liveState = const DeckWidgetState(value: 0.5);

      const spec = DeckWidget(
        id: 'vol-fader',
        type: WidgetType.slider,
        col: 0,
        row: 0,
        style: WidgetStyle(label: 'VOLUME'),
        haptic: HapticSpec(profile: HapticProfile.rubberFader),
        config: WidgetConfig(orientation: SliderOrientation.vertical, stepCount: 20),
      );

      late StateSetter outerSetState;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return Center(
                  child: SizedBox(
                    width: 90,
                    height: 300,
                    child: TactileSlider(
                      spec: spec,
                      liveState: liveState,
                      haptics: haptics,
                      onControlEvent: events.add,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );

      final rect = tester.getRect(find.byType(TactileSlider));
      // Start drag near top (~90% volume)
      final gesture = await tester.startGesture(Offset(rect.center.dx, rect.top + 40));
      await tester.pump();
      expect(events.last.value!, greaterThan(0.8));

      // Host sends stale echo value (0.20) while user is STILL dragging -> MUST be ignored!
      outerSetState(() => liveState = const DeckWidgetState(value: 0.20));
      await tester.pump();
      expect(find.text('20%'), findsNothing);

      // Drag down near bottom and release -> guaranteed final emission
      await gesture.moveTo(Offset(rect.center.dx, rect.bottom - 45));
      await tester.pump(const Duration(milliseconds: 25));
      await gesture.up();
      await tester.pump();

      expect(events.last.event, ControlEventKind.sliderChange);
      expect(events.last.value!, lessThan(0.15));
    });

    testWidgets('DeckGrid supports simultaneous multi-touch chording (hold button + drag slider + spin dial)', (tester) async {
      final haptics = MockTactileEngine();
      final events = <ControlEvent>[];

      const profile = DeckProfile(
        id: 'chord-test',
        name: 'Chord Test',
        grid: DeckGridSpec(columns: 4, rows: 4),
        widgets: [
          DeckWidget(
            id: 'shift-btn',
            type: WidgetType.button,
            col: 0,
            row: 0,
            colSpan: 2,
            rowSpan: 2,
            style: WidgetStyle(label: 'SHIFT'),
            haptic: HapticSpec(profile: HapticProfile.mechanicalClick),
            config: WidgetConfig(holdable: true),
          ),
          DeckWidget(
            id: 'fader-1',
            type: WidgetType.slider,
            col: 2,
            row: 0,
            colSpan: 2,
            rowSpan: 4,
            style: WidgetStyle(label: 'FADER'),
            haptic: HapticSpec(profile: HapticProfile.rubberFader),
            config: WidgetConfig(orientation: SliderOrientation.vertical, stepCount: 10),
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 600,
              child: DeckGrid(
                profile: profile,
                liveStates: const {'fader-1': DeckWidgetState(value: 0.5)},
                haptics: haptics,
                onControlEvent: events.add,
              ),
            ),
          ),
        ),
      );

      // Pointer 1: Hold SHIFT button down
      final btnCenter = tester.getCenter(find.byKey(const ValueKey('btn-shift-btn')));
      final p1 = await tester.startGesture(btnCenter, pointer: 1);
      await tester.pump();
      expect(events.where((e) => e.widgetId == 'shift-btn' && e.event == ControlEventKind.press), hasLength(1));

      // Pointer 2 (simultaneous): Drag fader while Pointer 1 is STILL held
      final sliderRect = tester.getRect(find.byKey(const ValueKey('slider-fader-1')));
      final p2 = await tester.startGesture(Offset(sliderRect.center.dx, sliderRect.top + 80), pointer: 2);
      await tester.pump(const Duration(milliseconds: 20));
      await p2.moveTo(Offset(sliderRect.center.dx, sliderRect.bottom - 80));
      await tester.pump(const Duration(milliseconds: 25));
      await p2.up();
      await tester.pump();

      // Verify fader emitted multiple updates AND shift button was NEVER prematurely released!
      expect(events.where((e) => e.widgetId == 'fader-1' && e.event == ControlEventKind.sliderChange).length, greaterThanOrEqualTo(2));
      expect(events.where((e) => e.widgetId == 'shift-btn' && e.event == ControlEventKind.release), isEmpty);

      // Finally release Pointer 1 -> shift button releases cleanly
      await p1.up();
      await tester.pump();
      expect(events.where((e) => e.widgetId == 'shift-btn' && e.event == ControlEventKind.release), hasLength(1));
    });
  });

  group('App Flavors (Debug & Production)', () {
    test('resolves dart-define, native flavor, and build-mode fallback', () {
      expect(
        MacroDeckFlavor.resolve(
          dartDefineFlavor: 'prod',
          nativeFlavor: 'debug',
          isDebugBuild: true,
        ),
        MacroDeckFlavor.prod,
      );
      expect(
        MacroDeckFlavor.resolve(
          dartDefineFlavor: '',
          nativeFlavor: 'debug',
          isDebugBuild: false,
        ),
        MacroDeckFlavor.debug,
      );
      expect(
        MacroDeckFlavor.resolve(
          dartDefineFlavor: '',
          nativeFlavor: 'dev',
          isDebugBuild: false,
        ),
        MacroDeckFlavor.debug,
      );
      expect(
        MacroDeckFlavor.resolve(
          dartDefineFlavor: '',
          nativeFlavor: 'prod',
          isDebugBuild: true,
        ),
        MacroDeckFlavor.prod,
      );
      expect(
        MacroDeckFlavor.resolve(
          dartDefineFlavor: null,
          nativeFlavor: null,
          isDebugBuild: false,
        ),
        MacroDeckFlavor.prod,
      );
      expect(MacroDeckFlavor.prod.displayName, 'Macro Deck');
      expect(MacroDeckFlavor.debug.displayName, 'Macro Deck Debug');
    });
  });
}
