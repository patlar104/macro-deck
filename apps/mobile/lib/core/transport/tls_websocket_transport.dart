import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:web_socket_channel/io.dart';

import '../protocol/deck_models.dart';
import 'deck_transport.dart';

/// Encrypted `wss://` transport using strict SHA-256 certificate-fingerprint pinning
/// via `IOWebSocketChannel.connect(uri, customClient: httpClient)` and Bonjour `hostId`
/// resolution for DHCP-resilient automatic reconnection.
class TlsWebSocketTransport implements DeckTransport {
  final HostEndpointResolver? endpointResolver;
  final void Function(PairedHost updatedHost)? onHostEndpointUpdated;

  final _stateController = StreamController<TransportState>.broadcast();
  final _messageController = StreamController<HostMessage>.broadcast();

  IOWebSocketChannel? _channel;
  HttpClient? _httpClient;
  StreamSubscription<dynamic>? _wsSubscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;

  PairedHost? _activeHost;
  String? _clientId;
  String? _deviceName;
  String? _platform;
  bool _manualDisconnect = false;
  int _reconnectAttempt = 0;
  TransportState _currentState = const TransportState.disconnected();

  TlsWebSocketTransport({
    this.endpointResolver,
    this.onHostEndpointUpdated,
  });

  @override
  Stream<TransportState> get stateStream => _stateController.stream;

  @override
  Stream<HostMessage> get messages => _messageController.stream;

  @override
  Set<TransportCapability> get capabilities => const {
    TransportCapability.profileSync,
    TransportCapability.contextSwitch,
    TransportCapability.liveFeedback,
    TransportCapability.macros,
  };

  /// Verifies that the server certificate's DER SHA-256 digest matches the pinned fingerprint.
  static bool verifyCertificatePin(X509Certificate cert, String expectedFingerprintHex) {
    final actual = sha256.convert(cert.der).toString().toLowerCase();
    return actual == expectedFingerprintHex.toLowerCase();
  }

