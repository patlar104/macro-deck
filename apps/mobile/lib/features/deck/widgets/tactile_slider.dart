import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/tactile_engine.dart';
import '../../../core/protocol/deck_models.dart';
import 'icon_mapper.dart';

/// 120Hz `CustomPainter` physical fader/slider with:
/// - Anti-jitter interaction lock (ignores incoming `state.patch` while actively dragged)
/// - Micro-detent step ticks, optional 50% center-detent click, and heavy 0%/100% end-stop thuds
/// - 60Hz (16ms) outbound throttling with guaranteed final emission on pointer-up/cancel
/// - Per-widget `Listener` pointer-ID isolation for multi-touch chording
class TactileSlider extends StatefulWidget {
  final DeckWidget spec;
  final DeckWidgetState? liveState;
  final TactileEngine haptics;
  final void Function(ControlEvent event) onControlEvent;

  const TactileSlider({
    super.key,
    required this.spec,
    this.liveState,
    required this.haptics,
    required this.onControlEvent,
  });

  @override
  State<TactileSlider> createState() => _TactileSliderState();
}

class _TactileSliderState extends State<TactileSlider> {
  int? _activePointerId;
  double _normalizedValue = 0.5;
  int _lastStepBucket = -1;
  bool _wasAtBoundary = false;
  bool _wasAtCenter = false;
  DateTime? _lastEmitTime;

  @override
  void initState() {
    super.initState();
    _syncFromExternalIfUnlocked();
  }

  @override
  void didUpdateWidget(covariant TactileSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFromExternalIfUnlocked();
  }

  void _syncFromExternalIfUnlocked() {
    // Anti-jitter lock: never fight the user's finger while dragging
    if (_activePointerId != null) return;
    final extVal = widget.liveState?.value;
    if (extVal != null) {
      final min = widget.spec.config.min;
      final max = widget.spec.config.max;
      final span = (max - min).abs() < 1e-6 ? 1.0 : (max - min);
      _normalizedValue = ((extVal - min) / span).clamp(0.0, 1.0);
    }
  }

  double get _scaledValue {
    final min = widget.spec.config.min;
    final max = widget.spec.config.max;
    return min + _normalizedValue * (max - min);
  }

  double _positionToNormalized(Offset localPos, Size size) {
    final isHorizontal =
        widget.spec.config.orientation == SliderOrientation.horizontal;
    if (isHorizontal) {
      const pad = 22.0;
      final usable = math.max(1.0, size.width - pad * 2);
      return ((localPos.dx - pad) / usable).clamp(0.0, 1.0);
    } else {
      const topPad = 28.0;
      const bottomPad = 42.0;
      final usable = math.max(1.0, size.height - topPad - bottomPad);
      return (1.0 - ((localPos.dy - topPad) / usable)).clamp(0.0, 1.0);
    }
  }

  void _updateFromPointer(Offset localPos, Size size, {required bool forceEmit}) {
    var next = _positionToNormalized(localPos, size);

    // Gentle magnetic center detent around 0.50 if enabled
    if (widget.spec.config.centerDetent && (next - 0.5).abs() < 0.018) {
      next = 0.5;
    }

    final stepCount = widget.spec.config.stepCount.clamp(2, 100);
    final bucket = (next * stepCount).round();
    final atBoundary = next <= 0.001 || next >= 0.999;
    final atCenter = widget.spec.config.centerDetent && (next - 0.5).abs() < 0.005;

    if (atBoundary && !_wasAtBoundary) {
      widget.haptics.sliderTick(spec: widget.spec.haptic, isBoundary: true);
    } else if (atCenter && !_wasAtCenter) {
      widget.haptics.sliderTick(spec: widget.spec.haptic, isCenterDetent: true);
    } else if (bucket != _lastStepBucket && _lastStepBucket != -1) {
      widget.haptics.sliderTick(spec: widget.spec.haptic);
    }

    _wasAtBoundary = atBoundary;
    _wasAtCenter = atCenter;
    _lastStepBucket = bucket;

    if ((next - _normalizedValue).abs() > 0.0005 || forceEmit) {
      setState(() => _normalizedValue = next);
      _maybeEmit(force: forceEmit);
    }
  }

  void _maybeEmit({required bool force}) {
    final now = DateTime.now();
    if (!force &&
        _lastEmitTime != null &&
        now.difference(_lastEmitTime!).inMilliseconds < 16) {
      return;
    }
    _lastEmitTime = now;
    widget.onControlEvent(ControlEvent(
      widgetId: widget.spec.id,
      event: ControlEventKind.sliderChange,
      value: double.parse(_scaledValue.toStringAsFixed(4)),
    ));
  }

