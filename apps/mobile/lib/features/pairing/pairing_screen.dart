import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/protocol/deck_models.dart';
import '../../core/transport/bonjour_discovery.dart';
import '../deck/deck_controller.dart';

class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  final TextEditingController _uriController = TextEditingController();
  bool _isPairing = false;
  String? _error;
  List<DiscoveredMacHost> _discovered = const [];
  StreamSubscription<List<DiscoveredMacHost>>? _bonjourSub;

  @override
  void initState() {
    super.initState();
    final bonjour = ref.read(bonjourDiscoveryProvider);
    _discovered = bonjour.currentHosts;
    _bonjourSub = bonjour.hostsStream.listen((hosts) {
      if (mounted) setState(() => _discovered = hosts);
    });
    bonjour.startDiscovery();
  }

  @override
  void dispose() {
    _bonjourSub?.cancel();
    _uriController.dispose();
    super.dispose();
  }

  Future<void> _handleUri(String raw) async {
    if (_isPairing) return;
    final payload = PairingPayload.tryParse(raw);
    if (payload == null) {
      setState(() => _error = 'Invalid Macro Deck pairing QR or URI.');
      return;
    }

    setState(() {
      _isPairing = true;
      _error = null;
    });

    try {
      await ref.read(deckControllerProvider.notifier).pairWithPayload(payload);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isPairing = false;
          _error = 'Pairing failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0C0E12),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12151B),
        foregroundColor: Colors.white,
        title: const Text(
          'PAIR MAC COMPANION',
          style: TextStyle(fontFamily: 'Menlo', fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // QR Scanner Card
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: 250,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MobileScanner(
                    onDetect: (capture) {
                      for (final barcode in capture.barcodes) {
                        final raw = barcode.rawValue;
                        if (raw != null && raw.startsWith('macrodeck://pair')) {
                          _handleUri(raw);
                          break;
                        }
                      }
                    },
                  ),
                  Center(
                    child: Container(
                      width: 170,
                      height: 170,
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFFF59E0B), width: 2),
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                  if (_isPairing)
                    Container(
                      color: Colors.black54,
                      child: const Center(
                        child: CircularProgressIndicator(color: Color(0xFFF59E0B)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Open Macro Deck in your Mac menu bar and click "Pair Phone" to scan the TLS-pinned QR code.',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12),
            textAlign: TextAlign.center,
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.5)),
              ),
              child: Text(
                _error!,
                style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
              ),
            ),
          ],
          const SizedBox(height: 20),
          // Manual URI Paste (handy for Simulator testing)
          const Text(
            'OR PASTE PAIRING URI',
            style: TextStyle(
              fontFamily: 'Menlo',
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: Colors.white54,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _uriController,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'Menlo',
                    fontSize: 11,
                  ),
                  decoration: InputDecoration(
                    hintText: 'macrodeck://pair?id=...&fp=...',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.3)),
                    filled: true,
                    fillColor: const Color(0xFF171B22),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _isPairing ? null : () => _handleUri(_uriController.text),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: Colors.black,
                ),
                child: const Text('Pair'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          // Live Bonjour Discovery Readout
          const Text(
            'DETECTED MACS ON LOCAL NETWORK (_macrodeck._tcp)',
            style: TextStyle(
              fontFamily: 'Menlo',
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: Colors.white54,
            ),
          ),
          const SizedBox(height: 8),
          if (_discovered.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF14171D),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white38),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Listening via Bonjour… make sure your Mac companion is running on the same Wi-Fi.',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ),
                ],
              ),
            )
          else
            for (final host in _discovered)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF171B22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.desktop_mac_rounded, color: Color(0xFF10B981)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            host.bonjourName,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                          ),
                          Text(
                            '${host.host}:${host.port} • ID ${host.hostId.substring(0, 8)}',
                            style: const TextStyle(
                              fontFamily: 'Menlo',
                              fontSize: 10,
                              color: Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Text(
                      'SCAN QR',
                      style: TextStyle(
                        fontFamily: 'Menlo',
                        fontSize: 9.5,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
