import 'package:material_ui/material_ui.dart';

import '../../../core/protocol/deck_models.dart';

/// Non-interactive placeholder rendered at the original grid coordinates when
/// a newer host profile contains a `WidgetType` not yet supported by this client.
class UnsupportedWidgetTile extends StatelessWidget {
  final DeckWidget spec;

  const UnsupportedWidgetTile({
    super.key,
    required this.spec,
  });

  @override
  Widget build(BuildContext context) {
    final title = spec.style.label.trim().isNotEmpty
        ? spec.style.label.trim()
        : 'UNSUPPORTED';
    final rawTypeLabel = (spec.rawType != null && spec.rawType!.trim().isNotEmpty)
        ? spec.rawType!.trim().toUpperCase()
        : 'UNKNOWN';

    return IgnorePointer(
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF13161C),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.08),
            width: 1.0,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
              width: 18,
              height: 3.5,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Icon(
              Icons.extension_off_rounded,
              size: 20,
              color: Colors.white.withValues(alpha: 0.35),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Menlo',
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  rawTypeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Menlo',
                    fontSize: 8,
                    letterSpacing: 0.4,
                    color: Colors.white.withValues(alpha: 0.32),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
