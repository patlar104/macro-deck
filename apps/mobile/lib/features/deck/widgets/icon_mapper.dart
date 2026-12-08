import 'package:material_ui/material_ui.dart';

/// Maps logical SF-Symbol-style icon tokens from `profile.schema.json` to crisp Material icons.
IconData mapLogicalIcon(String? token) {
  switch (token) {
    case 'magnifyingglass':
      return Icons.search_rounded;
    case 'camera.viewfinder':
      return Icons.crop_free_rounded;
    case 'shift':
      return Icons.keyboard_capslock_rounded;
    case 'arrow.uturn.backward':
      return Icons.undo_rounded;
    case 'arrow.uturn.right':
      return Icons.redo_rounded;
    case 'arrow.down.to.line':
      return Icons.subdirectory_arrow_right_rounded;
    case 'arrow.left.arrow.right':
      return Icons.swap_horiz_rounded;
    case 'doc.on.doc':
      return Icons.content_copy_rounded;
    case 'clipboard':
      return Icons.content_paste_rounded;
    case 'dial.medium':
    case 'dial.high':
      return Icons.tune_rounded;
    case 'speaker.wave.2':
    case 'speaker.wave.3':
      return Icons.volume_up_rounded;
    case 'speaker.slash.fill':
      return Icons.volume_off_rounded;
    case 'playpause.fill':
      return Icons.play_arrow_rounded;
    case 'play.fill':
    case 'play.circle':
      return Icons.play_circle_fill_rounded;
    case 'play.rectangle.fill':
      return Icons.smart_display_rounded;
    case 'stop.fill':
      return Icons.stop_rounded;
    case 'backward.fill':
    case 'backward.end.fill':
      return Icons.skip_previous_rounded;
    case 'forward.fill':
    case 'forward.end.fill':
      return Icons.skip_next_rounded;
    case 'music.note':
      return Icons.music_note_rounded;
    case 'desktopcomputer':
      return Icons.desktop_mac_rounded;
    case 'squares.leading.rectangle':
      return Icons.dashboard_rounded;
    case 'hammer.fill':
      return Icons.build_rounded;
    case 'checkmark.diamond.fill':
      return Icons.verified_rounded;
    case 'trash':
      return Icons.delete_outline_rounded;
    case 'power':
      return Icons.power_settings_new_rounded;
    case 'command':
      return Icons.keyboard_command_key_rounded;
    case 'eye.fill':
      return Icons.visibility_rounded;
    case 'exclamationmark.octagon.fill':
      return Icons.dangerous_rounded;
    case 'forward.frame.fill':
      return Icons.fast_forward_rounded;
    case 'gauge.high':
      return Icons.speed_rounded;
    case 'arrow.counterclockwise':
      return Icons.restart_alt_rounded;
    case 'bolt.fill':
      return Icons.bolt_rounded;
    case 'arrow.up.left.and.arrow.down.right':
      return Icons.fullscreen_rounded;
    default:
      return Icons.grid_view_rounded;
  }
}

Color parseHexColor(String hex, {Color fallback = const Color(0xFFF59E0B)}) {
  final cleaned = hex.replaceAll('#', '').trim();
  if (cleaned.length != 6) return fallback;
  final value = int.tryParse(cleaned, radix: 16);
  if (value == null) return fallback;
  return Color(0xFF000000 | value);
}
