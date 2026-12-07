import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/haptics/tactile_engine.dart';
import '../../core/protocol/deck_models.dart';
import '../../core/storage/host_storage.dart';
import '../../core/transport/bonjour_discovery.dart';
import '../../core/transport/deck_transport.dart';
import '../../core/transport/tls_websocket_transport.dart';

class DeckAppState {
  final TransportState transport;
  final PairedHost? pairedHost;
  final DeckProfile activeProfile;
  final ActiveAppInfo? activeApp;
  final List<ProfileSummary> availableProfiles;
  final Map<String, DeckWidgetState> widgetStates;
  final double hapticIntensity;
  final bool hapticsMuted;
  final bool keepScreenAwake;

  const DeckAppState({
    required this.transport,
    this.pairedHost,
    required this.activeProfile,
    this.activeApp,
    this.availableProfiles = const [],
    this.widgetStates = const {},
    this.hapticIntensity = 1.0,
    this.hapticsMuted = false,
    this.keepScreenAwake = true,
  });

  DeckAppState copyWith({
    TransportState? transport,
    PairedHost? pairedHost,
    bool clearPairedHost = false,
    DeckProfile? activeProfile,
    ActiveAppInfo? activeApp,
    bool clearActiveApp = false,
    List<ProfileSummary>? availableProfiles,
    Map<String, DeckWidgetState>? widgetStates,
    double? hapticIntensity,
    bool? hapticsMuted,
    bool? keepScreenAwake,
  }) => DeckAppState(
    transport: transport ?? this.transport,
    pairedHost: clearPairedHost ? null : (pairedHost ?? this.pairedHost),
    activeProfile: activeProfile ?? this.activeProfile,
    activeApp: clearActiveApp ? null : (activeApp ?? this.activeApp),
    availableProfiles: availableProfiles ?? this.availableProfiles,
    widgetStates: widgetStates ?? this.widgetStates,
    hapticIntensity: hapticIntensity ?? this.hapticIntensity,
    hapticsMuted: hapticsMuted ?? this.hapticsMuted,
    keepScreenAwake: keepScreenAwake ?? this.keepScreenAwake,
  );
}

final tactileEngineProvider = Provider<TactileEngine>((ref) {
  final engine = MethodChannelTactileEngine();
  engine.warmUp();
  return engine;
});

final bonjourDiscoveryProvider = Provider<BonjourDiscoveryService>((ref) {
  final svc = BonjourDiscoveryService();
  ref.onDispose(() => svc.dispose());
  return svc;
});

final hostStorageProvider = Provider<HostStorage>((ref) => HostStorage());

typedef DeckTransportFactory = DeckTransport Function(
  BonjourDiscoveryService discovery,
  void Function(PairedHost updatedHost) onHostEndpointUpdated,
);

final deckTransportFactoryProvider = Provider<DeckTransportFactory>((ref) {
  return (discovery, onHostEndpointUpdated) => TlsWebSocketTransport(
    endpointResolver: discovery,
    onHostEndpointUpdated: onHostEndpointUpdated,
  );
});

final deckControllerProvider =
    NotifierProvider<DeckController, DeckAppState>(DeckController.new);

class DeckController extends Notifier<DeckAppState> {
  late DeckTransport _transport;
  StreamSubscription<TransportState>? _stateSub;
  StreamSubscription<HostMessage>? _msgSub;
  String _clientId = '';

  @override
  DeckAppState build() {
    final discovery = ref.watch(bonjourDiscoveryProvider);
    final storage = ref.watch(hostStorageProvider);
    final createTransport = ref.watch(deckTransportFactoryProvider);

    _transport = createTransport(
      discovery,
      (updated) {
        storage.savePairedHost(updated);
        state = state.copyWith(pairedHost: updated);
      },
    );

    _stateSub = _transport.stateStream.listen(_onTransportState);
    _msgSub = _transport.messages.listen(_onHostMessage);

    ref.onDispose(() {
      _stateSub?.cancel();
      _msgSub?.cancel();
      _transport.dispose();
    });

    Future.microtask(_bootstrap);

    return DeckAppState(
      transport: const TransportState.disconnected('Sandbox mode — Pair a Mac to control'),
      activeProfile: buildDemoDeckProfile(),
      widgetStates: const {
        'demo-vol': DeckWidgetState(value: 0.62, muted: false),
      },
    );
  }

  Future<void> _bootstrap() async {
    final storage = ref.read(hostStorageProvider);
    _clientId = await storage.getOrCreateClientId();
    final savedHost = await storage.loadPairedHost();
    if (savedHost != null) {
      state = state.copyWith(pairedHost: savedHost);
      await _transport.connectPaired(
        host: savedHost,
        clientId: _clientId,
        deviceName: _deviceName(),
        platform: _platformName(),
      );
    }
  }

