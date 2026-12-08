import 'dart:convert';
import 'dart:math' as math;

// MARK: - Protocol Constants & Safe JSON Accessors

abstract final class MacroDeckProtocol {
  static const int currentVersion = 1;
  static const int minSupportedVersion = 1;
  static const List<String> v1BaselineCapabilities = [
    'profile_sync',
    'context_switch',
    'live_feedback',
    'macros',
    'haptic_preview',
  ];
  static const List<String> defaultSupportedCapabilities = [
    'profile_sync',
    'context_switch',
    'live_feedback',
    'macros',
    'haptic_preview',
    'tolerant_grid',
  ];

  /// Shared version-range overlap check used across Bonjour discovery, QR pairing,
  /// and handshake negotiation.
  static bool isVersionRangeCompatible({
    required int localMin,
    required int localMax,
    required int remoteMin,
    required int remoteMax,
  }) {
    if (localMin < 1 || localMax < localMin) return false;
    if (remoteMin < 1 || remoteMax < remoteMin) return false;
    return localMin <= remoteMax && remoteMin <= localMax;
  }
}

String? jsonAsString(dynamic value) => value is String ? value : null;

int? jsonAsInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

double? jsonAsDouble(dynamic value) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  return null;
}

bool? jsonAsBool(dynamic value) => value is bool ? value : null;

Map<String, dynamic>? jsonAsMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    final result = <String, dynamic>{};
    value.forEach((key, val) {
      if (key is String) {
        result[key] = val;
      } else if (key != null) {
        result[key.toString()] = val;
      }
    });
    return result;
  }
  return null;
}

List<dynamic>? jsonAsList(dynamic value) => value is List ? value : null;

List<String>? jsonAsStringList(dynamic value) {
  final list = jsonAsList(value);
  if (list == null) return null;
  final result = <String>[];
  for (final item in list) {
    final str = jsonAsString(item);
    if (str != null && str.isNotEmpty) {
      result.add(str);
    }
  }
  return result;
}

// MARK: - Profile & Widget Models (v1 — mirrors protocol/schema/v1/profile.schema.json)

enum DeckOrientation { portrait, landscape }

enum WidgetType {
  button('button'),
  toggle('toggle'),
  rotaryDial('rotary_dial'),
  slider('slider'),
  unknown('unknown');

  final String wireValue;
  const WidgetType(this.wireValue);

  static WidgetType fromWire(String? raw) {
    if (raw == null) return WidgetType.unknown;
    return WidgetType.values.firstWhere(
      (e) => e != WidgetType.unknown && e.wireValue == raw,
      orElse: () => WidgetType.unknown,
    );
  }
}

enum WidgetMaterial {
  matte('matte'),
  anodized('anodized'),
  translucent('translucent');

  final String wireValue;
  const WidgetMaterial(this.wireValue);

  static WidgetMaterial fromWire(String? raw) => WidgetMaterial.values.firstWhere(
    (e) => e.wireValue == raw,
    orElse: () => WidgetMaterial.matte,
  );
}

enum HapticProfile {
  mechanicalClick('mechanical_click'),
  softTap('soft_tap'),
  heavyDetent('heavy_detent'),
  fineDetent('fine_detent'),
  rubberFader('rubber_fader');

  final String wireValue;
  const HapticProfile(this.wireValue);

  static HapticProfile fromWire(String? raw) => HapticProfile.values.firstWhere(
    (e) => e.wireValue == raw,
    orElse: () => HapticProfile.mechanicalClick,
  );
}

enum SliderOrientation { vertical, horizontal }

class DeckProfile {
  final String schemaVersion;
  final String id;
  final String name;
  final String? icon;
  final bool isDefault;
  final DeckGridSpec grid;
  final List<DeckWidget> widgets;

  const DeckProfile({
    this.schemaVersion = '1.0',
    required this.id,
    required this.name,
    this.icon,
    this.isDefault = false,
    required this.grid,
    required this.widgets,
  });

