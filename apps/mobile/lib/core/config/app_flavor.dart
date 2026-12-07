import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' as services;

/// Build flavor separating side-by-side Production (`prod`) and Debug (`debug`)
/// mobile installs (including standalone release builds of the `debug` flavor).
enum MacroDeckFlavor {
  prod,
  debug;

  static const String _dartDefineFlavor = String.fromEnvironment('APP_FLAVOR');

  bool get isDebug => this == MacroDeckFlavor.debug;

  String get displayName => isDebug ? 'Macro Deck Debug' : 'Macro Deck';

  String get shortLabel => isDebug ? 'DEBUG' : 'PROD';

  static String get buildModeLabel {
    if (kReleaseMode) return 'Release';
    if (kProfileMode) return 'Profile';
    return 'Debug';
  }

  static MacroDeckFlavor get current => resolve(
        dartDefineFlavor: _dartDefineFlavor,
        nativeFlavor: services.appFlavor,
        isDebugBuild: kDebugMode,
      );

  static MacroDeckFlavor resolve({
    String? dartDefineFlavor,
    String? nativeFlavor,
    required bool isDebugBuild,
  }) {
    final fromDefine = _parse(dartDefineFlavor);
    if (fromDefine != null) return fromDefine;

    final fromNative = _parse(nativeFlavor);
    if (fromNative != null) return fromNative;

    return isDebugBuild ? MacroDeckFlavor.debug : MacroDeckFlavor.prod;
  }

  static MacroDeckFlavor? _parse(String? raw) {
    if (raw == null) return null;
    switch (raw.trim().toLowerCase()) {
      case 'prod':
      case 'production':
      case 'release':
        return MacroDeckFlavor.prod;
      case 'debug':
      case 'dev':
      case 'development':
        return MacroDeckFlavor.debug;
      default:
        return null;
    }
  }
}
