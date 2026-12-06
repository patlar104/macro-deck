import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/tactile_engine.dart';
import '../../../core/protocol/deck_models.dart';
import 'icon_mapper.dart';

/// Pure deterministic polar-angle & detent accumulator for rotary encoders.
/// Extracted for direct unit-test verification of `-π/+π` wrap-around and step counting.
class RotaryDialMath {
  final int detentsPerRevolution;
  double _accumulatedRad = 0.0;

  RotaryDialMath({required this.detentsPerRevolution})
      : assert(detentsPerRevolution >= 6);

  double get stepRadians => (2 * math.pi) / detentsPerRevolution;

  /// Normalizes an angle difference across the `-π / +π` branch cut into `[-π, π]`.
  static double shortestAngleDelta(double fromRad, double toRad) {
    var delta = toRad - fromRad;
    while (delta > math.pi) {
      delta -= 2 * math.pi;
    }
    while (delta < -math.pi) {
      delta += 2 * math.pi;
    }
    return delta;
  }

  /// Feeds an angular delta (radians) and returns the number of whole detent steps crossed
  /// (`+N` clockwise, `-N` counter-clockwise, or `0`).
  int consumeDelta(double deltaRad) {
    _accumulatedRad += deltaRad;
    final step = stepRadians;
    var emitted = 0;
    while (_accumulatedRad >= step) {
      _accumulatedRad -= step;
      emitted += 1;
    }
    while (_accumulatedRad <= -step) {
      _accumulatedRad += step;
      emitted -= 1;
    }
    return emitted;
  }

  void reset() {
    _accumulatedRad = 0.0;
  }
}

/// 120Hz `CustomPainter` machined hardware rotary encoder with velocity-scaled Core Haptics
/// detents, center push-click disambiguation, and per-widget `Listener` pointer isolation.
class RotaryDial extends StatefulWidget {
  final DeckWidget spec;
  final TactileEngine haptics;
  final void Function(ControlEvent event) onControlEvent;

  const RotaryDial({
    super.key,
    required this.spec,
    required this.haptics,
    required this.onControlEvent,
  });

  @override
  State<RotaryDial> createState() => _RotaryDialState();
}

class _RotaryDialState extends State<RotaryDial> {
  late RotaryDialMath _math;
  int? _activePointerId;
  Offset? _downPos;
  double? _lastAngle;
  DateTime? _lastMoveTime;
  double _visualAngle = -math.pi / 2;
  int _totalDetentIndex = 0;
  bool _didRotate = false;
  bool _isCenterPressed = false;

  @override
  void initState() {
    super.initState();
    _math = RotaryDialMath(
      detentsPerRevolution: widget.spec.config.detentsPerRevolution,
    );
  }

