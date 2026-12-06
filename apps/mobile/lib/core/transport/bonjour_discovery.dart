import 'dart:async';
import 'package:bonsoir/bonsoir.dart';
import 'deck_transport.dart';

class DiscoveredMacHost {
  final String hostId;
  final String bonjourName;
  final String host;
  final int port;
  final String? fingerprintPrefix;

  const DiscoveredMacHost({
    required this.hostId,
    required this.bonjourName,
    required this.host,
    required this.port,
    this.fingerprintPrefix,
  });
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
        final id = service.attributes['id'];
        if (id != null) {
          _hostsById.remove(id);
          _emit();
        }
      }
    });

    await discovery.start();
  }

  void _recordResolved(BonsoirService service) {
    final hostId = service.attributes['id'];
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
    _hostsById[hostId] = DiscoveredMacHost(
      hostId: hostId,
      bonjourName: service.name,
      host: host,
      port: port,
      fingerprintPrefix: service.attributes['fp'],
    );
    _emit();
  }

  void _emit() {
    if (!_hostsController.isClosed) {
      _hostsController.add(currentHosts);
    }
  }

  @override
  Future<ResolvedEndpoint?> resolveByHostId(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final cached = _hostsById[hostId];
    if (cached != null) {
      return ResolvedEndpoint(cached.host, cached.port);
    }

    final completer = Completer<ResolvedEndpoint?>();
    StreamSubscription<List<DiscoveredMacHost>>? waiter;

    try {
      if (_discovery == null) {
        await startDiscovery();
      }
      waiter = hostsStream.listen((hosts) {
        for (final h in hosts) {
          if (h.hostId == hostId || h.bonjourName == bonjourName) {
            if (!completer.isCompleted) {
              completer.complete(ResolvedEndpoint(h.host, h.port));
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
