import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macro_deck_mobile/core/haptics/tactile_engine.dart';
import 'package:macro_deck_mobile/core/protocol/deck_models.dart';
import 'package:macro_deck_mobile/core/storage/host_storage.dart';
import 'package:macro_deck_mobile/core/transport/bonjour_discovery.dart';
import 'package:macro_deck_mobile/core/transport/deck_transport.dart';
import 'package:macro_deck_mobile/features/deck/deck_controller.dart';
import 'package:macro_deck_mobile/features/deck/deck_screen.dart';
import 'package:macro_deck_mobile/features/deck/widgets/deck_grid.dart';
import 'package:macro_deck_mobile/features/deck/widgets/unsupported_widget_tile.dart';
import 'package:macro_deck_mobile/features/pairing/pairing_screen.dart';
import 'package:material_ui/material_ui.dart';

class _TestTactileEngine implements TactileEngine {
  @override
  double globalIntensity = 1.0;

  @override
  bool muted = false;

  @override
  Future<bool> warmUp() async => true;

  @override
  Future<void> keyDown(HapticSpec spec) async {}

  @override
  Future<void> keyUp(HapticSpec spec) async {}

  @override
  Future<void> dialDetent({
    required double velocity,
    required HapticSpec spec,
    bool isAccent = false,
  }) async {}

  @override
  Future<void> sliderTick({
    required HapticSpec spec,
    bool isBoundary = false,
    bool isCenterDetent = false,
  }) async {}

  @override
  Future<void> profileSwitch() async {}

  @override
  Future<void> preview(HapticProfile profile, {double intensity = 0.9}) async {}
}

class _InMemoryHostStorage implements HostStorage {
  PairedHost? _host;
  @override
  Future<void> clearPairedHost() async => _host = null;

  @override
  Future<String> getOrCreateClientId() async => 'test-client-id';

  @override
  Future<PairedHost?> loadPairedHost() async => _host;

  @override
  Future<void> savePairedHost(PairedHost host) async => _host = host;
}

class _FakeBonsoirDiscoveryAction extends BonsoirAction<BonsoirDiscoveryEvent>
    with ServiceResolver {
  final StreamController<BonsoirDiscoveryEvent> _controller =
      StreamController<BonsoirDiscoveryEvent>.broadcast();
  bool _ready = false;
  bool _stopped = false;

  void emitEvent(BonsoirDiscoveryEvent event) {
    if (!_controller.isClosed) {
      _controller.add(event);
    }
  }

  @override
  Stream<BonsoirDiscoveryEvent>? get eventStream => _controller.stream;

  @override
  Future<void> initialize() async {
    _ready = true;
    _stopped = false;
  }

  @override
  bool get isReady => _ready && !_stopped;

  @override
  bool get isStopped => _stopped;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {
    _stopped = true;
    await _controller.close();
  }

  @override
  FutureOr<void> resolveService(BonsoirService service) {}

  @override
  FutureOr<bool> supportsMdnsHostname() => true;
}

class _FakeBonsoirPlatform extends BonsoirPlatformInterface {
  final List<_FakeBonsoirDiscoveryAction> createdActions = [];

  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(
    BonsoirService service, {
    bool printLogs = false,
  }) {
    throw UnimplementedError();
  }

  @override
  BonsoirAction<BonsoirDiscoveryEvent> createDiscoveryAction(
    String type, {
    bool printLogs = false,
  }) {
    final action = _FakeBonsoirDiscoveryAction();
    createdActions.add(action);
    return action;
  }
}

class _StreamBackedTransport implements DeckTransport {
  final _stateController = StreamController<TransportState>.broadcast();
  final _messageController = StreamController<HostMessage>.broadcast();

  void emitMessage(HostMessage message) {
    if (!_messageController.isClosed) {
      _messageController.add(message);
    }
  }

  @override
  Stream<TransportState> get stateStream => _stateController.stream;

  @override
  Stream<HostMessage> get messages => _messageController.stream;

  @override
  Set<TransportCapability> get capabilities => const {
    TransportCapability.profileSync,
    TransportCapability.liveFeedback,
  };

  @override
  Future<PairedHost> pair({
    required PairingPayload payload,
    required String clientId,
    required String deviceName,
    required String platform,
  }) => throw UnimplementedError();

  @override
  Future<void> connectPaired({
    required PairedHost host,
    required String clientId,
    required String deviceName,
    required String platform,
  }) async {}

