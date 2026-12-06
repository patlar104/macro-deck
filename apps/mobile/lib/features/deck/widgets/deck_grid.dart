import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/tactile_engine.dart';
import '../../../core/protocol/deck_models.dart';
import 'hardware_button.dart';
import 'rotary_dial.dart';
import 'tactile_slider.dart';

/// Responsive multi-touch hardware grid placing each widget strictly by
/// `{col, row, colSpan, rowSpan}` with independent per-widget `Listener` tracking.
class DeckGrid extends StatelessWidget {
  final DeckProfile profile;
  final Map<String, DeckWidgetState> liveStates;
  final TactileEngine haptics;
  final void Function(ControlEvent event) onControlEvent;

  const DeckGrid({
    super.key,
    required this.profile,
    required this.liveStates,
    required this.haptics,
    required this.onControlEvent,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 8.0;
        const pad = 10.0;
        final cols = profile.grid.columns.clamp(2, 8);
        final rows = profile.grid.rows.clamp(2, 10);

        final usableW = (constraints.maxWidth - pad * 2 - gap * (cols - 1)).clamp(20.0, 5000.0);
        final usableH = (constraints.maxHeight - pad * 2 - gap * (rows - 1)).clamp(20.0, 5000.0);
        final cellW = usableW / cols;
        final cellH = usableH / rows;

        return Stack(
          children: [
            for (final widgetSpec in profile.widgets)
              Positioned(
                left: pad + widgetSpec.col * (cellW + gap),
                top: pad + widgetSpec.row * (cellH + gap),
                width: widgetSpec.colSpan * cellW + (widgetSpec.colSpan - 1) * gap,
                height: widgetSpec.rowSpan * cellH + (widgetSpec.rowSpan - 1) * gap,
                child: _buildWidget(widgetSpec),
              ),
          ],
        );
      },
    );
  }

  Widget _buildWidget(DeckWidget spec) {
    final live = liveStates[spec.id];
    switch (spec.type) {
      case WidgetType.button:
      case WidgetType.toggle:
        return HardwareButton(
          key: ValueKey('btn-${spec.id}'),
          spec: spec,
          liveState: live,
          haptics: haptics,
          onControlEvent: onControlEvent,
        );
      case WidgetType.rotaryDial:
        return RotaryDial(
          key: ValueKey('dial-${spec.id}'),
          spec: spec,
          haptics: haptics,
          onControlEvent: onControlEvent,
        );
      case WidgetType.slider:
        return TactileSlider(
          key: ValueKey('slider-${spec.id}'),
          spec: spec,
          liveState: live,
          haptics: haptics,
          onControlEvent: onControlEvent,
        );
    }
  }
}
