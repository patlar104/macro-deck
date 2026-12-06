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

class TransportState {
  final TransportConnectionStatus status;
  final String? hostName;
  final String? message;
  final int? latencyMs;

  const TransportState({
    required this.status,
    this.hostName,
    this.message,
    this.latencyMs,
  });

  const TransportState.disconnected([this.message])
      : status = TransportConnectionStatus.disconnected,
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
    hostId: json['hostId'] as String,
    bonjourName: json['bonjourName'] as String,
    pinnedCertSha256: json['pinnedCertSha256'] as String,
    deviceToken: json['deviceToken'] as String,
    lastKnownHost: json['lastKnownHost'] as String,
    lastKnownPort: (json['lastKnownPort'] as num).toInt(),
  );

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
