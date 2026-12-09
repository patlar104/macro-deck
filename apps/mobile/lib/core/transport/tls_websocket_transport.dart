import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:web_socket_channel/io.dart';

import '../protocol/deck_models.dart';
import 'bonjour_discovery.dart';
import 'deck_transport.dart';

class _TlsPinMismatchException implements Exception {
  final String message;
  const _TlsPinMismatchException(this.message);
  @override
  String toString() => message;
}

class _IncompatibleProtocolException implements Exception {
  final String message;
  const _IncompatibleProtocolException(this.message);
  @override
  String toString() => message;
}

class _SupersededAttemptException implements Exception {
  const _SupersededAttemptException();
}

class _OpenedPinnedSocket {
  final IOWebSocketChannel channel;
  final HttpClient httpClient;
  const _OpenedPinnedSocket(this.channel, this.httpClient);
}

/// Encrypted `wss://` transport using strict SHA-256 certificate-fingerprint pinning
/// via `IOWebSocketChannel.connect(uri, customClient: httpClient)` and Bonjour `hostId`
/// resolution for DHCP-resilient automatic reconnection.
class TlsWebSocketTransport implements DeckTransport {
  final HostEndpointResolver? endpointResolver;
  final void Function(PairedHost updatedHost)? onHostEndpointUpdated;
  final int protocolVersion;
  final int minProtocolVersion;
  final List<String>? clientCapabilities;
  final bool sendProtocolMetadata;

  final _stateController = StreamController<TransportState>.broadcast();
  final _messageController = StreamController<HostMessage>.broadcast();
  final Set<HttpClient> _pendingHttpClients = {};

  IOWebSocketChannel? _channel;
  HttpClient? _httpClient;
  StreamSubscription<dynamic>? _wsSubscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  Completer<PairedHost>? _pendingPairCompleter;

  PairedHost? _activeHost;
  String? _clientId;
  String? _deviceName;
  String? _platform;
  bool _manualDisconnect = false;
  bool _reconnectHalted = false;
  int _reconnectAttempt = 0;
  int _socketGeneration = 0;
  int _connectEpoch = 0;
  int _negotiatedProtocolVersion;
  List<String> _negotiatedCapabilities = MacroDeckProtocol.v1BaselineCapabilities;
  TransportState _currentState = const TransportState.disconnected();

  TlsWebSocketTransport({
    this.endpointResolver,
    this.onHostEndpointUpdated,
    this.protocolVersion = MacroDeckProtocol.currentVersion,
    this.minProtocolVersion = MacroDeckProtocol.minSupportedVersion,
    List<String>? capabilities = MacroDeckProtocol.defaultSupportedCapabilities,
    this.sendProtocolMetadata = true,
  })  : clientCapabilities = capabilities,
        _negotiatedProtocolVersion = protocolVersion;