  void _onPointerDown(PointerDownEvent event, Size size) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _lastStepBucket = (_normalizedValue * widget.spec.config.stepCount).round();
    _updateFromPointer(event.localPosition, size, forceEmit: true);
  }

  void _onPointerMove(PointerMoveEvent event, Size size) {
    if (_activePointerId != event.pointer) return;
    _updateFromPointer(event.localPosition, size, forceEmit: false);
  }

  void _onPointerEnd(int pointerId) {
    if (_activePointerId != pointerId) return;
    _activePointerId = null;
    // Guaranteed final value flush on release/cancel
    _maybeEmit(force: true);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = parseHexColor(widget.spec.style.accentColor);
    final isHorizontal =
        widget.spec.config.orientation == SliderOrientation.horizontal;
    final isMuted = widget.liveState?.muted ?? false;
    final pct = (_normalizedValue * 100).round();

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _onPointerDown(e, size),
          onPointerMove: (e) => _onPointerMove(e, size),
          onPointerUp: (e) => _onPointerEnd(e.pointer),
          onPointerCancel: (e) => _onPointerEnd(e.pointer),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF14171C),
              borderRadius: BorderRadius.circular(14),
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
                    painter: _TactileSliderPainter(
                      value: _normalizedValue,
                      isHorizontal: isHorizontal,
                      accentColor: isMuted ? const Color(0xFFEF4444) : accent,
                      centerDetent: widget.spec.config.centerDetent,
                      isDragging: _activePointerId != null,
                    ),
                  ),
                ),
                if (!isHorizontal)
                  Positioned(
                    top: 6,
                    left: 4,
                    right: 4,
                    child: Text(
                      isMuted ? 'MUTE' : '$pct%',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'Menlo',
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: isMuted ? const Color(0xFFEF4444) : accent,
                      ),
                    ),
                  ),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 6,
                  child: Row(
                    mainAxisAlignment: isHorizontal
                        ? MainAxisAlignment.spaceBetween
                        : MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          widget.spec.style.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (isHorizontal)
                        Text(
                          isMuted ? 'MUTE' : '$pct%',
                          style: TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: isMuted ? const Color(0xFFEF4444) : accent,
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

class _TactileSliderPainter extends CustomPainter {
  final double value;
  final bool isHorizontal;
  final Color accentColor;
  final bool centerDetent;
  final bool isDragging;

  _TactileSliderPainter({
    required this.value,
    required this.isHorizontal,
    required this.accentColor,
    required this.centerDetent,
    required this.isDragging,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = Paint()..color = const Color(0xFF090B0E);
    final fillPaint = Paint()..color = accentColor.withValues(alpha: 0.85);
    final tickPaint = Paint()..strokeWidth = 1.0;

    if (isHorizontal) {
      const pad = 22.0;
      final cy = size.height * 0.42;
      final trackRect = RRect.fromRectAndRadius(
        Rect.fromLTRB(pad, cy - 4, size.width - pad, cy + 4),
        const Radius.circular(4),
      );
      canvas.drawRRect(trackRect, trackPaint);

      final thumbX = pad + value * (size.width - pad * 2);
      final fillRect = RRect.fromRectAndRadius(
        Rect.fromLTRB(pad, cy - 3, thumbX, cy + 3),
        const Radius.circular(3),
      );
      canvas.drawRRect(fillRect, fillPaint);

      if (centerDetent) {
        final midX = size.width / 2;
        tickPaint.color = accentColor.withValues(alpha: 0.6);
        canvas.drawLine(Offset(midX, cy - 11), Offset(midX, cy + 11), tickPaint);
      }

      _drawCap(canvas, Offset(thumbX, cy), const Size(22, 30));
    } else {
      const topPad = 28.0;
      const bottomPad = 42.0;
      final cx = size.width / 2;
      final trackHeight = math.max(1.0, size.height - topPad - bottomPad);

      // Graduated fader markings on left and right of slot
      const marks = 10;
      for (var i = 0; i <= marks; i++) {
        final frac = i / marks;
        final y = topPad + (1 - frac) * trackHeight;
        final isCenter = centerDetent && i == marks ~/ 2;
        final len = (isCenter || i == 0 || i == marks) ? 8.0 : 4.5;
        tickPaint.color = isCenter
            ? accentColor.withValues(alpha: 0.75)
            : Colors.white.withValues(alpha: 0.16);
        canvas.drawLine(Offset(cx - 10 - len, y), Offset(cx - 10, y), tickPaint);
        canvas.drawLine(Offset(cx + 10, y), Offset(cx + 10 + len, y), tickPaint);
      }

      final trackRect = RRect.fromRectAndRadius(
        Rect.fromLTRB(cx - 4.5, topPad, cx + 4.5, size.height - bottomPad),
        const Radius.circular(4.5),
      );
      canvas.drawRRect(trackRect, trackPaint);

      final thumbY = topPad + (1.0 - value) * trackHeight;
      final fillRect = RRect.fromRectAndRadius(
        Rect.fromLTRB(cx - 3.5, thumbY, cx + 3.5, size.height - bottomPad),
        const Radius.circular(3.5),
      );
      canvas.drawRRect(fillRect, fillPaint);

      _drawCap(canvas, Offset(cx, thumbY), const Size(34, 22));
    }
  }

  void _drawCap(Canvas canvas, Offset center, Size capSize) {
    final rect = Rect.fromCenter(
      center: center,
      width: capSize.width,
      height: capSize.height,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(6));

    // Shadow
    canvas.drawRRect(
      rrect.shift(const Offset(0, 2)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );

    // Machined metallic cap
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF424956), Color(0xFF282D37), Color(0xFF1D2129)],
        ).createShader(rect),
    );

    // Center accent index line on cap
    final linePaint = Paint()
      ..color = isDragging ? accentColor : accentColor.withValues(alpha: 0.75)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    if (isHorizontal) {
      canvas.drawLine(
        Offset(center.dx, rect.top + 5),
        Offset(center.dx, rect.bottom - 5),
        linePaint,
      );
    } else {
      canvas.drawLine(
        Offset(rect.left + 6, center.dy),
        Offset(rect.right - 6, center.dy),
        linePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TactileSliderPainter old) =>
      old.value != value ||
      old.isDragging != isDragging ||
      old.accentColor != accentColor;
}