  factory DeckProfile.fromJson(Map<String, dynamic> json) {
    final gridMap = jsonAsMap(json['grid']);
    final rawWidgets = jsonAsList(json['widgets']) ?? const [];
    final widgets = <DeckWidget>[];
    for (final raw in rawWidgets) {
      final wMap = jsonAsMap(raw);
      if (wMap == null) continue;
      final widgetId = jsonAsString(wMap['id']);
      if (widgetId == null || widgetId.isEmpty) continue;
      widgets.add(DeckWidget.fromJson(wMap));
    }

    return DeckProfile(
      schemaVersion: jsonAsString(json['schemaVersion']) ?? '1.0',
      id: jsonAsString(json['id']) ?? '',
      name: jsonAsString(json['name']) ?? '',
      icon: jsonAsString(json['icon']),
      isDefault: jsonAsBool(json['isDefault']) ?? false,
      grid: gridMap != null
          ? DeckGridSpec.fromJson(gridMap)
          : const DeckGridSpec(),
      widgets: widgets,
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'id': id,
    'name': name,
    if (icon != null) 'icon': icon,
    'isDefault': isDefault,
    'grid': grid.toJson(),
    'widgets': widgets.map((w) => w.toJson()).toList(),
  };
}

class ProfileSummary {
  final String id;
  final String name;
  final String? icon;

  const ProfileSummary({required this.id, required this.name, this.icon});

  factory ProfileSummary.fromJson(Map<String, dynamic> json) => ProfileSummary(
    id: jsonAsString(json['id']) ?? '',
    name: jsonAsString(json['name']) ?? '',
    icon: jsonAsString(json['icon']),
  );
}

class DeckGridSpec {
  final int columns;
  final int rows;
  final DeckOrientation orientation;

  const DeckGridSpec({
    this.columns = 4,
    this.rows = 6,
    this.orientation = DeckOrientation.portrait,
  });

  factory DeckGridSpec.fromJson(Map<String, dynamic> json) => DeckGridSpec(
    columns: math.max(1, jsonAsInt(json['columns']) ?? 4),
    rows: math.max(1, jsonAsInt(json['rows']) ?? 6),
    orientation: jsonAsString(json['orientation']) == 'landscape'
        ? DeckOrientation.landscape
        : DeckOrientation.portrait,
  );

  Map<String, dynamic> toJson() => {
    'columns': columns,
    'rows': rows,
    'orientation': orientation.name,
  };
}

class DeckWidget {
  final String id;
  final WidgetType type;
  final String? rawType;
  final int col;
  final int row;
  final int colSpan;
  final int rowSpan;
  final WidgetStyle style;
  final HapticSpec haptic;
  final WidgetConfig config;

  const DeckWidget({
    required this.id,
    required this.type,
    this.rawType,
    required this.col,
    required this.row,
    this.colSpan = 1,
    this.rowSpan = 1,
    required this.style,
    required this.haptic,
    this.config = const WidgetConfig(),
  });