  int get negotiatedProtocolVersion => _negotiatedProtocolVersion;
  List<String> get negotiatedCapabilities => List.unmodifiable(_negotiatedCapabilities);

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
  static HttpClient createPinnedHttpClient(
    String pinnedSha256, {
    void Function()? onPinMismatch,
  }) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6);
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final matched = verifyCertificatePin(cert, pinnedSha256);
      if (!matched) {
        onPinMismatch?.call();
      }
      return matched;
    };
    return client;
  }

  bool _matchesFingerprintPrefix(String pinnedSha256, String? prefix) {
    if (prefix == null) return true;
    final normalized = prefix.trim().toLowerCase();
    if (normalized.isEmpty) return true;
    return pinnedSha256.toLowerCase().startsWith(normalized);
  }

  int _advanceEpoch() {
    _connectEpoch++;
    final pendingPair = _pendingPairCompleter;
    _pendingPairCompleter = null;
    if (pendingPair != null && !pendingPair.isCompleted) {
      pendingPair.completeError(const _SupersededAttemptException());
    }
    return _connectEpoch;
  }

  void _closePendingHttpClients() {
    for (final client in _pendingHttpClients.toList()) {
      client.close(force: true);
    }
    _pendingHttpClients.clear();
  }

  bool _isStaleAttempt(int epoch) =>
      epoch != _connectEpoch || _manualDisconnect || _reconnectHalted;

  void _haltWithError({
    required TransportErrorCode errorCode,
    required String hostName,
    required String message,
  }) {
    _reconnectHalted = true;
    _cancelTimers();
    unawaited(_closeActiveSocket());
    _emitState(TransportState(
      status: TransportConnectionStatus.error,
      errorCode: errorCode,
      hostName: hostName,
      message: message,
    ));
  }

  void _handleAuthError(
    AuthErrorHostMessage msg, {
    required bool isPairingSession,
    required String hostName,
    Completer<PairedHost>? pairedCompleter,
  }) {
    switch (msg.code) {
      case 'protocol_error':
        if (!isPairingSession &&
            _currentState.status == TransportConnectionStatus.connected) {
          // Post-auth protocol_error while session is active: ignore without halting
          // or tearing down the connection.
          return;
        }
        _haltWithError(
          errorCode: TransportErrorCode.protocolError,
          hostName: hostName,
          message: 'Incompatible protocol version — Update required.',
        );
      case 'invalid_token':
        _haltWithError(
          errorCode: TransportErrorCode.invalidToken,
          hostName: hostName,
          message: 'Device token revoked or invalid — Re-pair required.',
        );
      case 'unauthenticated':
        _cancelTimers();
        unawaited(_closeActiveSocket());
        if (isPairingSession) {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.pairingError,
            hostName: hostName,
            message: msg.message,
          ));
        } else {
          _emitState(TransportState(
            status: TransportConnectionStatus.disconnected,
            hostName: hostName,
            message: 'Connection lost. Reconnecting…',
          ));
          _scheduleReconnect();
        }
      default:
        _cancelTimers();
        unawaited(_closeActiveSocket());
        if (isPairingSession) {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.pairingError,
            hostName: hostName,
            message: msg.message,
          ));
        } else {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.connectionFailed,
            hostName: hostName,
            message: msg.message,
          ));
          _scheduleReconnect();
        }
    }

    if (pairedCompleter != null && !pairedCompleter.isCompleted) {
      pairedCompleter.completeError(StateError('${msg.code}: ${msg.message}'));
    }
  }

  @override
  Future<PairedHost> pair({
    required PairingPayload payload,
    required String clientId,
    required String deviceName,
    required String platform,
  }) async {
    final previousActiveHost = _activeHost;
    final epoch = _advanceEpoch();
    _manualDisconnect = false;
    _reconnectHalted = false;
    _cancelTimers();
    await _closeActiveSocket();
    if (_isStaleAttempt(epoch)) {
      throw StateError('Pairing cancelled');
    }

    _clientId = clientId;
    _deviceName = deviceName;
    _platform = platform;
    _negotiatedProtocolVersion = protocolVersion;
    _negotiatedCapabilities = MacroDeckProtocol.v1BaselineCapabilities;

    if (!payload.isProtocolCompatible(
      clientMin: minProtocolVersion,
      clientMax: protocolVersion,
    )) {
      _haltWithError(
        errorCode: TransportErrorCode.protocolError,
        hostName: payload.bonjourName,
        message: 'Incompatible protocol version — Update required.',
      );
      throw StateError('protocol_error: Incompatible protocol version — Update required.');
    }

    _emitState(TransportState(
      status: TransportConnectionStatus.connecting,
      hostName: payload.bonjourName,
      message: 'Connecting to ${payload.hintHost}:${payload.hintPort}…',
    ));

    // Fast-path: try QR IP hint first; if unreachable, fall back to Bonjour hostId lookup.
    // Never mask a TLS pin mismatch behind Bonjour fallback or generic errors.
    var targetHost = payload.hintHost;
    var targetPort = payload.hintPort;
    late final _OpenedPinnedSocket opened;
    try {
      opened = await _openPinnedSocket(
        host: targetHost,
        port: targetPort,
        pinnedSha256: payload.fingerprintHex,
        epoch: epoch,
      );
    } on _SupersededAttemptException {
      throw StateError('Pairing cancelled');
    } on _TlsPinMismatchException {
      if (epoch != _connectEpoch || _manualDisconnect) {
        throw StateError('Pairing cancelled');
      }
      _activeHost = previousActiveHost;
      _haltWithError(
        errorCode: TransportErrorCode.tlsPinMismatch,
        hostName: payload.bonjourName,
        message: 'TLS certificate mismatch — Re-pair required.',
      );
      rethrow;
    } catch (hintError) {
      if (_isStaleAttempt(epoch)) {
        throw StateError('Pairing cancelled');
      }
      try {
        final resolver = endpointResolver;
        ResolvedEndpoint? resolved;
        if (resolver is BonjourDiscoveryService) {
          final discovered = await resolver.resolveHostById(
            payload.hostId,
            bonjourName: payload.bonjourName,
          );
          if (_isStaleAttempt(epoch)) {
            throw const _SupersededAttemptException();
          }
          if (discovered != null) {
            if (!_matchesFingerprintPrefix(
              payload.fingerprintHex,
              discovered.fingerprintPrefix,
            )) {
              throw const _TlsPinMismatchException(
                'TLS certificate mismatch — Re-pair required.',
              );
            }
            if (!discovered.isProtocolCompatible(
              clientMin: minProtocolVersion,
              clientMax: protocolVersion,
            )) {
              throw const _IncompatibleProtocolException(
                'Incompatible protocol version — Update required.',
              );
            }
            resolved = ResolvedEndpoint(discovered.host, discovered.port);
          }
        } else {
          resolved = await resolver?.resolveByHostId(
            payload.hostId,
            bonjourName: payload.bonjourName,
          );
          if (_isStaleAttempt(epoch)) {
            throw const _SupersededAttemptException();
          }
        }

        if (resolved == null) {
          _activeHost = previousActiveHost;
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.connectionFailed,
            hostName: payload.bonjourName,
            message: 'Connection failed: $hintError',
          ));
          Error.throwWithStackTrace(hintError, StackTrace.current);
        }

        targetHost = resolved.host;
        targetPort = resolved.port;
        opened = await _openPinnedSocket(
          host: targetHost,
          port: targetPort,
          pinnedSha256: payload.fingerprintHex,
          epoch: epoch,
        );
      } on _SupersededAttemptException {
        throw StateError('Pairing cancelled');
      } on _TlsPinMismatchException {
        if (epoch != _connectEpoch || _manualDisconnect) {
          throw StateError('Pairing cancelled');
        }
        _activeHost = previousActiveHost;
        _haltWithError(
          errorCode: TransportErrorCode.tlsPinMismatch,
          hostName: payload.bonjourName,
          message: 'TLS certificate mismatch — Re-pair required.',
        );
        rethrow;
      } on _IncompatibleProtocolException {
        if (epoch != _connectEpoch || _manualDisconnect) {
          throw StateError('Pairing cancelled');
        }
        _activeHost = previousActiveHost;
        _haltWithError(
          errorCode: TransportErrorCode.protocolError,
          hostName: payload.bonjourName,
          message: 'Incompatible protocol version — Update required.',
        );
        rethrow;
      } catch (e) {
        if (epoch != _connectEpoch || _manualDisconnect) {
          throw StateError('Pairing cancelled');
        }
        _activeHost = previousActiveHost;
        _emitState(TransportState(
          status: TransportConnectionStatus.error,
          errorCode: TransportErrorCode.connectionFailed,
          hostName: payload.bonjourName,
          message: 'Connection failed: $e',
        ));
        rethrow;
      }
    }

    if (_isStaleAttempt(epoch)) {
      try {
        unawaited(opened.channel.sink.close());
      } catch (_) {}
      opened.httpClient.close(force: true);
      throw StateError('Pairing cancelled');
    }

    _channel = opened.channel;
    _httpClient = opened.httpClient;

    _emitState(TransportState(
      status: TransportConnectionStatus.authenticating,
      hostName: payload.bonjourName,
      message: 'Verifying pairing code…',
    ));

    final pairedCompleter = Completer<PairedHost>();
    _pendingPairCompleter = pairedCompleter;
    _attachSocketListener(
      isPairingSession: true,
      epoch: epoch,
      onPaired: (msg) {
        if (_isStaleAttempt(epoch)) return;
        if (msg.hostId != payload.hostId) {
          _haltWithError(
            errorCode: TransportErrorCode.hostIdentityMismatch,
            hostName: payload.bonjourName,
            message: 'Host identity mismatch — Re-pair required.',
          );
          if (!pairedCompleter.isCompleted) {
            pairedCompleter.completeError(
              StateError('host_identity_mismatch: Host identity mismatch — Re-pair required.'),
            );
          }
          return;
        }

        _negotiatedProtocolVersion = msg.protocolVersion ?? msg.v;
        _negotiatedCapabilities = List<String>.from(
          msg.capabilities ?? MacroDeckProtocol.v1BaselineCapabilities,
        );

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
        if (epoch != _connectEpoch || _manualDisconnect) return;
        _handleAuthError(
          msg,
          isPairingSession: true,
          hostName: payload.bonjourName,
          pairedCompleter: pairedCompleter,
        );
      },
      onPairingClosedUnexpectedly: (String reason) {
        if (epoch != _connectEpoch || _manualDisconnect) return;
        if (!_reconnectHalted) {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.connectionFailed,
            hostName: payload.bonjourName,
            message: reason,
          ));
        }
        if (!pairedCompleter.isCompleted) {
          pairedCompleter.completeError(StateError(reason));
        }
      },
    );

    _sendJson({
      'v': protocolVersion,
      'type': 'auth.pair',
      'clientId': clientId,
      'deviceName': deviceName,
      'platform': platform,
      'pairingCode': payload.pairingCode,
      if (sendProtocolMetadata) 'protocolVersion': protocolVersion,
      if (sendProtocolMetadata) 'minProtocolVersion': minProtocolVersion,
      if (sendProtocolMetadata && clientCapabilities != null)
        'capabilities': clientCapabilities,
    });

    try {
      return await pairedCompleter.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw TimeoutException('Pairing handshake timed out'),
      );
    } on _SupersededAttemptException {
      throw StateError('Pairing cancelled');
    } on TimeoutException {
      if (epoch != _connectEpoch || _manualDisconnect) {
        throw StateError('Pairing cancelled');
      }
      _cancelTimers();
      await _closeActiveSocket();
      _activeHost = previousActiveHost;
      _emitState(TransportState(
        status: TransportConnectionStatus.error,
        errorCode: TransportErrorCode.connectionFailed,
        hostName: payload.bonjourName,
        message: 'Pairing handshake timed out',
      ));
      rethrow;
    } catch (_) {
      if (epoch != _connectEpoch || _manualDisconnect) {
        throw StateError('Pairing cancelled');
      }
      _cancelTimers();
      await _closeActiveSocket();
      _activeHost = previousActiveHost;
      rethrow;
    } finally {
      if (identical(_pendingPairCompleter, pairedCompleter)) {
        _pendingPairCompleter = null;
      }
    }
  }

  @override
  Future<void> connectPaired({
    required PairedHost host,
    required String clientId,
    required String deviceName,
    required String platform,
  }) async {
    _advanceEpoch();
    _manualDisconnect = false;
    _reconnectHalted = false;
    _activeHost = host;
    _clientId = clientId;
    _deviceName = deviceName;
    _platform = platform;

    await _connectCurrentPairedHost();
  }

  Future<void> _connectCurrentPairedHost() async {
    final epoch = _advanceEpoch();
    final host = _activeHost;
    if (host == null || _manualDisconnect || _reconnectHalted) return;

    _cancelTimers();
    await _closeActiveSocket();
    if (_isStaleAttempt(epoch)) return;

    _negotiatedProtocolVersion = protocolVersion;
    _negotiatedCapabilities = MacroDeckProtocol.v1BaselineCapabilities;

    // 1. Resolve live IP/port via Bonjour hostId anchor so DHCP lease changes never break reconnect
    _emitState(TransportState(
      status: TransportConnectionStatus.resolving,
      hostName: host.bonjourName,
      message: 'Finding ${host.bonjourName} on local network…',
    ));

    var targetHost = host.lastKnownHost;
    var targetPort = host.lastKnownPort;

    final resolver = endpointResolver;
    if (resolver is BonjourDiscoveryService) {
      final discovered = await resolver.resolveHostById(
        host.hostId,
        bonjourName: host.bonjourName,
      );
      if (_isStaleAttempt(epoch)) return;
      if (discovered != null) {
        if (!_matchesFingerprintPrefix(
          host.pinnedCertSha256,
          discovered.fingerprintPrefix,
        )) {
          _haltWithError(
            errorCode: TransportErrorCode.tlsPinMismatch,
            hostName: host.bonjourName,
            message: 'TLS certificate mismatch — Re-pair required.',
          );
          return;
        }
        if (!discovered.isProtocolCompatible(
          clientMin: minProtocolVersion,
          clientMax: protocolVersion,
        )) {
          _haltWithError(
            errorCode: TransportErrorCode.protocolError,
            hostName: host.bonjourName,
            message: 'Incompatible protocol version — Update required.',
          );
          return;
        }
        targetHost = discovered.host;
        targetPort = discovered.port;
        if (targetHost != host.lastKnownHost || targetPort != host.lastKnownPort) {
          final updated = host.copyWith(lastKnownHost: targetHost, lastKnownPort: targetPort);
          _activeHost = updated;
          onHostEndpointUpdated?.call(updated);
        }
      }
    } else {
      final resolved = await resolver?.resolveByHostId(
        host.hostId,
        bonjourName: host.bonjourName,
      );
      if (_isStaleAttempt(epoch)) return;
      if (resolved != null) {
        targetHost = resolved.host;
        targetPort = resolved.port;
        if (targetHost != host.lastKnownHost || targetPort != host.lastKnownPort) {
          final updated = host.copyWith(lastKnownHost: targetHost, lastKnownPort: targetPort);
          _activeHost = updated;
          onHostEndpointUpdated?.call(updated);
        }
      }
    }

    if (_isStaleAttempt(epoch)) return;

    _emitState(TransportState(
      status: TransportConnectionStatus.connecting,
      hostName: host.bonjourName,
      message: 'Connecting to $targetHost:$targetPort…',
    ));

    late final _OpenedPinnedSocket opened;
    try {
      opened = await _openPinnedSocket(
        host: targetHost,
        port: targetPort,
        pinnedSha256: host.pinnedCertSha256,
        epoch: epoch,
      );
    } on _SupersededAttemptException {
      return;
    } on _TlsPinMismatchException {
      if (epoch != _connectEpoch || _manualDisconnect) return;
      _haltWithError(
        errorCode: TransportErrorCode.tlsPinMismatch,
        hostName: host.bonjourName,
        message: 'TLS certificate mismatch — Re-pair required.',
      );
      return;
    } catch (e) {
      if (_isStaleAttempt(epoch)) return;
      _emitState(TransportState(
        status: TransportConnectionStatus.error,
        errorCode: TransportErrorCode.connectionFailed,
        hostName: host.bonjourName,
        message: 'Connection failed: $e',
      ));
      _scheduleReconnect();
      return;
    }

    if (_isStaleAttempt(epoch)) {
      try {
        unawaited(opened.channel.sink.close());
      } catch (_) {}
      opened.httpClient.close(force: true);
      return;
    }

    _channel = opened.channel;
    _httpClient = opened.httpClient;

    _emitState(TransportState(
      status: TransportConnectionStatus.authenticating,
      hostName: host.bonjourName,
      message: 'Authenticating…',
    ));

    _attachSocketListener(
      isPairingSession: false,
      epoch: epoch,
      onAuthOk: (msg) {
        if (_isStaleAttempt(epoch)) return;
        if (msg.hostId != host.hostId) {
          _haltWithError(
            errorCode: TransportErrorCode.hostIdentityMismatch,
            hostName: host.bonjourName,
            message: 'Host identity mismatch — Re-pair required.',
          );
          return;
        }

        _negotiatedProtocolVersion = msg.protocolVersion ?? msg.v;
        _negotiatedCapabilities = List<String>.from(
          msg.capabilities ?? MacroDeckProtocol.v1BaselineCapabilities,
        );
        _reconnectAttempt = 0;
        _emitState(TransportState(
          status: TransportConnectionStatus.connected,
          hostName: msg.hostName,
        ));
        _startHeartbeat();
      },
      onAuthError: (msg) {
        if (epoch != _connectEpoch || _manualDisconnect) return;
        _handleAuthError(
          msg,
          isPairingSession: false,
          hostName: host.bonjourName,
        );
      },
    );

    _sendJson({
      'v': protocolVersion,
      'type': 'auth.hello',
      'clientId': _clientId,
      'deviceName': _deviceName,
      'platform': _platform,
      'deviceToken': host.deviceToken,
      if (sendProtocolMetadata) 'protocolVersion': protocolVersion,
      if (sendProtocolMetadata) 'minProtocolVersion': minProtocolVersion,
      if (sendProtocolMetadata && clientCapabilities != null)
        'capabilities': clientCapabilities,
    });
  }

  Future<_OpenedPinnedSocket> _openPinnedSocket({
    required String host,
    required int port,
    required String pinnedSha256,
    required int epoch,
  }) async {
    final uri = Uri(scheme: 'wss', host: host, port: port);
    var pinMismatchDetected = false;
    final httpClient = createPinnedHttpClient(
      pinnedSha256,
      onPinMismatch: () => pinMismatchDetected = true,
    );
    _pendingHttpClients.add(httpClient);
    // IMPORTANT: Always use IOWebSocketChannel.connect(..., customClient:) so dart:io
    // invokes badCertificateCallback for SHA-256 fingerprint pinning.
    final channel = IOWebSocketChannel.connect(
      uri,
      customClient: httpClient,
      connectTimeout: const Duration(seconds: 6),
    );
    try {
      await channel.ready;
      _pendingHttpClients.remove(httpClient);
      if (_isStaleAttempt(epoch)) {
        try {
          unawaited(channel.sink.close());
        } catch (_) {}
        httpClient.close(force: true);
        throw const _SupersededAttemptException();
      }
      return _OpenedPinnedSocket(channel, httpClient);
    } catch (e) {
      _pendingHttpClients.remove(httpClient);
      try {
        unawaited(channel.sink.close());
      } catch (_) {}
      httpClient.close(force: true);
      if (e is _SupersededAttemptException) rethrow;
      if (_isStaleAttempt(epoch)) {
        throw const _SupersededAttemptException();
      }
      if (pinMismatchDetected) {
        throw const _TlsPinMismatchException(
          'TLS certificate mismatch — Re-pair required.',
        );
      }
      rethrow;
    }
  }

  void _attachSocketListener({
    required bool isPairingSession,
    required int epoch,
    void Function(AuthPairedHostMessage)? onPaired,
    void Function(AuthOkHostMessage)? onAuthOk,
    void Function(AuthErrorHostMessage)? onAuthError,
    void Function(String reason)? onPairingClosedUnexpectedly,
  }) {
    final generation = _socketGeneration;
    _wsSubscription?.cancel();
    _wsSubscription = _channel?.stream.listen(
      (raw) {
        if (generation != _socketGeneration || epoch != _connectEpoch) return;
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
              errorCode: _currentState.errorCode,
              hostName: _currentState.hostName,
              message: _currentState.message,
              latencyMs: rtt.clamp(0, 9999),
            ));
          case UnknownHostMessage():
            // Unknown host message types are safely ignored without closing or reconnecting.
            break;
          default:
            break;
        }
        _messageController.add(msg);
      },
      onError: (Object error) {
        if (generation != _socketGeneration || epoch != _connectEpoch) return;
        if (isPairingSession) {
          onPairingClosedUnexpectedly?.call('Link error: $error');
          return;
        }
        if (!_manualDisconnect && !_reconnectHalted) {
          _emitState(TransportState(
            status: TransportConnectionStatus.error,
            errorCode: TransportErrorCode.connectionFailed,
            hostName: _activeHost?.bonjourName,
            message: 'Link error: $error',
          ));
          _scheduleReconnect();
        }
      },
      onDone: () {
        if (generation != _socketGeneration || epoch != _connectEpoch) return;
        if (isPairingSession) {
          onPairingClosedUnexpectedly?.call('Pairing connection closed.');
          return;
        }
        if (!_manualDisconnect && !_reconnectHalted) {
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
          'v': _negotiatedProtocolVersion,
          'type': 'ping',
          'ts': DateTime.now().millisecondsSinceEpoch,
        });
      }
    });
  }

  void _scheduleReconnect() {
    if (_manualDisconnect || _reconnectHalted || _activeHost == null) return;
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
    _sendJson(event.toJson(protocolVersion: _negotiatedProtocolVersion));
  }

  @override
  void selectProfile(String profileId, {bool pin = false}) {
    if (!_currentState.isConnected) return;
    _sendJson({
      'v': _negotiatedProtocolVersion,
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
    _advanceEpoch();
    _manualDisconnect = true;
    _reconnectHalted = false;
    _cancelTimers();
    _closePendingHttpClients();
    await _closeActiveSocket();
    _emitState(const TransportState.disconnected());
  }

  Future<void> _closeActiveSocket() async {
    _socketGeneration++;
    final sub = _wsSubscription;
    _wsSubscription = null;
    await sub?.cancel();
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
    _advanceEpoch();
    _manualDisconnect = true;
    _cancelTimers();
    _closePendingHttpClients();
    _closeActiveSocket();
    _stateController.close();
    _messageController.close();
  }
}
