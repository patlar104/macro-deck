import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_flavor.dart';
import '../../core/protocol/deck_models.dart';
import '../../core/transport/deck_transport.dart';
import '../deck/deck_controller.dart';

class SettingsSheet extends ConsumerWidget {
  const SettingsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appState = ref.watch(deckControllerProvider);
    final controller = ref.read(deckControllerProvider.notifier);
    final haptics = ref.read(tactileEngineProvider);
    final flavor = MacroDeckFlavor.current;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'HARDWARE DECK SETTINGS',
              style: TextStyle(
                fontFamily: 'Menlo',
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Haptic Strength', style: TextStyle(color: Colors.white)),
                Text(
                  '${(appState.hapticIntensity * 100).round()}%',
                  style: const TextStyle(fontFamily: 'Menlo', color: Color(0xFFF59E0B)),
                ),
              ],
            ),
            Slider(
              value: appState.hapticIntensity,
              min: 0.1,
              max: 1.0,
              activeColor: const Color(0xFFF59E0B),
              onChanged: (v) {
                controller.setHapticIntensity(v);
              },
              onChangeEnd: (_) {
                haptics.preview(HapticProfile.mechanicalClick, intensity: appState.hapticIntensity);
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Mute Haptics', style: TextStyle(color: Colors.white)),
              value: appState.hapticsMuted,
              activeThumbColor: const Color(0xFFF59E0B),
              onChanged: controller.setHapticsMuted,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep Screen Awake While Connected', style: TextStyle(color: Colors.white)),
              value: appState.keepScreenAwake,
              activeThumbColor: const Color(0xFF10B981),
              onChanged: controller.setKeepScreenAwake,
            ),
            if (appState.pairedHost != null) ...[
              const Divider(color: Colors.white12, height: 24),
              if (appState.transport.status == TransportConnectionStatus.error &&
                  appState.transport.message != null) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    appState.transport.message!,
                    style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5),
                  ),
                ),
              ],
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          appState.pairedHost!.bonjourName,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'TLS Pin: ${appState.pairedHost!.pinnedCertSha256.substring(0, math.min(16, appState.pairedHost!.pinnedCertSha256.length))}…',
                          style: const TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 10,
                            color: Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!appState.transport.errorCode.isFatal)
                    TextButton(
                      onPressed: () {
                        Navigator.pop(context);
                        controller.reconnect();
                      },
                      child: const Text('Reconnect'),
                    ),
                  TextButton(
                    onPressed: () {
                      Navigator.pop(context);
                      controller.forgetPairedHost();
                    },
                    style: TextButton.styleFrom(foregroundColor: const Color(0xFFEF4444)),
                    child: const Text('Unpair'),
                  ),
                ],
              ),
            ],
            const Divider(color: Colors.white12, height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  flavor.displayName,
                  style: const TextStyle(fontSize: 11, color: Colors.white54),
                ),
                Text(
                  '${flavor.shortLabel} • ${MacroDeckFlavor.buildModeLabel}',
                  style: const TextStyle(
                    fontFamily: 'Menlo',
                    fontSize: 10,
                    color: Colors.white38,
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
