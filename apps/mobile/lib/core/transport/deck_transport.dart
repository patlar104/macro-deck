import '../protocol/deck_models.dart';

enum TransportCapability {
  profileSync,
  contextSwitch,
  liveFeedback,
  macros,
  hidKeyboard,
}

enum TransportConnectionStatus {
  disconnected,
  resolving,
  connecting,
  authenticating,
  connected,
  error,
}

enum TransportErrorCode {
  none,
  tlsPinMismatch,
  hostIdentityMismatch,
  protocolError,
  invalidToken,
  pairingError,
  connectionFailed;

  /// Whether this error halts auto-reconnection until the user updates or re-pairs.
  bool get isFatal => switch (this) {
    TransportErrorCode.tlsPinMismatch ||
    TransportErrorCode.hostIdentityMismatch ||
    TransportErrorCode.protocolError ||
    TransportErrorCode.invalidToken => true,
    TransportErrorCode.none ||
    TransportErrorCode.pairingError ||
    TransportErrorCode.connectionFailed => false,
  };
}

class TransportState {
  final TransportConnectionStatus status;
  final TransportErrorCode errorCode;
  final String? hostName;
  final String? message;
  final int? latencyMs;

  const TransportState({
    required this.status,
    this.errorCode = TransportErrorCode.none,
    this.hostName,
    this.message,
    this.latencyMs,
  });

  const TransportState.disconnected([this.message])
      : status = TransportConnectionStatus.disconnected,
        errorCode = TransportErrorCode.none,
        hostName = null,
        latencyMs = null;

  bool get isConnected => status == TransportConnectionStatus.connected;
}

/// Persisted record for a paired macOS companion host.
/// Anchored on `hostId` (Bonjour TXT `id`) so DHCP IP reassignment never breaks auto-reconnect.
class PairedHost {
  final String hostId;
  final String bonjourName;
  final String pinnedCertSha256;
  final String deviceToken;
  final String lastKnownHost;
  final int lastKnownPort;

  const PairedHost({
    required this.hostId,
    required this.bonjourName,
    required this.pinnedCertSha256,
    required this.deviceToken,
    required this.lastKnownHost,
    required this.lastKnownPort,
  });

  PairedHost copyWith({
    String? bonjourName,
    String? deviceToken,
    String? lastKnownHost,
    int? lastKnownPort,
  }) => PairedHost(
    hostId: hostId,
    bonjourName: bonjourName ?? this.bonjourName,
    pinnedCertSha256: pinnedCertSha256,
    deviceToken: deviceToken ?? this.deviceToken,
    lastKnownHost: lastKnownHost ?? this.lastKnownHost,
    lastKnownPort: lastKnownPort ?? this.lastKnownPort,
  );

  factory PairedHost.fromJson(Map<String, dynamic> json) => PairedHost(
    hostId: jsonAsString(json['hostId']) ?? '',
    bonjourName: jsonAsString(json['bonjourName']) ?? 'Macro Deck Host',
    pinnedCertSha256: jsonAsString(json['pinnedCertSha256']) ?? '',
    deviceToken: jsonAsString(json['deviceToken']) ?? '',
    lastKnownHost: jsonAsString(json['lastKnownHost']) ?? '127.0.0.1',
    lastKnownPort: (jsonAsInt(json['lastKnownPort']) ?? 9443).clamp(1, 65535),
  );

  /// Tolerant parser for persisted host records that returns `null` when
  /// mandatory identity/pin/token/port fields are missing or corrupted.
  static PairedHost? tryFromJson(dynamic raw) {
    final map = jsonAsMap(raw);
    if (map == null) return null;
    final hostId = jsonAsString(map['hostId'])?.trim() ?? '';
    final pin = jsonAsString(map['pinnedCertSha256'])?.trim() ?? '';
    final token = jsonAsString(map['deviceToken'])?.trim() ?? '';
    final host = jsonAsString(map['lastKnownHost'])?.trim() ?? '';
    final port = jsonAsInt(map['lastKnownPort']);
    if (hostId.isEmpty ||
        pin.isEmpty ||
        token.isEmpty ||
        host.isEmpty ||
        port == null ||
        port <= 0 ||
        port > 65535) {
      return null;
    }
    final bonjourName = jsonAsString(map['bonjourName'])?.trim();
    return PairedHost(
      hostId: hostId,
      bonjourName: (bonjourName != null && bonjourName.isNotEmpty)
          ? bonjourName
          : 'Macro Deck Host',
      pinnedCertSha256: pin.toLowerCase(),
      deviceToken: token,
      lastKnownHost: host,
      lastKnownPort: port,
    );
  }

  Map<String, dynamic> toJson() => {
    'hostId': hostId,
    'bonjourName': bonjourName,
    'pinnedCertSha256': pinnedCertSha256,
    'deviceToken': deviceToken,
    'lastKnownHost': lastKnownHost,
    'lastKnownPort': lastKnownPort,
  };
}

class ResolvedEndpoint {
  final String host;
  final int port;
  const ResolvedEndpoint(this.host, this.port);
}

/// Resolves a paired Mac's live IP/port using its stable Bonjour `hostId`
/// rather than trusting a stale DHCP IP address.
abstract class HostEndpointResolver {
  Future<ResolvedEndpoint?> resolveByHostId(
    String hostId, {
    required String bonjourName,
    Duration timeout = const Duration(seconds: 3),
  });
}

/// Abstract controller transport contract supporting v1 pinned `wss://`
/// and future Phase 5 Android `BluetoothHidDevice` driverless fallback.
abstract class DeckTransport {
  Stream<TransportState> get stateStream;
  Stream<HostMessage> get messages;
  Set<TransportCapability> get capabilities;

  Future<PairedHost> pair({
    required PairingPayload payload,
    required String clientId,
    required String deviceName,
    required String platform,
  });

  Future<void> connectPaired({
    required PairedHost host,
    required String clientId,
    required String deviceName,
    required String platform,
  });

  Future<void> disconnect();
  void sendControlEvent(ControlEvent event);
  void selectProfile(String profileId, {bool pin = false});
  void dispose();
}
