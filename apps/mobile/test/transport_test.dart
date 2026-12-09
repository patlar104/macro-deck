import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macro_deck_mobile/core/protocol/deck_models.dart';
import 'package:macro_deck_mobile/core/transport/bonjour_discovery.dart';
import 'package:macro_deck_mobile/core/transport/deck_transport.dart';
import 'package:macro_deck_mobile/core/transport/tls_websocket_transport.dart';

// Deterministic self-signed ECDSA P-256 test certificates (CN=host_a, CN=host_b, SAN=127.0.0.1/localhost)
const _hostAFingerprintHex =
    'fb53d73dc9f106f667fc39cb599b12e39dab352d3f629b5319e0d327dd0b765f';
const _hostACertPem = '''-----BEGIN CERTIFICATE-----
MIIBczCCARigAwIBAgIUZckW4n9I0virUQnZ+Deq53FOmMowCgYIKoZIzj0EAwIw
ETEPMA0GA1UEAwwGaG9zdF9hMB4XDTI2MTIwNzE5NTY0NFoXDTM2MTIwNDE5NTY0
NFowETEPMA0GA1UEAwwGaG9zdF9hMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE
V8Y8TbL361b7Q4wjgIO7v3xFrQW2RkXkND0KAaZ0XIbPwefoAob/2OCGkjFk2drM
vtElINo4xaXffSUndnjGHKNOMEwwHQYDVR0OBBYEFEUx+tv4TheLJkuCx8JCiSW8
dNDTMA8GA1UdEwEB/wQFMAMBAf8wGgYDVR0RBBMwEYcEfwAAAYIJbG9jYWxob3N0
MAoGCCqGSM49BAMCA0kAMEYCIQD3Ndz2dOu7wy54xEuLYIxXYpUJ8aRCiF+/IyRz
C7eFqAIhAMdN19KF56cEVeyrRqEmdrcbVAnnV0Mp1QrHby7UV+8O
-----END CERTIFICATE-----''';
const _hostAKeyPem = '''-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg7sjjNWXGmFkp0tWT
7RU+fNPXZ6spemViLQYBTb8qz9ShRANCAARXxjxNsvfrVvtDjCOAg7u/fEWtBbZG
ReQ0PQoBpnRchs/B5+gChv/Y4IaSMWTZ2sy+0SUg2jjFpd99JSd2eMYc
-----END PRIVATE KEY-----''';

const _hostBCertPem = '''-----BEGIN CERTIFICATE-----
MIIBczCCARigAwIBAgIUfQmG6InD1bq2N302M4X1A/M52TMwCgYIKoZIzj0EAwIw
ETEPMA0GA1UEAwwGaG9zdF9iMB4XDTI2MTIwNzE5NTY0NFoXDTM2MTIwNDE5NTY0
NFowETEPMA0GA1UEAwwGaG9zdF9iMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE
4yg4ayeImzSiEvMvi76g1/Pv61qkYIsjNGhbI79HYfadlYLt7hxWwwgONnM18UPE
/NcYCk34g2ywBlKlW9WlKqNOMEwwHQYDVR0OBBYEFPWjCrHJ6U3JBfdtFRj48Rh+
mU07MA8GA1UdEwEB/wQFMAMBAf8wGgYDVR0RBBMwEYcEfwAAAYIJbG9jYWxob3N0
MAoGCCqGSM49BAMCA0kAMEYCIQCvZlrziztGlvA5cCqMUGpjIwhRDplwL9QfoDJM
xXnNWQIhAJ7h4ICUtWmAecLVCBNyeYTEQv3Clz0Fyq5sV+tG+i7f
-----END CERTIFICATE-----''';
const _hostBKeyPem = '''-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgHPQPqcoLz+/aepz7
4DIsXFiVTILGvMwehm14GfXLflihRANCAATjKDhrJ4ibNKIS8y+LvqDX8+/rWqRg
iyM0aFsjv0dh9p2Vgu3uHFbDCA42czXxQ8T81xgKTfiDbLAGUqVb1aUq
-----END PRIVATE KEY-----''';

class _NoopEndpointResolver implements HostEndpointResolver {
  @override
  Future<ResolvedEndpoint?> resolveByHostId(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  }) async => null;
}

class _DelayedEndpointResolver implements HostEndpointResolver {
  final Completer<ResolvedEndpoint?> completer = Completer<ResolvedEndpoint?>();
  final Completer<void> started = Completer<void>();

  @override
  Future<ResolvedEndpoint?> resolveByHostId(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  }) {
    if (!started.isCompleted) {
      started.complete();
    }
    return completer.future;
  }
}