  /// Creates an `HttpClient` whose TLS handshake accepts ONLY the certificate matching `pinnedSha256`.
  static HttpClient createPinnedHttpClient(String pinnedSha256) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6);
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      return verifyCertificatePin(cert, pinnedSha256);
    };
    return client;
  }

  @override
  Future<PairedHost> pair({
    required PairingPayload payload,
    required String clientId,
    required String deviceName,
    required String platform,
  }) async {
    _manualDisconnect = false;
    _cancelTimers();
    await _closeActiveSocket();

    _clientId = clientId;
    _deviceName = deviceName;
    _platform = platform;

    _emitState(TransportState(
      status: TransportConnectionStatus.connecting,
      hostName: payload.bonjourName,
      message: 'Connecting to ${payload.hintHost}:${payload.hintPort}…',
    ));

    // Fast-path: try QR IP hint first; if unreachable, fall back to Bonjour hostId lookup
    var targetHost = payload.hintHost;
    var targetPort = payload.hintPort;
    try {
      await _openPinnedSocket(
        host: targetHost,
        port: targetPort,
        pinnedSha256: payload.fingerprintHex,
      );
    } catch (_) {
      final resolved = await endpointResolver?.resolveByHostId(
        payload.hostId,
        bonjourName: payload.bonjourName,
      );
      if (resolved == null) rethrow;
      targetHost = resolved.host;
      targetPort = resolved.port;
      await _openPinnedSocket(
        host: targetHost,
        port: targetPort,
        pinnedSha256: payload.fingerprintHex,
      );
    }

    _emitState(TransportState(
      status: TransportConnectionStatus.authenticating,
      hostName: payload.bonjourName,
      message: 'Verifying pairing code…',
    ));

    final pairedCompleter = Completer<PairedHost>();
    _attachSocketListener(
      onPaired: (msg) {
        final paired = PairedHost(
          hostId: msg.hostId,
          bonjourName: payload.bonjourName,
          pinnedCertSha256: payload.fingerprintHex,
          deviceToken: msg.deviceToken,
          lastKnownHost: targetHost,
          lastKnownPort: targetPort,
        );
        _activeHost = paired;
        _reconnectAttempt = 0;
        _emitState(TransportState(
          status: TransportConnectionStatus.connected,
          hostName: msg.hostName,
        ));
        _startHeartbeat();
        if (!pairedCompleter.isCompleted) pairedCompleter.complete(paired);
      },
      onAuthError: (msg) {
        _emitState(TransportState(
          status: TransportConnectionStatus.error,
          hostName: payload.bonjourName,
          message: msg.message,
        ));
        if (!pairedCompleter.isCompleted) {
          pairedCompleter.completeError(StateError('${msg.code}: ${msg.message}'));
        }
      },
    );

    _sendJson({
      'v': 1,
      'type': 'auth.pair',
      'clientId': clientId,
      'deviceName': deviceName,
      'platform': platform,
      'pairingCode': payload.pairingCode,
    });

    return pairedCompleter.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => throw TimeoutException('Pairing handshake timed out'),
    );
  }

  @override
  Future<void> connectPaired({
    required PairedHost host,
    required String clientId,
    required String deviceName,
    required String platform,
  }) async {
    _manualDisconnect = false;
    _activeHost = host;
    _clientId = clientId;
    _deviceName = deviceName;
    _platform = platform;

    await _connectCurrentPairedHost();
  }

  Future<void> _connectCurrentPairedHost() async {
    final host = _activeHost;
    if (host == null || _manualDisconnect) return;

    _cancelTimers();
    await _closeActiveSocket();

    // 1. Resolve live IP/port via Bonjour hostId anchor so DHCP lease changes never break reconnect
    _emitState(TransportState(
      status: TransportConnectionStatus.resolving,
      hostName: host.bonjourName,
      message: 'Finding ${host.bonjourName} on local network…',
    ));

    var targetHost = host.lastKnownHost;
    var targetPort = host.lastKnownPort;

    final resolved = await endpointResolver?.resolveByHostId(
      host.hostId,
      bonjourName: host.bonjourName,
    );
    if (resolved != null) {
      targetHost = resolved.host;
      targetPort = resolved.port;
      if (targetHost != host.lastKnownHost || targetPort != host.lastKnownPort) {
        final updated = host.copyWith(lastKnownHost: targetHost, lastKnownPort: targetPort);
        _activeHost = updated;
        onHostEndpointUpdated?.call(updated);
      }
    }

    _emitState(TransportState(
      status: TransportConnectionStatus.connecting,
      hostName: host.bonjourName,
      message: 'Connecting to $targetHost:$targetPort…',
    ));

    try {
      await _openPinnedSocket(
        host: targetHost,
        port: targetPort,
        pinnedSha256: host.pinnedCertSha256,
      );
    } catch (e) {
      _emitState(TransportState(
        status: TransportConnectionStatus.error,
        hostName: host.bonjourName,
        message: 'Connection failed: $e',
      ));
      _scheduleReconnect();
      return;
    }

    _emitState(TransportState(
      status: TransportConnectionStatus.authenticating,
      hostName: host.bonjourName,
      message: 'Authenticating…',
    ));

    _attachSocketListener(
      onAuthOk: (msg) {
        _reconnectAttempt = 0;
        _emitState(TransportState(
          status: TransportConnectionStatus.connected,
          hostName: msg.hostName,
        ));
        _startHeartbeat();
      },
      onAuthError: (msg) {
        _manualDisconnect = true; // Stop retrying if token was revoked
        _emitState(TransportState(
          status: TransportConnectionStatus.error,
          hostName: host.bonjourName,
          message: msg.message,
        ));
      },
    );

    _sendJson({
      'v': 1,
      'type': 'auth.hello',
      'clientId': _clientId,
      'deviceName': _deviceName,
      'platform': _platform,
      'deviceToken': host.deviceToken,
    });
  }

  Future<void> _openPinnedSocket({
    required String host,
    required int port,
    required String pinnedSha256,
  }) async {
    final uri = Uri(scheme: 'wss', host: host, port: port);
    final httpClient = createPinnedHttpClient(pinnedSha256);
    _httpClient = httpClient;
    // IMPORTANT: Always use IOWebSocketChannel.connect(..., customClient:) so dart:io
    // invokes badCertificateCallback for SHA-256 fingerprint pinning.
    final channel = IOWebSocketChannel.connect(
      uri,
      customClient: httpClient,
      connectTimeout: const Duration(seconds: 6),
    );
    await channel.ready;
    _channel = channel;
  }

  void _attachSocketListener({
    void Function(AuthPairedHostMessage)? onPaired,
    void Function(AuthOkHostMessage)? onAuthOk,
    void Function(AuthErrorHostMessage)? onAuthError,
  }) {
    _wsSubscription?.cancel();
    _wsSubscription = _channel?.stream.listen(
      (raw) {
        if (raw is! String) return;
        final msg = HostMessage.decode(raw);
        if (msg == null) return;

        switch (msg) {
          case AuthPairedHostMessage():
            onPaired?.call(msg);
          case AuthOkHostMessage():
            onAuthOk?.call(msg);
          case AuthErrorHostMessage():
            onAuthError?.call(msg);
          case PongHostMessage():
            final rtt = DateTime.now().millisecondsSinceEpoch - msg.ts;
            _emitState(TransportState(
              status: _currentState.status,
              hostName: _currentState.hostName,
              latencyMs: rtt.clamp(0, 9999),
            ));
          default:
            break;
        }
        _messageController.add(msg);
      },
      onError: (Object error) {
        if (!_manualDisconnect) {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            hostName: _activeHost?.bonjourName,
            message: 'Link error: $error',
          ));
          _scheduleReconnect();
        }
      },
      onDone: () {
        if (!_manualDisconnect) {
          _emitState(TransportState(
            status: TransportConnectionStatus.disconnected,
            hostName: _activeHost?.bonjourName,
            message: 'Connection lost. Reconnecting…',
          ));
          _scheduleReconnect();
        }
      },
    );
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_currentState.isConnected) {
        _sendJson({
          'v': 1,
          'type': 'ping',
          'ts': DateTime.now().millisecondsSinceEpoch,
        });
      }
    });
  }

  void _scheduleReconnect() {
    if (_manualDisconnect || _activeHost == null) return;
    _reconnectTimer?.cancel();
    _reconnectAttempt++;
    final delaySec = (1 << (_reconnectAttempt.clamp(1, 4) - 1)).clamp(1, 10);
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      _connectCurrentPairedHost();
    });
  }

  @override
  void sendControlEvent(ControlEvent event) {
    if (!_currentState.isConnected) return;
    _sendJson(event.toJson());
  }

  @override
  void selectProfile(String profileId, {bool pin = false}) {
    if (!_currentState.isConnected) return;
    _sendJson({
      'v': 1,
      'type': 'profile.select',
      'profileId': profileId,
      'pin': pin,
    });
  }

  void _sendJson(Map<String, dynamic> payload) {
    try {
      _channel?.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _cancelTimers();
    await _closeActiveSocket();
    _emitState(const TransportState.disconnected());
  }

  Future<void> _closeActiveSocket() async {
    await _wsSubscription?.cancel();
    _wsSubscription = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _httpClient?.close(force: true);
    _httpClient = null;
  }

  void _cancelTimers() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _emitState(TransportState next) {
    _currentState = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  @override
  void dispose() {
    _manualDisconnect = true;
    _cancelTimers();
    _closeActiveSocket();
    _stateController.close();
    _messageController.close();
  }
}