  @override
  Future<void> disconnect() async {}

  @override
  void sendControlEvent(ControlEvent event) {}

  @override
  void selectProfile(String profileId, {bool pin = false}) {}

  @override
  void dispose() {
    _stateController.close();
    _messageController.close();
  }
}

class _FakeDeckController extends DeckController {
  final DeckAppState initialState;
  Future<void> Function(PairingPayload payload)? onPair;

  _FakeDeckController(this.initialState, {this.onPair});

  @override
  DeckAppState build() => initialState;

  void setTestState(DeckAppState next) {
    state = next;
  }

  @override
  Future<void> pairWithPayload(PairingPayload payload) async {
    if (onPair != null) {
      await onPair!(payload);
    }
  }

  @override
  Future<void> reconnect() async {}

  @override
  Future<void> forgetPairedHost() async {}

  @override
  void selectProfile(String profileId, {bool pin = false}) {}
}

void main() {
  group('Compatibility Fixtures & Tolerant Decoding', () {
    test('decodes legacy/negotiated handshakes and future-unknown-widget compat fixture', () {
      final compatDir = Directory('../../protocol/fixtures/compat');
      expect(compatDir.existsSync(), isTrue);

      // 1. Legacy v1 pairing URI and auth.ok payloads (omitting optional metadata)
      final legacyFp = List.filled(64, 'a').join();
      final legacyUri =
          'macrodeck://pair?id=11111111-1111-4111-8111-111111111111'
          '&bonjour=Studio%20Mac&hint=192.168.1.10:9443&fp=$legacyFp&code=123456';
      final legacyPayload = PairingPayload.tryParse(legacyUri);
      expect(legacyPayload, isNotNull);
      expect(legacyPayload!.protocolVersion, 1);
      expect(legacyPayload.minProtocolVersion, 1);
      expect(legacyPayload.capabilities, isNull);

      final legacyAuthOk = HostMessage.decode(jsonEncode({
        'v': 1,
        'type': 'auth.ok',
        'hostId': '11111111-1111-4111-8111-111111111111',
        'hostName': 'Studio Mac',
      })) as AuthOkHostMessage?;
      expect(legacyAuthOk, isNotNull);
      expect(legacyAuthOk!.v, 1);
      expect(legacyAuthOk.protocolVersion, isNull);
      expect(legacyAuthOk.minProtocolVersion, isNull);
      expect(legacyAuthOk.capabilities, isNull);

      final expectedAuthOk = HostMessage.decode(jsonEncode({
        'v': 1,
        'type': 'auth.ok',
        'hostId': '11111111-1111-4111-8111-111111111111',
        'hostName': 'Studio Mac',
        'protocolVersion': 1,
        'minProtocolVersion': 1,
        'capabilities': [
          'context_switch',
          'haptic_preview',
          'live_feedback',
          'macros',
          'profile_sync',
        ],
      })) as AuthOkHostMessage?;
      expect(expectedAuthOk?.protocolVersion, 1);
      expect(expectedAuthOk?.capabilities, isNotNull);

      // 2. Negotiated multi-version pairing URI, auth.ok, and unknown future message
      final modernUri =
          'macrodeck://pair?id=11111111-1111-4111-8111-111111111111'
          '&bonjour=Studio%20Mac&hint=192.168.1.10:9443&fp=$legacyFp&code=654321'
          '&pv=2&minv=1&caps=profile_sync,context_switch,live_feedback,macros,haptic_preview,tolerant_grid';
      final modernPayload = PairingPayload.tryParse(modernUri);
      expect(modernPayload, isNotNull);
      expect(modernPayload!.protocolVersion, 2);
      expect(modernPayload.minProtocolVersion, 1);
      expect(modernPayload.capabilities, contains('tolerant_grid'));

      final negAuthOk = HostMessage.decode(jsonEncode({
        'v': 2,
        'type': 'auth.ok',
        'hostId': '11111111-1111-4111-8111-111111111111',
        'hostName': 'Studio Mac',
        'protocolVersion': 2,
        'minProtocolVersion': 1,
        'capabilities': ['live_feedback', 'profile_sync', 'tolerant_grid'],
      })) as AuthOkHostMessage?;
      expect(negAuthOk, isNotNull);
      expect(negAuthOk!.v, 2);
      expect(negAuthOk.protocolVersion, 2);
      expect(negAuthOk.capabilities, ['live_feedback', 'profile_sync', 'tolerant_grid']);

      final unknownMsg = HostMessage.decode(jsonEncode({
        'v': 2,
        'type': 'future.telemetry_batch',
        'samples': [
          {'cpu': 0.42, 'mem': 0.65},
        ],
        'extraNested': {'enabled': true},
      }));
      expect(unknownMsg, isA<UnknownHostMessage>());
      expect((unknownMsg as UnknownHostMessage).type, 'future.telemetry_batch');

      // 3. future-unknown-widget-profile.json
      final futureProfileJson = jsonDecode(
        File('${compatDir.path}/future-unknown-widget-profile.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final profile = DeckProfile.fromJson(futureProfileJson);
      expect(profile.schemaVersion, '2.0');
      expect(profile.id, 'compat-future-profile');
      expect(profile.widgets, hasLength(3));

      final unknownWidget = profile.widgets[1];
      expect(unknownWidget.id, 'unknown-xy-pad');
      expect(unknownWidget.type, WidgetType.unknown);
      expect(unknownWidget.rawType, 'xy_pad');
      expect(unknownWidget.col, 1);
      expect(unknownWidget.row, 0);
      expect(unknownWidget.colSpan, 2);
      expect(unknownWidget.rowSpan, 2);
      expect(unknownWidget.style.material, WidgetMaterial.matte);
      expect(unknownWidget.haptic.profile, HapticProfile.mechanicalClick);

      // Serialization emits rawType into 'type' without adding a 'rawType' key
      final serializedWidget = unknownWidget.toJson();
      expect(serializedWidget['type'], 'xy_pad');
      expect(serializedWidget.containsKey('rawType'), isFalse);
    });

    test('tolerates malformed payloads, unknown enums, omitted fields, and negative/zero spans without TypeError', () {
      // Non-JSON / non-map / bad v / missing required fields return null safely
      expect(HostMessage.decode('not json at all'), isNull);
      expect(HostMessage.decode('[1, 2, 3]'), isNull);
      expect(HostMessage.decode('{"v": 0, "type": "ping"}'), isNull);
      expect(HostMessage.decode('{"v": "bad", "type": "ping"}'), isNull);
      expect(HostMessage.decode('{"v": 2, "type": "profile.activate"}'), isNull);
      expect(HostMessage.decode('{"v": 2, "type": "auth.ok"}'), isNull);
      expect(HostMessage.decode('{"v": 2, "type": "pong"}'), isNull);

      // Future message with v: 2 and unknown type decodes cleanly
      final unknown = HostMessage.decode('{"v": 2, "type": "future.event", "payload": 42}');
      expect(unknown, isA<UnknownHostMessage>());

      // Profile with malformed widget entries, omitted fields, negative coords & zero spans
      final profile = DeckProfile.fromJson({
        'id': 'p1',
        'grid': {'columns': 0, 'rows': -3, 'orientation': 'folded'},
        'widgets': [
          'not-a-map',
          {'type': 'button'}, // missing id -> skipped
          {'id': '', 'type': 'button'}, // empty id -> skipped
          {
            'id': 'clamped-unknown',
            'type': 'future_fader',
            'col': -2,
            'row': -1,
            'colSpan': 0,
            'rowSpan': -4,
            'haptic': {'profile': 'unknown_haptic', 'intensity': 5.0},
          },
        ],
      });

      expect(profile.schemaVersion, '1.0');
      expect(profile.grid.columns, 1);
      expect(profile.grid.rows, 1);
      expect(profile.grid.orientation, DeckOrientation.portrait);
      expect(profile.widgets, hasLength(1));

      final w = profile.widgets.first;
      expect(w.id, 'clamped-unknown');
      expect(w.type, WidgetType.unknown);
      expect(w.rawType, 'future_fader');
      expect(w.col, 0);
      expect(w.row, 0);
      expect(w.colSpan, 1);
      expect(w.rowSpan, 1);
      expect(w.haptic.profile, HapticProfile.mechanicalClick);
      expect(w.haptic.intensity, 1.0);

      final zeroConfig = WidgetConfig.fromJson({'detentsPerRevolution': 0});
      expect(zeroConfig.detentsPerRevolution, 6);
      final negativeConfig = WidgetConfig.fromJson({'detentsPerRevolution': -5, 'stepCount': 0});
      expect(negativeConfig.detentsPerRevolution, 6);
      expect(negativeConfig.stepCount, 2);

      // PairedHost tolerant decoding & tryFromJson
      expect(PairedHost.tryFromJson('not-a-map'), isNull);
      expect(PairedHost.tryFromJson({'hostId': '', 'pinnedCertSha256': 'aa', 'deviceToken': 'bb', 'lastKnownHost': '1.2.3.4', 'lastKnownPort': 9443}), isNull);
      expect(PairedHost.tryFromJson({'hostId': 'h1', 'pinnedCertSha256': 'aa', 'deviceToken': 'bb', 'lastKnownHost': '1.2.3.4', 'lastKnownPort': 0}), isNull);

      final parsedHost = PairedHost.tryFromJson({
        'hostId': 'h1',
        'bonjourName': 123, // wrong type -> fallback
        'pinnedCertSha256': 'AABB',
        'deviceToken': 'tok',
        'lastKnownHost': '192.168.1.5',
        'lastKnownPort': 9443.0,
      });
      expect(parsedHost, isNotNull);
      expect(parsedHost!.bonjourName, 'Macro Deck Host');
      expect(parsedHost.pinnedCertSha256, 'aabb');
      expect(parsedHost.lastKnownPort, 9443);

      // PairingPayload.isProtocolCompatible
      final compatQr = PairingPayload.tryParse(
        'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=${List.filled(64, 'a').join()}&code=123456&pv=3&minv=1',
      )!;
      expect(compatQr.isProtocolCompatible(clientMin: 1, clientMax: 1), isTrue);

      final tooNewQr = PairingPayload.tryParse(
        'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=${List.filled(64, 'a').join()}&code=123456&pv=3&minv=2',
      )!;
      expect(tooNewQr.isProtocolCompatible(clientMin: 1, clientMax: 1), isFalse);
    });
  });

  group('DeckGrid & UnsupportedWidgetTile', () {
    testWidgets('renders rotary_dial with malformed detentsPerRevolution <= 0 without AssertionError', (tester) async {
      final profile = DeckProfile.fromJson({
        'id': 'dial-clamp-test',
        'name': 'Dial Clamp',
        'grid': {'columns': 4, 'rows': 4},
        'widgets': [
          {
            'id': 'bad-dial',
            'type': 'rotary_dial',
            'col': 0,
            'row': 0,
            'colSpan': 2,
            'rowSpan': 2,
            'style': {'label': 'DIAL'},
            'config': {'detentsPerRevolution': 0},
          },
          {
            'id': 'bad-slider',
            'type': 'slider',
            'col': 2,
            'row': 0,
            'colSpan': 1,
            'rowSpan': 3,
            'style': {'label': 'FADER'},
            'config': {'stepCount': 0},
          },
        ],
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 400,
              child: DeckGrid(
                profile: profile,
                liveStates: const {},
                haptics: _TestTactileEngine(),
                onControlEvent: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('DIAL'), findsOneWidget);
      expect(find.text('FADER'), findsOneWidget);
    });
    testWidgets('renders unknown widget at exact grid coordinates without shifting neighbors or firing events', (tester) async {
      final futureJson = jsonDecode(
        File('../../protocol/fixtures/compat/future-unknown-widget-profile.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final profile = DeckProfile.fromJson(futureJson);
      final events = <ControlEvent>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 400,
              child: DeckGrid(
                profile: profile,
                liveStates: const {},
                haptics: _TestTactileEngine(),
                onControlEvent: events.add,
              ),
            ),
          ),
        ),
      );

      final unknownFinder = find.byKey(const ValueKey('unknown-unknown-xy-pad'));
      final spotlightFinder = find.byKey(const ValueKey('btn-btn-known-spotlight'));
      final muteFinder = find.byKey(const ValueKey('btn-btn-known-mute'));

      expect(unknownFinder, findsOneWidget);
      expect(find.byType(UnsupportedWidgetTile), findsOneWidget);
      expect(find.text('XY_PAD'), findsOneWidget);
      expect(spotlightFinder, findsOneWidget);
      expect(muteFinder, findsOneWidget);

      // Verify exact layout geometry (pad=10, gap=8, 4x4 grid on 400x400 -> cell = (400-20-24)/4 = 89)
      final unknownRect = tester.getRect(unknownFinder);
      final spotlightRect = tester.getRect(spotlightFinder);
      final muteRect = tester.getRect(muteFinder);

      expect(spotlightRect.left, closeTo(10, 0.5));
      expect(spotlightRect.top, closeTo(10, 0.5));
      expect(unknownRect.left, closeTo(10 + 1 * (89 + 8), 0.5));
      expect(unknownRect.top, closeTo(10, 0.5));
      expect(unknownRect.width, closeTo(2 * 89 + 8, 0.5));
      expect(unknownRect.height, closeTo(2 * 89 + 8, 0.5));
      expect(muteRect.left, closeTo(10 + 3 * (89 + 8), 0.5));
      expect(muteRect.top, closeTo(10, 0.5));

      // Tapping/dragging unknown tile MUST NOT fire onControlEvent
      await tester.tap(unknownFinder, warnIfMissed: false);
      await tester.drag(unknownFinder, const Offset(20, 20), warnIfMissed: false);
      await tester.pump();
      expect(events, isEmpty);

      // Tapping sibling interactive button still fires control events
      await tester.tap(spotlightFinder);
      await tester.pump();
      expect(events.map((e) => e.widgetId), everyElement('btn-known-spotlight'));
      expect(events.map((e) => e.event), [ControlEventKind.press, ControlEventKind.release]);
    });
  });

  group('Bonjour Discovery & HostId Isolation', () {
    late BonsoirPlatformInterface originalPlatform;

    setUp(() {
      originalPlatform = BonsoirPlatformInterface.instance;
    });

    tearDown(() {
      BonsoirPlatformInterface.instance = originalPlatform;
    });

    test('resolveByHostId never cross-matches identical bonjourName across distinct hostIds (Prod 9443 vs Debug 9444)', () async {
      final fakePlatform = _FakeBonsoirPlatform();
      BonsoirPlatformInterface.instance = fakePlatform;

      final svc = BonjourDiscoveryService();
      addTearDown(svc.dispose);
      await svc.startDiscovery();

      final action = fakePlatform.createdActions.single;
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Studio Mac',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.50'],
          port: 9443,
          attributes: const {
            'id': 'prod-host-uuid',
            'v': '1',
            'pv': '1',
            'minv': '1',
            'fp': 'aaaaaaaaaaaaaaaa',
            'caps': 'profile_sync,live_feedback',
          },
        ),
      ));
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Studio Mac',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.50'],
          port: 9444,
          attributes: const {
            'id': 'debug-host-uuid',
            'v': '2',
            'pv': '2',
            'minv': '1',
            'fp': 'bbbbbbbbbbbbbbbb',
            'caps': 'profile_sync,live_feedback,tolerant_grid',
          },
        ),
      ));
      await pumpEventQueue();

      final prodResolved = await svc.resolveHostById(
        'prod-host-uuid',
        bonjourName: 'Studio Mac',
      );
      expect(prodResolved?.port, 9443);
      expect(prodResolved?.protocolVersion, 1);

      final debugResolved = await svc.resolveHostById(
        'debug-host-uuid',
        bonjourName: 'Studio Mac',
      );
      expect(debugResolved?.port, 9444);
      expect(debugResolved?.protocolVersion, 2);
      expect(debugResolved?.capabilities, ['profile_sync', 'live_feedback', 'tolerant_grid']);

      // Missing hostId MUST NOT cross-match by bonjourName!
      final missing = await svc.resolveByHostId(
        'other-host-uuid',
        bonjourName: 'Studio Mac',
        timeout: const Duration(milliseconds: 60),
      );
      expect(missing, isNull);
    });

    test('DiscoveredMacHost.isProtocolCompatible checks overlapping version bounds', () {
      const compat = DiscoveredMacHost(
        hostId: 'h1',
        bonjourName: 'Mac',
        host: '127.0.0.1',
        port: 9443,
        protocolVersion: 3,
        minProtocolVersion: 1,
      );
      expect(compat.isProtocolCompatible(clientMin: 1, clientMax: 1), isTrue);

      const tooNewHost = DiscoveredMacHost(
        hostId: 'h2',
        bonjourName: 'Mac',
        host: '127.0.0.1',
        port: 9443,
        protocolVersion: 3,
        minProtocolVersion: 2,
      );
      expect(tooNewHost.isProtocolCompatible(clientMin: 1, clientMax: 1), isFalse);
      expect(tooNewHost.isProtocolCompatible(clientMin: 1, clientMax: 2), isTrue);

      const invalidHost = DiscoveredMacHost(
        hostId: 'h3',
        bonjourName: 'Mac',
        host: '127.0.0.1',
        port: 9443,
        protocolVersion: 1,
        minProtocolVersion: 2,
      );
      expect(invalidHost.isProtocolCompatible(clientMin: 1, clientMax: 2), isFalse);
    });

    test('QR PairingPayload and Bonjour TXT align on omitted minv and reject non-positive pv/minv', () async {
      final fp = List.filled(64, 'a').join();

      // QR: pv=2 without minv defaults minProtocolVersion to pv (2), matching Bonjour TXT
      final qrV2OmittedMinv = PairingPayload.tryParse(
        'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=$fp&code=123456&pv=2',
      );
      expect(qrV2OmittedMinv, isNotNull);
      expect(qrV2OmittedMinv!.protocolVersion, 2);
      expect(qrV2OmittedMinv.minProtocolVersion, 2);
      expect(qrV2OmittedMinv.isProtocolCompatible(clientMin: 1, clientMax: 1), isFalse);
      expect(qrV2OmittedMinv.isProtocolCompatible(clientMin: 1, clientMax: 2), isTrue);

      // QR: explicit invalid pv or minv is rejected rather than silently coerced to 1
      expect(
        PairingPayload.tryParse(
          'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=$fp&code=123456&pv=0',
        ),
        isNull,
      );
      expect(
        PairingPayload.tryParse(
          'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=$fp&code=123456&pv=2&minv=0',
        ),
        isNull,
      );
      expect(
        PairingPayload.tryParse(
          'macrodeck://pair?id=h1&bonjour=Mac&hint=127.0.0.1:9443&fp=$fp&code=123456&pv=abc',
        ),
        isNull,
      );

      // Bonjour TXT: pv=2 without minv -> minv=2; pv=0 or minv=0 -> incompatible (0)
      final fakePlatform = _FakeBonsoirPlatform();
      BonsoirPlatformInterface.instance = fakePlatform;

      final svc = BonjourDiscoveryService();
      addTearDown(svc.dispose);
      await svc.startDiscovery();

      final action = fakePlatform.createdActions.single;
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'V2 Host',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.51'],
          port: 9443,
          attributes: const {'id': 'v2-no-minv', 'v': '2', 'pv': '2'},
        ),
      ));
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Zero PV Host',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.52'],
          port: 9443,
          attributes: const {'id': 'zero-pv', 'pv': '0'},
        ),
      ));
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Zero MinV Host',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.53'],
          port: 9443,
          attributes: const {'id': 'zero-minv', 'pv': '2', 'minv': '0'},
        ),
      ));
      await pumpEventQueue();

      final v2Host = await svc.resolveHostById('v2-no-minv', bonjourName: 'V2 Host');
      expect(v2Host?.protocolVersion, 2);
      expect(v2Host?.minProtocolVersion, 2);
      expect(v2Host?.isProtocolCompatible(clientMin: 1, clientMax: 1), isFalse);

      final zeroPvHost = await svc.resolveHostById('zero-pv', bonjourName: 'Zero PV Host');
      expect(zeroPvHost?.protocolVersion, 0);
      expect(zeroPvHost?.isProtocolCompatible(clientMin: 1, clientMax: 2), isFalse);

      final zeroMinvHost = await svc.resolveHostById('zero-minv', bonjourName: 'Zero MinV Host');
      expect(zeroMinvHost?.minProtocolVersion, 0);
      expect(zeroMinvHost?.isProtocolCompatible(clientMin: 1, clientMax: 2), isFalse);
    });
  });

  group('UI Error Surfacing & Safety Guards', () {
    late BonsoirPlatformInterface originalPlatform;

    setUp(() {
      originalPlatform = BonsoirPlatformInterface.instance;
    });

    tearDown(() {
      BonsoirPlatformInterface.instance = originalPlatform;
    });

    testWidgets('PairingScreen shows UPDATE REQ badge, short hostId safely, and distinct update/re-pair error copy', (tester) async {
      final fakePlatform = _FakeBonsoirPlatform();
      BonsoirPlatformInterface.instance = fakePlatform;

      final discovery = BonjourDiscoveryService();
      addTearDown(discovery.dispose);

      late _FakeDeckController fakeController;
      final initialState = DeckAppState(
        transport: const TransportState.disconnected(),
        activeProfile: buildDemoDeckProfile(),
      );

      fakeController = _FakeDeckController(
        initialState,
        onPair: (_) async {
          fakeController.setTestState(
            initialState.copyWith(
              transport: const TransportState(
                status: TransportConnectionStatus.error,
                errorCode: TransportErrorCode.protocolError,
                message: 'Incompatible protocol version — Update required.',
              ),
            ),
          );
          throw StateError('protocol_error');
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bonjourDiscoveryProvider.overrideWithValue(discovery),
            hostStorageProvider.overrideWithValue(_InMemoryHostStorage()),
            tactileEngineProvider.overrideWithValue(_TestTactileEngine()),
            deckControllerProvider.overrideWith(() => fakeController),
          ],
          child: const MaterialApp(home: PairingScreen()),
        ),
      );
      await tester.pump();

      final action = fakePlatform.createdActions.single;
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Future Mac',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.99'],
          port: 9443,
          attributes: const {'id': 'abc', 'pv': '3', 'minv': '2'},
        ),
      ));
      action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Compat Mac',
          type: '_macrodeck._tcp',
          hostAddresses: ['192.168.1.100'],
          port: 9443,
          attributes: const {'id': 'xyz', 'pv': '1', 'minv': '1'},
        ),
      ));
      await tester.pump();

      expect(find.text('UPDATE REQ'), findsOneWidget);
      expect(find.text('SCAN QR'), findsOneWidget);
      expect(find.textContaining('ID abc'), findsOneWidget);

      // Submit valid URI that triggers protocolError
      final fp = List.filled(64, 'a').join();
      final uri =
          'macrodeck://pair?id=11111111-1111-4111-8111-111111111111&bonjour=Mac&hint=127.0.0.1:9443&fp=$fp&code=123456';
      await tester.enterText(find.byType(TextField), uri);
      await tester.tap(find.widgetWithText(FilledButton, 'Pair'));
      await tester.pump();

      expect(
        find.text('Incompatible protocol version — Update Macro Deck on your Mac or mobile device.'),
        findsOneWidget,
      );

      // Now simulate tlsPinMismatch -> distinct re-pair message
      fakeController.onPair = (_) async {
        fakeController.setTestState(
          initialState.copyWith(
            transport: const TransportState(
              status: TransportConnectionStatus.error,
              errorCode: TransportErrorCode.tlsPinMismatch,
              message: 'TLS certificate mismatch — Re-pair required.',
            ),
          ),
        );
        throw StateError('tls_pin_mismatch');
      };
      await tester.tap(find.widgetWithText(FilledButton, 'Pair'));
      await tester.pump();

      expect(
        find.text('TLS certificate mismatch — Generate a fresh QR code on your Mac to re-pair.'),
        findsOneWidget,
      );
    });

    testWidgets('DeckScreen bezel surfaces distinct error messages and SettingsSheet guards short fingerprints', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final initialState = DeckAppState(
        transport: const TransportState(
          status: TransportConnectionStatus.error,
          errorCode: TransportErrorCode.protocolError,
          hostName: 'Studio Mac',
          message: 'Incompatible protocol version — Update required.',
        ),
        pairedHost: const PairedHost(
          hostId: 'h1',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: 'deadbeef',
          deviceToken: 'tok',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: 9443,
        ),
        activeProfile: buildDemoDeckProfile(),
      );
      final fakeController = _FakeDeckController(initialState);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hostStorageProvider.overrideWithValue(_InMemoryHostStorage()),
            tactileEngineProvider.overrideWithValue(_TestTactileEngine()),
            deckControllerProvider.overrideWith(() => fakeController),
          ],
          child: const MaterialApp(home: DeckScreen()),
        ),
      );
      await tester.pump();

      expect(find.text('Incompatible protocol version — Update required.'), findsOneWidget);

      // Open SettingsSheet and verify short pinnedCertSha256 renders without RangeError,
      // fatal error banner appears, and Reconnect is suppressed for fatal errors.
      await tester.tap(find.byTooltip('Deck Settings'));
      await tester.pumpAndSettle();
      expect(find.text('TLS Pin: deadbeef…'), findsOneWidget);
      expect(find.text('Incompatible protocol version — Update required.'), findsNWidgets(2));
      expect(find.text('Reconnect'), findsNothing);
      expect(find.text('Unpair'), findsOneWidget);
    });

    test('DeckAppState.copyWith clears stale activeApp when clearActiveApp is true', () {
      final initial = DeckAppState(
        transport: const TransportState.disconnected(),
        activeProfile: buildDemoDeckProfile(),
        activeApp: const ActiveAppInfo(bundleId: 'com.apple.Safari', name: 'Safari'),
      );
      final cleared = initial.copyWith(clearActiveApp: true);
      expect(cleared.activeApp, isNull);
    });

    testWidgets('DeckController ignores state.patch for unknown/omitted widgets without triggering rebuilds', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeTransport = _StreamBackedTransport();
      final fakePlatform = _FakeBonsoirPlatform();
      final originalPlatform = BonsoirPlatformInterface.instance;
      BonsoirPlatformInterface.instance = fakePlatform;
      addTearDown(() => BonsoirPlatformInterface.instance = originalPlatform);

      final discovery = BonjourDiscoveryService();
      addTearDown(discovery.dispose);

      final futureJson = jsonDecode(
        File('../../protocol/fixtures/compat/future-unknown-widget-profile.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final profile = DeckProfile.fromJson(futureJson);

      var controllerUpdates = 0;
      var deckBuilds = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bonjourDiscoveryProvider.overrideWithValue(discovery),
            hostStorageProvider.overrideWithValue(_InMemoryHostStorage()),
            tactileEngineProvider.overrideWithValue(_TestTactileEngine()),
            deckTransportFactoryProvider.overrideWithValue((_, _) => fakeTransport),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                ref.listen<DeckAppState>(deckControllerProvider, (_, _) {
                  controllerUpdates++;
                });
                final appState = ref.watch(deckControllerProvider);
                deckBuilds++;
                return Scaffold(
                  body: SizedBox(
                    width: 430,
                    height: 820,
                    child: DeckGrid(
                      profile: appState.activeProfile,
                      liveStates: appState.widgetStates,
                      haptics: _TestTactileEngine(),
                      onControlEvent: (_) {},
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // Activate profile with initialState targeting unknown widget, missing ID, and valid widget
      fakeTransport.emitMessage(
        ProfileActivateHostMessage(
          reason: 'initial_sync',
          profile: profile,
          initialState: const {
            'unknown-xy-pad': DeckWidgetState(active: true, value: 0.4),
            'omitted-widget-id': DeckWidgetState(muted: true),
            'btn-known-spotlight': DeckWidgetState(active: false),
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DeckGrid)),
      );
      final afterActivate = container.read(deckControllerProvider);
      expect(afterActivate.widgetStates.keys, ['btn-known-spotlight']);
      expect(find.byType(UnsupportedWidgetTile), findsOneWidget);

      final updatesBeforeIgnoredPatch = controllerUpdates;
      final buildsBeforeIgnoredPatch = deckBuilds;

      // Stream state.patch targeting ONLY unknown placeholder tile and omitted widget ID -> 0 updates, 0 rebuilds
      fakeTransport.emitMessage(
        const StatePatchHostMessage(
          updates: {
            'unknown-xy-pad': DeckWidgetState(value: 0.9, label: 'CHANGED'),
            'omitted-widget-id': DeckWidgetState(active: true),
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(controllerUpdates, updatesBeforeIgnoredPatch);
      expect(deckBuilds, buildsBeforeIgnoredPatch);
      expect(container.read(deckControllerProvider).widgetStates.containsKey('unknown-xy-pad'), isFalse);

      // Stream state.patch with mixed unknown + valid sibling update -> updates only valid sibling
      fakeTransport.emitMessage(
        const StatePatchHostMessage(
          updates: {
            'unknown-xy-pad': DeckWidgetState(active: true),
            'btn-known-spotlight': DeckWidgetState(active: true),
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(controllerUpdates, updatesBeforeIgnoredPatch + 1);
      expect(deckBuilds, buildsBeforeIgnoredPatch + 1);
      final afterMixedPatch = container.read(deckControllerProvider);
      expect(afterMixedPatch.widgetStates['btn-known-spotlight']?.active, isTrue);
      expect(afterMixedPatch.widgetStates.containsKey('unknown-xy-pad'), isFalse);
    });
  });
}