Future<
  ({
    HttpServer server,
    int port,
    List<WebSocket> sockets,
    List<Map<String, dynamic>> receivedMessages,
  })
>
_startMockWssServer({
  required String certPem,
  required String keyPem,
  required Future<void> Function(
    WebSocket socket,
    Map<String, dynamic> message,
    int connectionIndex,
  ) onClientMessage,
  void Function(int connectionIndex)? onConnection,
}) async {
  final ctx = SecurityContext()
    ..useCertificateChainBytes(utf8.encode(certPem))
    ..usePrivateKeyBytes(utf8.encode(keyPem));
  final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
  final sockets = <WebSocket>[];
  final received = <Map<String, dynamic>>[];
  var connCount = 0;

  unawaited(() async {
    await for (final req in server) {
      final idx = ++connCount;
      onConnection?.call(idx);
      final ws = await WebSocketTransformer.upgrade(req);
      sockets.add(ws);
      ws.listen((raw) async {
        if (raw is String) {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          received.add(map);
          await onClientMessage(ws, map, idx);
        }
      });
    }
  }());

  return (
    server: server,
    port: server.port,
    sockets: sockets,
    receivedMessages: received,
  );
}

void main() {
  HttpOverrides.global = null;

  group('TlsWebSocketTransport Live Loopback wss:// Mismatch & Resilience', () {
    test('TLS pin mismatch during connectPaired emits tlsPinMismatch and halts auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostBCertPem,
        keyPem: _hostBKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (_, _, _) async {},
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      // Wait longer than initial 1s reconnect backoff to verify reconnect is halted
      await Future<void>.delayed(const Duration(milliseconds: 1250));

      // TLS handshake is rejected inside badCertificateCallback before HTTP upgrade,
      // so zero upgraded WebSocket requests occur and zero reconnect attempts follow.
      expect(connections, 0);
      expect(
        states.where((s) => s.status == TransportConnectionStatus.connecting),
        hasLength(1),
        reason: 'TLS pin mismatch must NOT auto-reconnect',
      );
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.tlsPinMismatch);
      expect(states.last.message, contains('Re-pair required'));
    });

    test('TLS pin mismatch during pair() rejects with tlsPinMismatch and does not auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostBCertPem,
        keyPem: _hostBKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (_, _, _) async {},
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await expectLater(
        transport.pair(
          payload: PairingPayload(
            hostId: 'host-a',
            bonjourName: 'Studio Mac',
            hintHost: '127.0.0.1',
            hintPort: mock.port,
            fingerprintHex: _hostAFingerprintHex,
            pairingCode: '123456',
          ),
          clientId: 'c1',
          deviceName: 'iPhone',
          platform: 'ios',
        ),
        throwsA(anything),
      );

      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(connections, 0);
      expect(
        states.where((s) => s.status == TransportConnectionStatus.connecting),
        hasLength(1),
      );
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.tlsPinMismatch);
      expect(states.last.message, contains('Re-pair required'));
    });

    test('Host identity mismatch on auth.ok emits hostIdentityMismatch and halts auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.ok',
              'hostId': 'DIFFERENT-HOST-ID',
              'hostName': 'Imposter Mac',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'expected-host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(connections, 1);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.hostIdentityMismatch);
      expect(states.last.message, contains('Re-pair required'));
    });

    test('Host identity mismatch on auth.paired during pair() emits hostIdentityMismatch and halts auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.pair') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.paired',
              'hostId': 'WRONG-PAIR-HOST-ID',
              'hostName': 'Imposter Mac',
              'deviceToken': 'tok-bad',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await expectLater(
        transport.pair(
          payload: PairingPayload(
            hostId: 'expected-host-a',
            bonjourName: 'Studio Mac',
            hintHost: '127.0.0.1',
            hintPort: mock.port,
            fingerprintHex: _hostAFingerprintHex,
            pairingCode: '123456',
          ),
          clientId: 'c1',
          deviceName: 'iPhone',
          platform: 'ios',
        ),
        throwsA(anything),
      );

      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(connections, 1);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.hostIdentityMismatch);
      expect(states.last.message, contains('Re-pair required'));
    });

    test('invalid_token emits invalidToken and halts auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.error',
              'code': 'invalid_token',
              'message': 'Revoked',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'revoked-tok',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(connections, 1);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.invalidToken);
      expect(states.last.message, contains('Re-pair required'));
    });

    test('Handshake protocol_error emits protocolError with Update required and halts auto-reconnect', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 2,
              'type': 'auth.error',
              'code': 'protocol_error',
              'message': 'Incompatible protocol version',
            }));
            await ws.close();
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 1250));
      expect(connections, 1);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.protocolError);
      expect(states.last.message, contains('Update required'));
    });

    test('Post-auth protocol_error, unknown top-level host message, and negotiated v propagation keep session healthy', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 2,
              'type': 'auth.ok',
              'hostId': 'host-a',
              'hostName': 'Studio Mac',
              'protocolVersion': 2,
              'minProtocolVersion': 1,
              'capabilities': ['profile_sync', 'live_feedback'],
            }));
            // Immediately push an unknown future message AND a post-auth non-fatal protocol_error
            ws.add(jsonEncode({
              'v': 2,
              'type': 'future.telemetry_batch',
              'samples': [1, 2, 3],
            }));
            ws.add(jsonEncode({
              'v': 2,
              'type': 'auth.error',
              'code': 'protocol_error',
              'message': 'Non-fatal post-auth notice',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(
        endpointResolver: _NoopEndpointResolver(),
        protocolVersion: 2,
        minProtocolVersion: 1,
      );
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(connections, 1);
      expect(states.last.status, TransportConnectionStatus.connected);
      expect(transport.negotiatedProtocolVersion, 2);
      expect(transport.negotiatedCapabilities, ['profile_sync', 'live_feedback']);

      // Outbound control.event and profile.select must use negotiated v == 2
      transport.sendControlEvent(ControlEvent(widgetId: 'btn-1', event: ControlEventKind.press));
      transport.selectProfile('p-2', pin: true);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final controlMsg = mock.receivedMessages.firstWhere((m) => m['type'] == 'control.event');
      expect(controlMsg['v'], 2);
      final selectMsg = mock.receivedMessages.firstWhere((m) => m['type'] == 'profile.select');
      expect(selectMsg['v'], 2);
      expect(states.last.status, TransportConnectionStatus.connected);
    });

    test('Legacy v1 host omitting protocolVersion and capabilities defaults to v=1 and v1BaselineCapabilities', () async {
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.ok',
              'hostId': 'host-a',
              'hostName': 'Legacy Mac',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(endpointResolver: _NoopEndpointResolver());
      addTearDown(transport.dispose);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Legacy Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(transport.negotiatedProtocolVersion, 1);
      expect(transport.negotiatedCapabilities, MacroDeckProtocol.v1BaselineCapabilities);
    });

    test('disconnect() during delayed resolveByHostId suppresses stale connectPaired attempt', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.ok',
              'hostId': 'host-a',
              'hostName': 'Studio Mac',
            }));
          }
        },
      );
      addTearDown(mock.server.close);

      final resolver = _DelayedEndpointResolver();
      final transport = TlsWebSocketTransport(endpointResolver: resolver);
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      final connectFuture = transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Studio Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await resolver.started.future;
      await transport.disconnect();

      // Release delayed resolution after disconnect()
      resolver.completer.complete(ResolvedEndpoint('127.0.0.1', mock.port));
      await connectFuture;
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(connections, 0);
      expect(states.last.status, TransportConnectionStatus.disconnected);
      expect(
        states.where((s) => s.status == TransportConnectionStatus.connected || s.status == TransportConnectionStatus.authenticating),
        isEmpty,
      );
    });

    test('pair() during delayed connectPaired resolution does not let stale attempt clobber pairing', () async {
      var hostAConnections = 0;
      final mockA = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => hostAConnections++,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.hello') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.ok',
              'hostId': 'host-a',
              'hostName': 'Old Mac',
            }));
          }
        },
      );
      addTearDown(mockA.server.close);

      final mockB = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onClientMessage: (ws, msg, _) async {
          if (msg['type'] == 'auth.pair') {
            ws.add(jsonEncode({
              'v': 1,
              'type': 'auth.paired',
              'hostId': 'host-b',
              'hostName': 'New Mac',
              'deviceToken': 'tok-new-b',
            }));
          }
        },
      );
      addTearDown(mockB.server.close);

      final resolver = _DelayedEndpointResolver();
      final transport = TlsWebSocketTransport(endpointResolver: resolver);
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      final staleConnectFuture = transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Old Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-old',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mockA.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await resolver.started.future;

      final paired = await transport.pair(
        payload: PairingPayload(
          hostId: 'host-b',
          bonjourName: 'New Mac',
          hintHost: '127.0.0.1',
          hintPort: mockB.port,
          fingerprintHex: _hostAFingerprintHex,
          pairingCode: '123456',
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      // Now unblock the stale host-a resolver after pair() succeeded
      resolver.completer.complete(ResolvedEndpoint('127.0.0.1', mockA.port));
      await staleConnectFuture;
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(paired.hostId, 'host-b');
      expect(hostAConnections, 0);
      expect(states.last.status, TransportConnectionStatus.connected);
      expect(states.last.hostName, 'New Mac');
    });

    test('Incompatible PairingPayload halts pre-connect with protocolError without opening socket', () async {
      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (_, _, _) async {},
      );
      addTearDown(mock.server.close);

      final transport = TlsWebSocketTransport(
        endpointResolver: _NoopEndpointResolver(),
        protocolVersion: 1,
        minProtocolVersion: 1,
      );
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await expectLater(
        transport.pair(
          payload: PairingPayload(
            hostId: 'host-a',
            bonjourName: 'Future Mac',
            hintHost: '127.0.0.1',
            hintPort: mock.port,
            fingerprintHex: _hostAFingerprintHex,
            pairingCode: '123456',
            protocolVersion: 3,
            minProtocolVersion: 2,
          ),
          clientId: 'c1',
          deviceName: 'iPhone',
          platform: 'ios',
        ),
        throwsA(isA<StateError>()),
      );

      await Future<void>.delayed(Duration.zero);
      expect(connections, 0);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.protocolError);
      expect(states.last.message, contains('Update required'));
    });

    test('Incompatible Bonjour DiscoveredMacHost halts connectPaired pre-connect without opening socket', () async {
      final originalPlatform = BonsoirPlatformInterface.instance;
      addTearDown(() => BonsoirPlatformInterface.instance = originalPlatform);

      final fakePlatform = _FakeTransportBonsoirPlatform();
      BonsoirPlatformInterface.instance = fakePlatform;

      var connections = 0;
      final mock = await _startMockWssServer(
        certPem: _hostACertPem,
        keyPem: _hostAKeyPem,
        onConnection: (_) => connections++,
        onClientMessage: (_, _, _) async {},
      );
      addTearDown(mock.server.close);

      final discovery = BonjourDiscoveryService();
      addTearDown(discovery.dispose);
      await discovery.startDiscovery();
      fakePlatform.action.emitEvent(BonsoirDiscoveryServiceResolvedEvent(
        service: BonsoirService.ignoreNorms(
          name: 'Future Mac',
          type: '_macrodeck._tcp',
          hostAddresses: ['127.0.0.1'],
          port: mock.port,
          attributes: {
            'id': 'host-a',
            'v': '2',
            'pv': '3',
            'minv': '2',
            'fp': _hostAFingerprintHex.substring(0, 16),
          },
        ),
      ));
      await Future<void>.delayed(Duration.zero);

      final transport = TlsWebSocketTransport(
        endpointResolver: discovery,
        protocolVersion: 1,
        minProtocolVersion: 1,
      );
      addTearDown(transport.dispose);
      final states = <TransportState>[];
      final sub = transport.stateStream.listen(states.add);
      addTearDown(sub.cancel);

      await transport.connectPaired(
        host: PairedHost(
          hostId: 'host-a',
          bonjourName: 'Future Mac',
          pinnedCertSha256: _hostAFingerprintHex,
          deviceToken: 'tok-1',
          lastKnownHost: '127.0.0.1',
          lastKnownPort: mock.port,
        ),
        clientId: 'c1',
        deviceName: 'iPhone',
        platform: 'ios',
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(connections, 0);
      expect(states.last.status, TransportConnectionStatus.error);
      expect(states.last.errorCode, TransportErrorCode.protocolError);
      expect(states.last.message, contains('Update required'));
    });
  });
}

class _FakeDiscoveryAction extends BonsoirAction<BonsoirDiscoveryEvent>
    with ServiceResolver {
  final StreamController<BonsoirDiscoveryEvent> _controller =
      StreamController<BonsoirDiscoveryEvent>.broadcast();
  bool _stopped = false;

  void emitEvent(BonsoirDiscoveryEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  @override
  Stream<BonsoirDiscoveryEvent>? get eventStream => _controller.stream;

  @override
  Future<void> initialize() async => _stopped = false;

  @override
  bool get isReady => !_stopped;

  @override
  bool get isStopped => _stopped;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {
    _stopped = true;
    await _controller.close();
  }

  @override
  FutureOr<void> resolveService(BonsoirService service) {}

  @override
  FutureOr<bool> supportsMdnsHostname() => true;
}

class _FakeTransportBonsoirPlatform extends BonsoirPlatformInterface {
  final _FakeDiscoveryAction action = _FakeDiscoveryAction();

  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(
    BonsoirService service, {
    bool printLogs = false,
  }) => throw UnimplementedError();

  @override
  BonsoirAction<BonsoirDiscoveryEvent> createDiscoveryAction(
    String type, {
    bool printLogs = false,
  }) => action;
}
