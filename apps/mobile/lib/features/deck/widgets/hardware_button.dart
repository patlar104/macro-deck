import 'dart:async';
import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/tactile_engine.dart';
import '../../../core/protocol/deck_models.dart';
import 'icon_mapper.dart';

/// Tactile physical keycap / toggle button with immediate local Core Haptics / VibrationEffect,
/// per-widget `Listener` pointer-ID isolation (allowing simultaneous multi-touch chording
/// with dials/faders), and guaranteed `release` emission on `onPointerCancel` so holdable
/// modifiers can never get stuck on macOS.
class HardwareButton extends StatefulWidget {
  final DeckWidget spec;
  final DeckWidgetState? liveState;
  final TactileEngine haptics;
  final void Function(ControlEvent event) onControlEvent;

  const HardwareButton({
    super.key,
    required this.spec,
    this.liveState,
    required this.haptics,
    required this.onControlEvent,
  });

  @override
  State<HardwareButton> createState() => _HardwareButtonState();
}

class _HardwareButtonState extends State<HardwareButton> {
  int? _activePointerId;
  bool _isPressed = false;
  Timer? _longPressTimer;

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    setState(() => _isPressed = true);

    // Immediate (<5ms) native tactile click before network round-trip
    widget.haptics.keyDown(widget.spec.haptic);

    widget.onControlEvent(ControlEvent(
      widgetId: widget.spec.id,
      event: ControlEventKind.press,
    ));

    _longPressTimer?.cancel();
    _longPressTimer = Timer(const Duration(milliseconds: 480), () {
      if (_activePointerId != null && mounted) {
        widget.haptics.keyDown(
          HapticSpec(
            profile: HapticProfile.heavyDetent,
            intensity: widget.spec.haptic.intensity,
          ),
        );
        widget.onControlEvent(ControlEvent(
          widgetId: widget.spec.id,
          event: ControlEventKind.longPress,
        ));
      }
    });
  }

  void _finishPointer(int pointerId, {required bool playReleaseHaptic}) {
    if (_activePointerId != pointerId) return;
    _activePointerId = null;
    _longPressTimer?.cancel();
    _longPressTimer = null;

    if (mounted) {
      setState(() => _isPressed = false);
    }

    if (playReleaseHaptic) {
      widget.haptics.keyUp(widget.spec.haptic);
    }

    // Always emit release on both pointerUp AND pointerCancel so holdable modifiers never stick!
    widget.onControlEvent(ControlEvent(
      widgetId: widget.spec.id,
      event: ControlEventKind.release,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final accent = parseHexColor(widget.spec.style.accentColor);
    final isActive = (widget.liveState?.active ?? false) || _isPressed;
    final label = widget.liveState?.label ?? widget.spec.style.label;
    final sublabel = widget.liveState?.sublabel ?? widget.spec.style.sublabel;

    final baseSurface = switch (widget.spec.style.material) {
      WidgetMaterial.anodized => const Color(0xFF1F232A),
      WidgetMaterial.translucent => const Color(0xFF181C22),
      WidgetMaterial.matte => const Color(0xFF1A1D23),
    };

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerUp: (e) => _finishPointer(e.pointer, playReleaseHaptic: true),
      onPointerCancel: (e) => _finishPointer(e.pointer, playReleaseHaptic: false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 55),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(top: _isPressed ? 2.5 : 0, bottom: _isPressed ? 0 : 2.5),
        decoration: BoxDecoration(
          color: const Color(0xFF0A0C0F),
          borderRadius: BorderRadius.circular(14),
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 55),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: _isPressed
                  ? [baseSurface.withValues(alpha: 0.85), const Color(0xFF121419)]
                  : [
                      Color.lerp(baseSurface, Colors.white, 0.06)!,
                      baseSurface,
                    ],
            ),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: isActive
                  ? accent.withValues(alpha: 0.85)
                  : Colors.white.withValues(alpha: 0.08),
              width: isActive ? 1.5 : 1.0,
            ),
            boxShadow: _isPressed
                ? const []
                : [
                    BoxShadow(
                      color: isActive
                          ? accent.withValues(alpha: 0.18)
                          : Colors.black.withValues(alpha: 0.55),
                      blurRadius: isActive ? 12 : 6,
                      offset: const Offset(0, 3),
                    ),
                  ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Top Hardware LED indicator bar
                AnimatedContainer(
                  duration: const Duration(milliseconds: 80),
                  width: isActive ? 28 : 18,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: isActive ? accent : accent.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(2),
                    boxShadow: isActive
                        ? [BoxShadow(color: accent.withValues(alpha: 0.85), blurRadius: 8)]
                        : const [],
                  ),
                ),
                // Icon
                if (widget.spec.style.icon != null)
                  Icon(
                    mapLogicalIcon(widget.spec.style.icon),
                    size: 22,
                    color: isActive ? Colors.white : Colors.white.withValues(alpha: 0.85),
                  ),
                // Monospace Legend
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Menlo',
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: Colors.white,
                      ),
                    ),
                    if (sublabel != null && sublabel.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          sublabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 8.5,
                            letterSpacing: 0.4,
                            color: Colors.white.withValues(alpha: 0.48),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