  Future<void> pairWithPayload(PairingPayload payload) async {
    final storage = ref.read(hostStorageProvider);
    if (_clientId.isEmpty) {
      _clientId = await storage.getOrCreateClientId();
    }
    final paired = await _transport.pair(
      payload: payload,
      clientId: _clientId,
      deviceName: _deviceName(),
      platform: _platformName(),
    );
    await storage.savePairedHost(paired);
    state = state.copyWith(pairedHost: paired);
  }

  Future<void> reconnect() async {
    final host = state.pairedHost;
    if (host == null) return;
    if (_clientId.isEmpty) {
      _clientId = await ref.read(hostStorageProvider).getOrCreateClientId();
    }
    await _transport.connectPaired(
      host: host,
      clientId: _clientId,
      deviceName: _deviceName(),
      platform: _platformName(),
    );
  }

  Future<void> forgetPairedHost() async {
    await _transport.disconnect();
    await ref.read(hostStorageProvider).clearPairedHost();
    await _updateWakeLock(false);
    state = state.copyWith(
      clearPairedHost: true,
      clearActiveApp: true,
      activeProfile: buildDemoDeckProfile(),
      availableProfiles: const [],
      transport: const TransportState.disconnected('Unpaired — Sandbox mode'),
    );
  }

  void sendControlEvent(ControlEvent event) {
    if (state.transport.isConnected) {
      _transport.sendControlEvent(event);
    } else {
      // Offline hardware sandbox feedback for local toggle/slider testing
      if (event.widgetId == 'demo-mute' && event.event == ControlEventKind.press) {
        final curr = state.widgetStates['demo-mute']?.active ?? false;
        final next = !curr;
        final vol = state.widgetStates['demo-vol'] ?? const DeckWidgetState(value: 0.62);
        state = state.copyWith(widgetStates: {
          ...state.widgetStates,
          'demo-mute': DeckWidgetState(active: next, muted: next),
          'demo-vol': vol.merge(DeckWidgetState(muted: next)),
        });
      }
    }
  }

  void selectProfile(String profileId, {bool pin = false}) {
    _transport.selectProfile(profileId, pin: pin);
  }

  void setHapticIntensity(double value) {
    final clamped = value.clamp(0.1, 1.0);
    ref.read(tactileEngineProvider).globalIntensity = clamped;
    state = state.copyWith(hapticIntensity: clamped);
  }

  void setHapticsMuted(bool muted) {
    ref.read(tactileEngineProvider).muted = muted;
    state = state.copyWith(hapticsMuted: muted);
  }

  Future<void> setKeepScreenAwake(bool enabled) async {
    state = state.copyWith(keepScreenAwake: enabled);
    await _updateWakeLock(enabled && state.transport.isConnected);
  }

  void _onTransportState(TransportState next) {
    state = state.copyWith(transport: next);
    _updateWakeLock(next.isConnected && state.keepScreenAwake);
  }

  void _onHostMessage(HostMessage msg) {
    final haptics = ref.read(tactileEngineProvider);
    switch (msg) {
      case ProfileActivateHostMessage():
        if (msg.reason == 'context_switch' &&
            msg.profile.id != state.activeProfile.id) {
          haptics.profileSwitch();
        }
        final interactiveIds = _interactiveWidgetIds(msg.profile);
        final filteredInitial = <String, DeckWidgetState>{};
        msg.initialState.forEach((widgetId, widgetState) {
          if (interactiveIds.contains(widgetId)) {
            filteredInitial[widgetId] = widgetState;
          }
        });
        state = state.copyWith(
          activeProfile: msg.profile,
          activeApp: msg.activeApp,
          clearActiveApp: msg.activeApp == null,
          availableProfiles: msg.availableProfiles,
          widgetStates: filteredInitial,
        );
      case StatePatchHostMessage():
        if (msg.updates.isEmpty) return;
        final interactiveIds = _interactiveWidgetIds(state.activeProfile);
        Map<String, DeckWidgetState>? merged;
        msg.updates.forEach((widgetId, patch) {
          if (!interactiveIds.contains(widgetId)) return;
          final currentMap = merged ?? state.widgetStates;
          final existing = currentMap[widgetId];
          final next = existing != null ? existing.merge(patch) : patch;
          if (existing != next) {
            merged ??= Map<String, DeckWidgetState>.from(state.widgetStates);
            merged![widgetId] = next;
          }
        });
        if (merged != null) {
          state = state.copyWith(widgetStates: merged);
        }
      case HapticPreviewHostMessage():
        haptics.preview(msg.profile, intensity: msg.intensity);
      case UnknownHostMessage():
        break;
      default:
        break;
    }
  }

  Set<String> _interactiveWidgetIds(DeckProfile profile) => {
    for (final widget in profile.widgets)
      if (widget.type != WidgetType.unknown) widget.id,
  };

  Future<void> _updateWakeLock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  String _platformName() {
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return 'other';
  }

  String _deviceName() {
    try {
      return Platform.localHostname.isNotEmpty
          ? Platform.localHostname
          : (Platform.isIOS ? 'iPhone' : 'Android Device');
    } catch (_) {
      return 'Mobile Deck';
    }
  }
}
