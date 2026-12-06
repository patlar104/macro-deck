import 'dart:convert';

// MARK: - Profile & Widget Models (v1 — mirrors protocol/schema/v1/profile.schema.json)

enum DeckOrientation { portrait, landscape }

enum WidgetType {
  button('button'),
  toggle('toggle'),
  rotaryDial('rotary_dial'),
  slider('slider');

  final String wireValue;
  const WidgetType(this.wireValue);

  static WidgetType fromWire(String raw) => WidgetType.values.firstWhere(
    (e) => e.wireValue == raw,
    orElse: () => WidgetType.button,
  );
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
    return DeckProfile(
      schemaVersion: (json['schemaVersion'] as String?) ?? '1.0',
      id: json['id'] as String,
      name: json['name'] as String,
      icon: json['icon'] as String?,
      isDefault: (json['isDefault'] as bool?) ?? false,
      grid: DeckGridSpec.fromJson(json['grid'] as Map<String, dynamic>),
      widgets: (json['widgets'] as List<dynamic>? ?? const [])
          .map((w) => DeckWidget.fromJson(w as Map<String, dynamic>))
          .toList(),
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
    id: json['id'] as String,
    name: json['name'] as String,
    icon: json['icon'] as String?,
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
    columns: (json['columns'] as num).toInt(),
    rows: (json['rows'] as num).toInt(),
    orientation: json['orientation'] == 'landscape'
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
    required this.col,
    required this.row,
    this.colSpan = 1,
    this.rowSpan = 1,
    required this.style,
    required this.haptic,
    this.config = const WidgetConfig(),
  });

  factory DeckWidget.fromJson(Map<String, dynamic> json) => DeckWidget(
    id: json['id'] as String,
    type: WidgetType.fromWire(json['type'] as String),
    col: (json['col'] as num).toInt(),
    row: (json['row'] as num).toInt(),
    colSpan: (json['colSpan'] as num?)?.toInt() ?? 1,
    rowSpan: (json['rowSpan'] as num?)?.toInt() ?? 1,
    style: WidgetStyle.fromJson(json['style'] as Map<String, dynamic>),
    haptic: HapticSpec.fromJson(json['haptic'] as Map<String, dynamic>),
    config: json['config'] != null
        ? WidgetConfig.fromJson(json['config'] as Map<String, dynamic>)
        : const WidgetConfig(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.wireValue,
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
    label: (json['label'] as String?) ?? '',
    sublabel: json['sublabel'] as String?,
    icon: json['icon'] as String?,
    accentColor: (json['accentColor'] as String?) ?? '#F59E0B',
    material: WidgetMaterial.fromWire(json['material'] as String?),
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
    profile: HapticProfile.fromWire(json['profile'] as String?),
    intensity: ((json['intensity'] as num?)?.toDouble() ?? 0.85).clamp(0.0, 1.0),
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

  factory WidgetConfig.fromJson(Map<String, dynamic> json) => WidgetConfig(
    detentsPerRevolution: (json['detentsPerRevolution'] as num?)?.toInt() ?? 24,
    hasCenterButton: (json['hasCenterButton'] as bool?) ?? true,
    continuous: (json['continuous'] as bool?) ?? false,
    orientation: json['orientation'] == 'horizontal'
        ? SliderOrientation.horizontal
        : SliderOrientation.vertical,
    min: (json['min'] as num?)?.toDouble() ?? 0.0,
    max: (json['max'] as num?)?.toDouble() ?? 1.0,
    stepCount: (json['stepCount'] as num?)?.toInt() ?? 20,
    centerDetent: (json['centerDetent'] as bool?) ?? false,
    stateSource: json['stateSource'] as String?,
    holdable: (json['holdable'] as bool?) ?? false,
  );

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
    bundleId: json['bundleId'] as String,
    name: json['name'] as String,
    windowTitle: json['windowTitle'] as String?,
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
    active: json['active'] as bool?,
    value: (json['value'] as num?)?.toDouble(),
    muted: json['muted'] as bool?,
    label: json['label'] as String?,
    sublabel: json['sublabel'] as String?,
  );

  DeckWidgetState merge(DeckWidgetState patch) => DeckWidgetState(
    active: patch.active ?? active,
    value: patch.value ?? value,
    muted: patch.muted ?? muted,
    label: patch.label ?? label,
    sublabel: patch.sublabel ?? sublabel,
  );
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

  Map<String, dynamic> toJson() => {
    'v': 1,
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
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded['v'] != 1) return null;

    switch (decoded['type']) {
      case 'auth.paired':
        return AuthPairedHostMessage(
          hostId: decoded['hostId'] as String,
          hostName: decoded['hostName'] as String,
          deviceToken: decoded['deviceToken'] as String,
        );
      case 'auth.ok':
        return AuthOkHostMessage(
          hostId: decoded['hostId'] as String,
          hostName: decoded['hostName'] as String,
        );
      case 'auth.error':
        return AuthErrorHostMessage(
          code: decoded['code'] as String,
          message: decoded['message'] as String,
        );
      case 'profile.activate':
        final rawStates = decoded['initialState'] as Map<String, dynamic>?;
        final initialState = <String, DeckWidgetState>{};
        rawStates?.forEach((k, v) {
          if (v is Map<String, dynamic>) {
            initialState[k] = DeckWidgetState.fromJson(v);
          }
        });
        return ProfileActivateHostMessage(
          reason: (decoded['reason'] as String?) ?? 'initial_sync',
          activeApp: decoded['activeApp'] != null
              ? ActiveAppInfo.fromJson(decoded['activeApp'] as Map<String, dynamic>)
              : null,
          availableProfiles: (decoded['availableProfiles'] as List<dynamic>? ?? const [])
              .map((p) => ProfileSummary.fromJson(p as Map<String, dynamic>))
              .toList(),
          profile: DeckProfile.fromJson(decoded['profile'] as Map<String, dynamic>),
          initialState: initialState,
        );
      case 'state.patch':
        final rawUpdates = decoded['updates'] as Map<String, dynamic>? ?? const {};
        final updates = <String, DeckWidgetState>{};
        rawUpdates.forEach((k, v) {
          if (v is Map<String, dynamic>) {
            updates[k] = DeckWidgetState.fromJson(v);
          }
        });
        return StatePatchHostMessage(updates: updates);
      case 'haptic.preview':
        return HapticPreviewHostMessage(
          profile: HapticProfile.fromWire(decoded['profile'] as String?),
          intensity: ((decoded['intensity'] as num?)?.toDouble() ?? 0.9).clamp(0.0, 1.0),
        );
      case 'pong':
        return PongHostMessage(ts: (decoded['ts'] as num).toInt());
      default:
        return null;
    }
  }
}

class AuthPairedHostMessage extends HostMessage {
  final String hostId;
  final String hostName;
  final String deviceToken;
  const AuthPairedHostMessage({
    required this.hostId,
    required this.hostName,
    required this.deviceToken,
  });
}

class AuthOkHostMessage extends HostMessage {
  final String hostId;
  final String hostName;
  const AuthOkHostMessage({required this.hostId, required this.hostName});
}

class AuthErrorHostMessage extends HostMessage {
  final String code;
  final String message;
  const AuthErrorHostMessage({required this.code, required this.message});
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

// MARK: - QR Pairing URI Parser

class PairingPayload {
  final String hostId;
  final String bonjourName;
  final String hintHost;
  final int hintPort;
  final String fingerprintHex;
  final String pairingCode;

  const PairingPayload({
    required this.hostId,
    required this.bonjourName,
    required this.hintHost,
    required this.hintPort,
    required this.fingerprintHex,
    required this.pairingCode,
  });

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

    return PairingPayload(
      hostId: id,
      bonjourName: bonjour,
      hintHost: hostPart,
      hintPort: portPart,
      fingerprintHex: fp.toLowerCase(),
      pairingCode: code,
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
