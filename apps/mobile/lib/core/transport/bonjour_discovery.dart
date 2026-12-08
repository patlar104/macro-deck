import 'dart:async';
import 'package:bonsoir/bonsoir.dart';
import '../protocol/deck_models.dart';
import 'deck_transport.dart';

class DiscoveredMacHost {
  final String hostId;
  final String bonjourName;
  final String host;
  final int port;
  final String? fingerprintPrefix;
  final int protocolVersion;
  final int minProtocolVersion;
  final List<String>? capabilities;

  const DiscoveredMacHost({
    required this.hostId,
    required this.bonjourName,
    required this.host,
    required this.port,
    this.fingerprintPrefix,
    this.protocolVersion = MacroDeckProtocol.currentVersion,
    this.minProtocolVersion = MacroDeckProtocol.minSupportedVersion,
    this.capabilities,
  });

  bool isProtocolCompatible({
    int clientMin = MacroDeckProtocol.minSupportedVersion,
    int clientMax = MacroDeckProtocol.currentVersion,
  }) => MacroDeckProtocol.isVersionRangeCompatible(
    localMin: clientMin,
    localMax: clientMax,
    remoteMin: minProtocolVersion,
    remoteMax: protocolVersion,
  );
}

/// Discovers `_macrodeck._tcp` services over Bonjour/mDNS and resolves paired Macs
/// by their stable TXT `id` (`hostId`) so DHCP IP changes never break reconnection.
class BonjourDiscoveryService implements HostEndpointResolver {
  static const String serviceType = '_macrodeck._tcp';

  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _sub;
  final Map<String, DiscoveredMacHost> _hostsById = {};
  final _hostsController = StreamController<List<DiscoveredMacHost>>.broadcast();

  Stream<List<DiscoveredMacHost>> get hostsStream => _hostsController.stream;
  List<DiscoveredMacHost> get currentHosts => _hostsById.values.toList();

  Future<void> startDiscovery() async {
    await stopDiscovery();
    final discovery = BonsoirDiscovery(type: serviceType);
    _discovery = discovery;
    await discovery.initialize();

    _sub = discovery.eventStream?.listen((event) {
      final service = event.service;
      if (service == null) return;

      if (event is BonsoirDiscoveryServiceFoundEvent) {
        service.resolve(discovery.serviceResolver);
      } else if (event is BonsoirDiscoveryServiceResolvedEvent) {
        _recordResolved(service);
      } else if (event is BonsoirDiscoveryServiceUpdatedEvent) {
        _recordResolved(service);
      } else if (event is BonsoirDiscoveryServiceLostEvent) {
        final id = service.attributes['id']?.trim();
        if (id != null && id.isNotEmpty) {
          _hostsById.remove(id);
          _emit();
        }
      }
    });

    await discovery.start();
  }

  void _recordResolved(BonsoirService service) {
    final hostId = service.attributes['id']?.trim();
    // Prefer IPv4 address when available, falling back to mDNS `.local` hostname or first address
    final ipv4 = service.hostAddresses.cast<String?>().firstWhere(
      (addr) => addr != null && addr.contains('.') && !addr.contains(':'),
      orElse: () => null,
    );
    final host = ipv4 ?? service.hostname ?? service.hostAddress;
    final port = service.port;
    if (hostId == null || hostId.isEmpty || host == null || host.isEmpty || port <= 0) {
      return;
    }

    final pvAttr = (service.attributes['pv'] ?? service.attributes['v'])?.trim();
    final int protocolVersion;
    if (pvAttr == null || pvAttr.isEmpty) {
      protocolVersion = 1;
    } else {
      final pvRaw = int.tryParse(pvAttr);
      protocolVersion = (pvRaw != null && pvRaw >= 1) ? pvRaw : 0;
    }

    final minvAttr = service.attributes['minv']?.trim();
    final int minProtocolVersion;
    if (minvAttr == null || minvAttr.isEmpty) {
      minProtocolVersion = protocolVersion;
    } else {
      final minvRaw = int.tryParse(minvAttr);
      minProtocolVersion = (minvRaw != null && minvRaw >= 1) ? minvRaw : 0;
    }

    final capsRaw = service.attributes['caps'];
    final capabilities = capsRaw
        ?.split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final fpRaw = service.attributes['fp']?.trim();
    final fingerprintPrefix = (fpRaw != null && fpRaw.isNotEmpty) ? fpRaw : null;

    _hostsById[hostId] = DiscoveredMacHost(
      hostId: hostId,
      bonjourName: service.name,
      host: host,
      port: port,
      fingerprintPrefix: fingerprintPrefix,
      protocolVersion: protocolVersion,
      minProtocolVersion: minProtocolVersion,
      capabilities: capabilities,
    );
    _emit();
  }

  void _emit() {
    if (!_hostsController.isClosed) {
      _hostsController.add(currentHosts);
    }
  }

  /// Resolves full discovered host metadata strictly by `hostId` (never falling back
  /// to `bonjourName`, so distinct hosts like Production vs. Debug never cross-match).
  Future<DiscoveredMacHost?> resolveHostById(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final cached = _hostsById[hostId];
    if (cached != null) {
      return cached;
    }

    final completer = Completer<DiscoveredMacHost?>();
    StreamSubscription<List<DiscoveredMacHost>>? waiter;

    try {
      if (_discovery == null) {
        await startDiscovery();
      }
      waiter = hostsStream.listen((hosts) {
        for (final h in hosts) {
          if (h.hostId == hostId) {
            if (!completer.isCompleted) {
              completer.complete(h);
            }
            return;
          }
        }
      });

      return await completer.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      await waiter?.cancel();
    }
  }

  @override
  Future<ResolvedEndpoint?> resolveByHostId(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final resolved = await resolveHostById(
      hostId,
      bonjourName: bonjourName,
      timeout: timeout,
    );
    if (resolved == null) return null;
    return ResolvedEndpoint(resolved.host, resolved.port);
  }

  Future<void> stopDiscovery() async {
    await _sub?.cancel();
    _sub = null;
    await _discovery?.stop();
    _discovery = null;
  }

  Future<void> dispose() async {
    await stopDiscovery();
    await _hostsController.close();
  }
}