  factory DeckWidget.fromJson(Map<String, dynamic> json) {
    final wireType = jsonAsString(json['type']);
    final parsedType = WidgetType.fromWire(wireType);
    final styleMap = jsonAsMap(json['style']);
    final hapticMap = jsonAsMap(json['haptic']);
    final configMap = jsonAsMap(json['config']);

    return DeckWidget(
      id: jsonAsString(json['id']) ?? '',
      type: parsedType,
      rawType: parsedType == WidgetType.unknown ? wireType : null,
      col: math.max(0, jsonAsInt(json['col']) ?? 0),
      row: math.max(0, jsonAsInt(json['row']) ?? 0),
      colSpan: math.max(1, jsonAsInt(json['colSpan']) ?? 1),
      rowSpan: math.max(1, jsonAsInt(json['rowSpan']) ?? 1),
      style: styleMap != null
          ? WidgetStyle.fromJson(styleMap)
          : const WidgetStyle(label: ''),
      haptic: hapticMap != null
          ? HapticSpec.fromJson(hapticMap)
          : const HapticSpec(),
      config: configMap != null
          ? WidgetConfig.fromJson(configMap)
          : const WidgetConfig(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': rawType ?? type.wireValue,
    'col': col,
    'row': row,
    'colSpan': colSpan,
    'rowSpan': rowSpan,
    'style': style.toJson(),
    'haptic': haptic.toJson(),
    'config': config.toJson(),
  };
}

class WidgetStyle {
  final String label;
  final String? sublabel;
  final String? icon;
  final String accentColor;
  final WidgetMaterial material;

  const WidgetStyle({
    required this.label,
    this.sublabel,
    this.icon,
    this.accentColor = '#F59E0B',
    this.material = WidgetMaterial.matte,
  });

  factory WidgetStyle.fromJson(Map<String, dynamic> json) => WidgetStyle(
    label: jsonAsString(json['label']) ?? '',
    sublabel: jsonAsString(json['sublabel']),
    icon: jsonAsString(json['icon']),
    accentColor: jsonAsString(json['accentColor']) ?? '#F59E0B',
    material: WidgetMaterial.fromWire(jsonAsString(json['material'])),
  );

  Map<String, dynamic> toJson() => {
    'label': label,
    if (sublabel != null) 'sublabel': sublabel,
    if (icon != null) 'icon': icon,
    'accentColor': accentColor,
    'material': material.wireValue,
  };
}

class HapticSpec {
  final HapticProfile profile;
  final double intensity;

  const HapticSpec({
    this.profile = HapticProfile.mechanicalClick,
    this.intensity = 0.85,
  });

  factory HapticSpec.fromJson(Map<String, dynamic> json) => HapticSpec(
    profile: HapticProfile.fromWire(jsonAsString(json['profile'])),
    intensity: (jsonAsDouble(json['intensity']) ?? 0.85).clamp(0.0, 1.0),
  );

  Map<String, dynamic> toJson() => {
    'profile': profile.wireValue,
    'intensity': intensity,
  };
}

class WidgetConfig {
  final int detentsPerRevolution;
  final bool hasCenterButton;
  final bool continuous;
  final SliderOrientation orientation;
  final double min;
  final double max;
  final int stepCount;
  final bool centerDetent;
  final String? stateSource;
  final bool holdable;

  const WidgetConfig({
    this.detentsPerRevolution = 24,
    this.hasCenterButton = true,
    this.continuous = false,
    this.orientation = SliderOrientation.vertical,
    this.min = 0.0,
    this.max = 1.0,
    this.stepCount = 20,
    this.centerDetent = false,
    this.stateSource,
    this.holdable = false,
  });

  factory WidgetConfig.fromJson(Map<String, dynamic> json) {
    final rawDetents = jsonAsInt(json['detentsPerRevolution']);
    final rawStepCount = jsonAsInt(json['stepCount']);
    return WidgetConfig(
      detentsPerRevolution: rawDetents == null ? 24 : math.max(6, rawDetents),
      hasCenterButton: jsonAsBool(json['hasCenterButton']) ?? true,
      continuous: jsonAsBool(json['continuous']) ?? false,
      orientation: jsonAsString(json['orientation']) == 'horizontal'
          ? SliderOrientation.horizontal
          : SliderOrientation.vertical,
      min: jsonAsDouble(json['min']) ?? 0.0,
      max: jsonAsDouble(json['max']) ?? 1.0,
      stepCount: rawStepCount == null ? 20 : math.max(2, rawStepCount),
      centerDetent: jsonAsBool(json['centerDetent']) ?? false,
      stateSource: jsonAsString(json['stateSource']),
      holdable: jsonAsBool(json['holdable']) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'detentsPerRevolution': detentsPerRevolution,
    'hasCenterButton': hasCenterButton,
    'continuous': continuous,
    'orientation': orientation.name,
    'min': min,
    'max': max,
    'stepCount': stepCount,
    'centerDetent': centerDetent,
    if (stateSource != null) 'stateSource': stateSource,
    'holdable': holdable,
  };
}

// MARK: - Wire Protocol Messages (v1)

class ActiveAppInfo {
  final String bundleId;
  final String name;
  final String? windowTitle;

  const ActiveAppInfo({
    required this.bundleId,
    required this.name,
    this.windowTitle,
  });

  factory ActiveAppInfo.fromJson(Map<String, dynamic> json) => ActiveAppInfo(
    bundleId: jsonAsString(json['bundleId']) ?? '',
    name: jsonAsString(json['name']) ?? '',
    windowTitle: jsonAsString(json['windowTitle']),
  );
}

class DeckWidgetState {
  final bool? active;
  final double? value;
  final bool? muted;
  final String? label;
  final String? sublabel;

  const DeckWidgetState({
    this.active,
    this.value,
    this.muted,
    this.label,
    this.sublabel,
  });

  factory DeckWidgetState.fromJson(Map<String, dynamic> json) => DeckWidgetState(
    active: jsonAsBool(json['active']),
    value: jsonAsDouble(json['value']),
    muted: jsonAsBool(json['muted']),
    label: jsonAsString(json['label']),
    sublabel: jsonAsString(json['sublabel']),
  );

  DeckWidgetState merge(DeckWidgetState patch) => DeckWidgetState(
    active: patch.active ?? active,
    value: patch.value ?? value,
    muted: patch.muted ?? muted,
    label: patch.label ?? label,
    sublabel: patch.sublabel ?? sublabel,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeckWidgetState &&
          active == other.active &&
          value == other.value &&
          muted == other.muted &&
          label == other.label &&
          sublabel == other.sublabel;

  @override
  int get hashCode => Object.hash(active, value, muted, label, sublabel);
}

enum ControlEventKind {
  press('press'),
  release('release'),
  longPress('long_press'),
  dialStep('dial_step'),
  centerPress('center_press'),
  centerRelease('center_release'),
  sliderChange('slider_change');

  final String wireValue;
  const ControlEventKind(this.wireValue);
}

class ControlEvent {
  final String widgetId;
  final ControlEventKind event;
  final int? delta;
  final double? value;
  final double? velocity;
  final int ts;

  ControlEvent({
    required this.widgetId,
    required this.event,
    this.delta,
    this.value,
    this.velocity,
    int? ts,
  }) : ts = ts ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson({
    int protocolVersion = MacroDeckProtocol.currentVersion,
  }) => {
    'v': protocolVersion,
    'type': 'control.event',
    'widgetId': widgetId,
    'event': event.wireValue,
    if (delta != null) 'delta': delta,
    if (value != null) 'value': value,
    if (velocity != null) 'velocity': velocity,
    'ts': ts,
  };
}

sealed class HostMessage {
  const HostMessage();

  static HostMessage? decode(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      final map = jsonAsMap(decoded);
      if (map == null) return null;

      final v = jsonAsInt(map['v']);
      if (v == null || v < 1) return null;

      final type = jsonAsString(map['type']);
      if (type == null || type.isEmpty) return null;

      switch (type) {
        case 'auth.paired':
          final hostId = jsonAsString(map['hostId']);
          final hostName = jsonAsString(map['hostName']);
          final deviceToken = jsonAsString(map['deviceToken']);
          if (hostId == null || hostName == null || deviceToken == null) {
            return null;
          }
          return AuthPairedHostMessage(
            v: v,
            hostId: hostId,
            hostName: hostName,
            deviceToken: deviceToken,
            protocolVersion: jsonAsInt(map['protocolVersion']),
            minProtocolVersion: jsonAsInt(map['minProtocolVersion']),
            capabilities: jsonAsStringList(map['capabilities']),
          );
        case 'auth.ok':
          final hostId = jsonAsString(map['hostId']);
          final hostName = jsonAsString(map['hostName']);
          if (hostId == null || hostName == null) {
            return null;
          }
          return AuthOkHostMessage(
            v: v,
            hostId: hostId,
            hostName: hostName,
            protocolVersion: jsonAsInt(map['protocolVersion']),
            minProtocolVersion: jsonAsInt(map['minProtocolVersion']),
            capabilities: jsonAsStringList(map['capabilities']),
          );
        case 'auth.error':
          return AuthErrorHostMessage(
            v: v,
            code: jsonAsString(map['code']) ?? 'unknown',
            message: jsonAsString(map['message']) ?? 'Authentication error',
          );
        case 'profile.activate':
          final profileMap = jsonAsMap(map['profile']);
          if (profileMap == null) return null;

          final rawStates = jsonAsMap(map['initialState']);
          final initialState = <String, DeckWidgetState>{};
          rawStates?.forEach((k, val) {
            final stateMap = jsonAsMap(val);
            if (stateMap != null) {
              initialState[k] = DeckWidgetState.fromJson(stateMap);
            }
          });

          final activeAppMap = jsonAsMap(map['activeApp']);
          final activeApp = activeAppMap != null
              ? ActiveAppInfo.fromJson(activeAppMap)
              : null;

          final rawProfiles = jsonAsList(map['availableProfiles']) ?? const [];
          final availableProfiles = <ProfileSummary>[];
          for (final item in rawProfiles) {
            final pMap = jsonAsMap(item);
            if (pMap != null) {
              final summary = ProfileSummary.fromJson(pMap);
              if (summary.id.isNotEmpty) {
                availableProfiles.add(summary);
              }
            }
          }

          return ProfileActivateHostMessage(
            reason: jsonAsString(map['reason']) ?? 'initial_sync',
            activeApp: activeApp,
            availableProfiles: availableProfiles,
            profile: DeckProfile.fromJson(profileMap),
            initialState: initialState,
          );
        case 'state.patch':
          final rawUpdates = jsonAsMap(map['updates']) ?? const {};
          final updates = <String, DeckWidgetState>{};
          rawUpdates.forEach((k, val) {
            final stateMap = jsonAsMap(val);
            if (stateMap != null) {
              updates[k] = DeckWidgetState.fromJson(stateMap);
            }
          });
          return StatePatchHostMessage(updates: updates);
        case 'haptic.preview':
          return HapticPreviewHostMessage(
            profile: HapticProfile.fromWire(jsonAsString(map['profile'])),
            intensity: (jsonAsDouble(map['intensity']) ?? 0.9).clamp(0.0, 1.0),
          );
        case 'pong':
          final ts = jsonAsInt(map['ts']);
          if (ts == null) return null;
          return PongHostMessage(ts: ts);
        default:
          return UnknownHostMessage(type);
      }
    } catch (_) {
      return null;
    }
  }
}

class AuthPairedHostMessage extends HostMessage {
  final int v;
  final String hostId;
  final String hostName;
  final String deviceToken;
  final int? protocolVersion;
  final int? minProtocolVersion;
  final List<String>? capabilities;

  const AuthPairedHostMessage({
    this.v = 1,
    required this.hostId,
    required this.hostName,
    required this.deviceToken,
    this.protocolVersion,
    this.minProtocolVersion,
    this.capabilities,
  });
}

class AuthOkHostMessage extends HostMessage {
  final int v;
  final String hostId;
  final String hostName;
  final int? protocolVersion;
  final int? minProtocolVersion;
  final List<String>? capabilities;

  const AuthOkHostMessage({
    this.v = 1,
    required this.hostId,
    required this.hostName,
    this.protocolVersion,
    this.minProtocolVersion,
    this.capabilities,
  });
}

class AuthErrorHostMessage extends HostMessage {
  final int v;
  final String code;
  final String message;

  const AuthErrorHostMessage({
    this.v = 1,
    required this.code,
    required this.message,
  });
}

class ProfileActivateHostMessage extends HostMessage {
  final String reason;
  final ActiveAppInfo? activeApp;
  final List<ProfileSummary> availableProfiles;
  final DeckProfile profile;
  final Map<String, DeckWidgetState> initialState;

  const ProfileActivateHostMessage({
    required this.reason,
    this.activeApp,
    this.availableProfiles = const [],
    required this.profile,
    this.initialState = const {},
  });
}

class StatePatchHostMessage extends HostMessage {
  final Map<String, DeckWidgetState> updates;
  const StatePatchHostMessage({required this.updates});
}

class HapticPreviewHostMessage extends HostMessage {
  final HapticProfile profile;
  final double intensity;
  const HapticPreviewHostMessage({required this.profile, required this.intensity});
}

class PongHostMessage extends HostMessage {
  final int ts;
  const PongHostMessage({required this.ts});
}

class UnknownHostMessage extends HostMessage {
  final String type;
  const UnknownHostMessage(this.type);
}

// MARK: - QR Pairing URI Parser

class PairingPayload {
  final String hostId;
  final String bonjourName;
  final String hintHost;
  final int hintPort;
  final String fingerprintHex;
  final String pairingCode;
  final int protocolVersion;
  final int minProtocolVersion;
  final List<String>? capabilities;

  const PairingPayload({
    required this.hostId,
    required this.bonjourName,
    required this.hintHost,
    required this.hintPort,
    required this.fingerprintHex,
    required this.pairingCode,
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

  static PairingPayload? tryParse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'macrodeck' || uri.host != 'pair') {
      return null;
    }
    final q = uri.queryParameters;
    final id = q['id'];
    final bonjour = q['bonjour'];
    final hint = q['hint'];
    final fp = q['fp'];
    final code = q['code'];
    if (id == null || id.isEmpty ||
        bonjour == null || bonjour.isEmpty ||
        hint == null || !hint.contains(':') ||
        fp == null || fp.length != 64 ||
        code == null || code.length < 6) {
      return null;
    }

    final lastColon = hint.lastIndexOf(':');
    final hostPart = hint.substring(0, lastColon);
    final portPart = int.tryParse(hint.substring(lastColon + 1));
    if (hostPart.isEmpty || portPart == null || portPart <= 0 || portPart > 65535) {
      return null;
    }

    final pvAttr = q['pv']?.trim();
    final int pv;
    if (pvAttr == null || pvAttr.isEmpty) {
      pv = 1;
    } else {
      final pvRaw = int.tryParse(pvAttr);
      if (pvRaw == null || pvRaw < 1) return null;
      pv = pvRaw;
    }

    final minvAttr = q['minv']?.trim();
    final int minv;
    if (minvAttr == null || minvAttr.isEmpty) {
      minv = pv;
    } else {
      final minvRaw = int.tryParse(minvAttr);
      if (minvRaw == null || minvRaw < 1) return null;
      minv = minvRaw;
    }
    final capsRaw = q['caps'];
    final caps = capsRaw
        ?.split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    return PairingPayload(
      hostId: id,
      bonjourName: bonjour,
      hintHost: hostPart,
      hintPort: portPart,
      fingerprintHex: fp.toLowerCase(),
      pairingCode: code,
      protocolVersion: pv,
      minProtocolVersion: minv,
      capabilities: caps,
    );
  }
}

// MARK: - Built-in Offline Demo Deck (for testing hardware feel before pairing)

DeckProfile buildDemoDeckProfile() => const DeckProfile(
  id: 'demo-offline',
  name: 'Hardware Sandbox',
  icon: 'dial.medium',
  isDefault: true,
  grid: DeckGridSpec(columns: 4, rows: 6),
  widgets: [
    DeckWidget(
      id: 'demo-spotlight',
      type: WidgetType.button,
      col: 0,
      row: 0,
      colSpan: 2,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'SPOTLIGHT',
        sublabel: '⌘ SPACE',
        icon: 'magnifyingglass',
        accentColor: '#F59E0B',
        material: WidgetMaterial.anodized,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.9),
    ),
    DeckWidget(
      id: 'demo-capture',
      type: WidgetType.button,
      col: 2,
      row: 0,
      colSpan: 2,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'CAPTURE',
        sublabel: '⇧⌘4',
        icon: 'camera.viewfinder',
        accentColor: '#38BDF8',
        material: WidgetMaterial.anodized,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.85),
    ),
    DeckWidget(
      id: 'demo-shift',
      type: WidgetType.button,
      col: 0,
      row: 1,
      colSpan: 1,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'SHIFT',
        sublabel: 'HOLD',
        icon: 'shift',
        accentColor: '#A78BFA',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.8),
      config: WidgetConfig(holdable: true),
    ),
    DeckWidget(
      id: 'demo-undo',
      type: WidgetType.button,
      col: 1,
      row: 1,
      colSpan: 1,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'UNDO',
        sublabel: '⌘Z',
        icon: 'arrow.uturn.backward',
        accentColor: '#FB7185',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.85),
    ),
    DeckWidget(
      id: 'demo-copy',
      type: WidgetType.button,
      col: 2,
      row: 1,
      colSpan: 1,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'COPY',
        sublabel: '⌘C',
        icon: 'doc.on.doc',
        accentColor: '#34D399',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.softTap, intensity: 0.75),
    ),
    DeckWidget(
      id: 'demo-paste',
      type: WidgetType.button,
      col: 3,
      row: 1,
      colSpan: 1,
      rowSpan: 1,
      style: WidgetStyle(
        label: 'PASTE',
        sublabel: '⌘V',
        icon: 'clipboard',
        accentColor: '#34D399',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.softTap, intensity: 0.75),
    ),
    DeckWidget(
      id: 'demo-dial',
      type: WidgetType.rotaryDial,
      col: 0,
      row: 2,
      colSpan: 2,
      rowSpan: 2,
      style: WidgetStyle(
        label: 'ENCODER',
        sublabel: '24 DETENTS',
        icon: 'dial.medium',
        accentColor: '#F59E0B',
        material: WidgetMaterial.anodized,
      ),
      haptic: HapticSpec(profile: HapticProfile.heavyDetent, intensity: 0.9),
      config: WidgetConfig(detentsPerRevolution: 24, hasCenterButton: true),
    ),
    DeckWidget(
      id: 'demo-vol',
      type: WidgetType.slider,
      col: 2,
      row: 2,
      colSpan: 1,
      rowSpan: 4,
      style: WidgetStyle(
        label: 'VOLUME',
        sublabel: 'FADER',
        icon: 'speaker.wave.2',
        accentColor: '#10B981',
        material: WidgetMaterial.anodized,
      ),
      haptic: HapticSpec(profile: HapticProfile.rubberFader, intensity: 0.85),
      config: WidgetConfig(
        orientation: SliderOrientation.vertical,
        stepCount: 20,
        centerDetent: true,
      ),
    ),
    DeckWidget(
      id: 'demo-play',
      type: WidgetType.button,
      col: 3,
      row: 2,
      colSpan: 1,
      rowSpan: 2,
      style: WidgetStyle(
        label: 'PLAY',
        sublabel: 'MEDIA',
        icon: 'playpause.fill',
        accentColor: '#F59E0B',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.95),
    ),
    DeckWidget(
      id: 'demo-prev',
      type: WidgetType.button,
      col: 0,
      row: 4,
      colSpan: 1,
      rowSpan: 2,
      style: WidgetStyle(
        label: 'PREV',
        icon: 'backward.fill',
        accentColor: '#94A3B8',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.8),
    ),
    DeckWidget(
      id: 'demo-next',
      type: WidgetType.button,
      col: 1,
      row: 4,
      colSpan: 1,
      rowSpan: 2,
      style: WidgetStyle(
        label: 'NEXT',
        icon: 'forward.fill',
        accentColor: '#94A3B8',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.8),
    ),
    DeckWidget(
      id: 'demo-mute',
      type: WidgetType.toggle,
      col: 3,
      row: 4,
      colSpan: 1,
      rowSpan: 2,
      style: WidgetStyle(
        label: 'MUTE',
        icon: 'speaker.slash.fill',
        accentColor: '#EF4444',
        material: WidgetMaterial.matte,
      ),
      haptic: HapticSpec(profile: HapticProfile.mechanicalClick, intensity: 0.9),
    ),
  ],
);