  @override
  void didUpdateWidget(covariant RotaryDial oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec.config.detentsPerRevolution !=
        widget.spec.config.detentsPerRevolution) {
      _math = RotaryDialMath(
        detentsPerRevolution: widget.spec.config.detentsPerRevolution,
      );
    }
  }

  void _onPointerDown(PointerDownEvent event, Size size) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _downPos = event.localPosition;
    _didRotate = false;
    _lastMoveTime = DateTime.now();

    final center = Offset(size.width / 2, size.height / 2);
    final offset = event.localPosition - center;
    _lastAngle = math.atan2(offset.dy, offset.dx);
    _math.reset();

    if (widget.spec.config.hasCenterButton &&
        offset.distance <= math.min(size.width, size.height) * 0.30) {
      setState(() => _isCenterPressed = true);
    }
  }

  void _onPointerMove(PointerMoveEvent event, Size size) {
    if (_activePointerId != event.pointer) return;
    final center = Offset(size.width / 2, size.height / 2);
    final offset = event.localPosition - center;

    // Require minimum travel from down position before leaving tap deadzone
    if (!_didRotate && _downPos != null) {
      if ((event.localPosition - _downPos!).distance < 10.0) {
        return;
      }
      _didRotate = true;
      if (_isCenterPressed) {
        setState(() => _isCenterPressed = false);
      }
      _lastAngle = math.atan2(offset.dy, offset.dx);
      _lastMoveTime = DateTime.now();
      return;
    }

    // Ignore erratic angles right at the exact center singularity
    if (offset.distance < 12.0) return;

    final currentAngle = math.atan2(offset.dy, offset.dx);
    final prevAngle = _lastAngle ?? currentAngle;
    final delta = RotaryDialMath.shortestAngleDelta(prevAngle, currentAngle);
    _lastAngle = currentAngle;

    final now = DateTime.now();
    final dtSec = (_lastMoveTime != null
            ? now.difference(_lastMoveTime!).inMicroseconds / 1e6
            : 0.016)
        .clamp(0.004, 0.25);
    _lastMoveTime = now;

    // Normalize angular velocity (rad/s) into 0.0..1.0 for haptic intensity/sharpness scaling
    final normalizedVelocity = ((delta.abs() / dtSec) / 14.0).clamp(0.0, 1.0);

    setState(() {
      _visualAngle += delta;
    });

    final steps = _math.consumeDelta(delta);
    if (steps != 0) {
      final sign = steps > 0 ? 1 : -1;
      for (var i = 0; i < steps.abs(); i++) {
        _totalDetentIndex += sign;
        final isAccent = _totalDetentIndex % 6 == 0;
        widget.haptics.dialDetent(
          velocity: normalizedVelocity,
          spec: widget.spec.haptic,
          isAccent: isAccent,
        );
      }
      widget.onControlEvent(ControlEvent(
        widgetId: widget.spec.id,
        event: ControlEventKind.dialStep,
        delta: steps,
        velocity: double.parse(normalizedVelocity.toStringAsFixed(3)),
      ));
    }
  }

  void _onPointerEnd(int pointerId, {required bool isCancel}) {
    if (_activePointerId != pointerId) return;
    final shouldFireCenterClick =
        !isCancel && !_didRotate && widget.spec.config.hasCenterButton;

    _activePointerId = null;
    _downPos = null;
    _lastAngle = null;
    if (_isCenterPressed) {
      setState(() => _isCenterPressed = false);
    }

    if (shouldFireCenterClick) {
      widget.haptics.keyDown(
        HapticSpec(
          profile: HapticProfile.mechanicalClick,
          intensity: widget.spec.haptic.intensity,
        ),
      );
      widget.onControlEvent(ControlEvent(
        widgetId: widget.spec.id,
        event: ControlEventKind.centerPress,
      ));
      widget.onControlEvent(ControlEvent(
        widgetId: widget.spec.id,
        event: ControlEventKind.centerRelease,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = parseHexColor(widget.spec.style.accentColor);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _onPointerDown(e, size),
          onPointerMove: (e) => _onPointerMove(e, size),
          onPointerUp: (e) => _onPointerEnd(e.pointer, isCancel: false),
          onPointerCancel: (e) => _onPointerEnd(e.pointer, isCancel: true),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF14171C),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _activePointerId != null
                    ? accent.withValues(alpha: 0.75)
                    : Colors.white.withValues(alpha: 0.08),
                width: _activePointerId != null ? 1.5 : 1.0,
              ),
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _RotaryDialPainter(
                      angleRad: _visualAngle,
                      detents: widget.spec.config.detentsPerRevolution,
                      accentColor: accent,
                      isActive: _activePointerId != null,
                      isCenterPressed: _isCenterPressed,
                    ),
                  ),
                ),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 8,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.spec.style.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'Menlo',
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                          color: Colors.white,
                        ),
                      ),
                      if (widget.spec.style.sublabel != null)
                        Text(
                          widget.spec.style.sublabel!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 8,
                            color: Colors.white.withValues(alpha: 0.45),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RotaryDialPainter extends CustomPainter {
  final double angleRad;
  final int detents;
  final Color accentColor;
  final bool isActive;
  final bool isCenterPressed;

  _RotaryDialPainter({
    required this.angleRad,
    required this.detents,
    required this.accentColor,
    required this.isActive,
    required this.isCenterPressed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.45);
    final maxR = math.min(size.width, size.height * 0.78) * 0.44;
    if (maxR <= 8) return;

    // 1. Outer tick ring
    final tickPaint = Paint()..strokeCap = StrokeCap.round;
    final tickCount = detents.clamp(12, 36);
    for (var i = 0; i < tickCount; i++) {
      final theta = (i / tickCount) * 2 * math.pi - math.pi / 2;
      final isMajor = i % 6 == 0;
      final inner = maxR * (isMajor ? 0.90 : 0.94);
      final outer = maxR * 1.04;
      tickPaint
        ..color = isMajor
            ? accentColor.withValues(alpha: isActive ? 0.9 : 0.55)
            : Colors.white.withValues(alpha: 0.16)
        ..strokeWidth = isMajor ? 2.0 : 1.1;
      canvas.drawLine(
        center + Offset(math.cos(theta) * inner, math.sin(theta) * inner),
        center + Offset(math.cos(theta) * outer, math.sin(theta) * outer),
        tickPaint,
      );
    }

    // 2. Recessed dark well
    final wellRadius = maxR * 0.85;
    canvas.drawCircle(
      center,
      wellRadius,
      Paint()..color = const Color(0xFF0A0C0F),
    );

    // 3. Machined brushed knob body
    final knobRadius = maxR * (isCenterPressed ? 0.74 : 0.78);
    final knobGradient = RadialGradient(
      center: const Alignment(-0.3, -0.35),
      radius: 1.0,
      colors: const [
        Color(0xFF343A45),
        Color(0xFF20242C),
        Color(0xFF15181E),
      ],
    );
    canvas.drawCircle(
      center,
      knobRadius,
      Paint()
        ..shader = knobGradient.createShader(
          Rect.fromCircle(center: center, radius: knobRadius),
        ),
    );

    // Subtle metallic rim
    canvas.drawCircle(
      center,
      knobRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = isActive
            ? accentColor.withValues(alpha: 0.75)
            : Colors.white.withValues(alpha: 0.14),
    );

    // 4. Inner concentric grip groove
    canvas.drawCircle(
      center,
      knobRadius * 0.45,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.black.withValues(alpha: 0.45),
    );

    // 5. Rotating indicator LED notch
    final notchDist = knobRadius * 0.66;
    final notchPos = center +
        Offset(math.cos(angleRad) * notchDist, math.sin(angleRad) * notchDist);

    if (isActive) {
      canvas.drawCircle(
        notchPos,
        7.5,
        Paint()
          ..color = accentColor.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    canvas.drawCircle(
      notchPos,
      3.8,
      Paint()..color = accentColor,
    );
  }

  @override
  bool shouldRepaint(covariant _RotaryDialPainter old) =>
      old.angleRad != angleRad ||
      old.isActive != isActive ||
      old.isCenterPressed != isCenterPressed ||
      old.accentColor != accentColor;
}
