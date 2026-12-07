import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_flavor.dart';
import '../../core/transport/deck_transport.dart';
import '../pairing/pairing_screen.dart';
import '../settings/settings_sheet.dart';
import 'deck_controller.dart';
import 'widgets/deck_grid.dart';

class DeckScreen extends ConsumerWidget {
  const DeckScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appState = ref.watch(deckControllerProvider);
    final controller = ref.read(deckControllerProvider.notifier);
    final haptics = ref.read(tactileEngineProvider);

    return Scaffold(
      backgroundColor: const Color(0xFF0C0E12),
      body: SafeArea(
        child: Column(
          children: [
            _TopHardwareBezel(
              appState: appState,
              onOpenPairing: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const PairingScreen()),
                );
              },
              onOpenSettings: () {
                showModalBottomSheet<void>(
                  context: context,
                  backgroundColor: const Color(0xFF15181F),
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  builder: (_) => const SettingsSheet(),
                );
              },
              onSelectProfile: (id) => controller.selectProfile(id, pin: false),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                child: DeckGrid(
                  key: ValueKey(appState.activeProfile.id),
                  profile: appState.activeProfile,
                  liveStates: appState.widgetStates,
                  haptics: haptics,
                  onControlEvent: controller.sendControlEvent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopHardwareBezel extends StatelessWidget {
  final DeckAppState appState;
  final VoidCallback onOpenPairing;
  final VoidCallback onOpenSettings;
  final void Function(String profileId) onSelectProfile;

  const _TopHardwareBezel({
    required this.appState,
    required this.onOpenPairing,
    required this.onOpenSettings,
    required this.onSelectProfile,
  });

  @override
  Widget build(BuildContext context) {
    final status = appState.transport.status;
    final ledColor = switch (status) {
      TransportConnectionStatus.connected => const Color(0xFF10B981),
      TransportConnectionStatus.connecting ||
      TransportConnectionStatus.resolving ||
      TransportConnectionStatus.authenticating => const Color(0xFFF59E0B),
      TransportConnectionStatus.error => const Color(0xFFEF4444),
      TransportConnectionStatus.disconnected => const Color(0xFF64748B),
    };

    final isError = status == TransportConnectionStatus.error;
    final subtitle = appState.transport.isConnected
        ? (appState.activeApp != null
            ? '${appState.activeApp!.name} • ${appState.transport.latencyMs != null ? "${appState.transport.latencyMs}ms" : "TLS"}'
            : (appState.transport.hostName ?? 'Connected'))
        : (isError
            ? (appState.transport.message ?? 'Connection error')
            : (appState.transport.message ?? 'Offline Sandbox'));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF12151B),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
      ),
      child: Row(
        children: [
          // Status LED
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: ledColor,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(color: ledColor.withValues(alpha: 0.75), blurRadius: 6),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Active Profile + Active App Readout
          Expanded(
            child: GestureDetector(
              onTap: appState.availableProfiles.length > 1
                  ? () => _showProfilePicker(context)
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          appState.activeProfile.name.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.9,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (appState.availableProfiles.length > 1)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 16,
                            color: Colors.white54,
                          ),
                        ),
                      if (MacroDeckFlavor.current.isDebug)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF06B6D4).withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: const Color(0xFF06B6D4).withValues(alpha: 0.5),
                            ),
                          ),
                          child: const Text(
                            'DEBUG',
                            style: TextStyle(
                              fontFamily: 'Menlo',
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                              color: Color(0xFF22D3EE),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Menlo',
                      fontSize: 9.5,
                      color: isError
                          ? const Color(0xFFFCA5A5)
                          : Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Pair / QR Action
          IconButton(
            onPressed: onOpenPairing,
            tooltip: 'Pair Mac',
            icon: Icon(
              Icons.qr_code_scanner_rounded,
              color: appState.transport.isConnected
                  ? Colors.white60
                  : const Color(0xFFF59E0B),
              size: 22,
            ),
          ),
          // Settings
          IconButton(
            onPressed: onOpenSettings,
            tooltip: 'Deck Settings',
            icon: const Icon(
              Icons.tune_rounded,
              color: Colors.white60,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  void _showProfilePicker(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF15181F),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'SWITCH PROFILE',
                style: TextStyle(
                  fontFamily: 'Menlo',
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white54,
                ),
              ),
            ),
            for (final summary in appState.availableProfiles)
              ListTile(
                title: Text(
                  summary.name,
                  style: const TextStyle(color: Colors.white),
                ),
                trailing: summary.id == appState.activeProfile.id
                    ? const Icon(Icons.check_rounded, color: Color(0xFF10B981))
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  onSelectProfile(summary.id);
                },
              ),
          ],
        ),
      ),
    );
  }
}
