import 'package:flutter/services.dart';
import '../protocol/deck_models.dart';

/// Platform-agnostic interface for ultra-low-latency tactile haptics.
/// Backed by pre-allocated Core Haptics players on iOS and `VibrationEffect.Composition`
/// on Android; easily mocked in Flutter widget tests.
abstract class TactileEngine {
  double get globalIntensity;
  set globalIntensity(double value);

  bool get muted;
  set muted(bool value);

  Future<bool> warmUp();
  Future<void> keyDown(HapticSpec spec);
  Future<void> keyUp(HapticSpec spec);
  Future<void> dialDetent({
    required double velocity,
    required HapticSpec spec,
    bool isAccent = false,
  });
  Future<void> sliderTick({
    required HapticSpec spec,
    bool isBoundary = false,
    bool isCenterDetent = false,
  });
  Future<void> profileSwitch();
  Future<void> preview(HapticProfile profile, {double intensity = 0.9});
}

class MethodChannelTactileEngine implements TactileEngine {
  static const MethodChannel _channel = MethodChannel('com.macrodeck/haptics');

  @override
  double globalIntensity = 1.0;

  @override
  bool muted = false;

  double _effective(double widgetIntensity) =>
      (widgetIntensity * globalIntensity).clamp(0.05, 1.0);

  @override
  Future<bool> warmUp() async {
    try {
      final supported = await _channel.invokeMethod<bool>('warmUp');
      return supported ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> keyDown(HapticSpec spec) async {
    if (muted) return;
    try {
      await _channel.invokeMethod<void>('keyDown', {
        'profile': spec.profile.wireValue,
        'intensity': _effective(spec.intensity),
      });
    } catch (_) {}
  }

  @override
  Future<void> keyUp(HapticSpec spec) async {
    if (muted) return;
    try {
      await _channel.invokeMethod<void>('keyUp', {
        'profile': spec.profile.wireValue,
        'intensity': _effective(spec.intensity),
      });
    } catch (_) {}
  }

  @override
  Future<void> dialDetent({
    required double velocity,
    required HapticSpec spec,
    bool isAccent = false,
  }) async {
    if (muted) return;
    try {
      await _channel.invokeMethod<void>('dialDetent', {
        'velocity': velocity.clamp(0.0, 1.0),
        'intensity': _effective(spec.intensity),
        'isAccent': isAccent,
      });
    } catch (_) {}
  }

  @override
  Future<void> sliderTick({
    required HapticSpec spec,
    bool isBoundary = false,
    bool isCenterDetent = false,
  }) async {
    if (muted) return;
    try {
      await _channel.invokeMethod<void>('sliderTick', {
        'intensity': _effective(spec.intensity),
        'isBoundary': isBoundary,
        'isCenterDetent': isCenterDetent,
      });
    } catch (_) {}
  }

  @override
  Future<void> profileSwitch() async {
    if (muted) return;
    try {
      await _channel.invokeMethod<void>('profileSwitch');
    } catch (_) {}
  }

  @override
  Future<void> preview(HapticProfile profile, {double intensity = 0.9}) async {
    final spec = HapticSpec(profile: profile, intensity: intensity);
    switch (profile) {
      case HapticProfile.mechanicalClick:
      case HapticProfile.softTap:
        await keyDown(spec);
      case HapticProfile.heavyDetent:
      case HapticProfile.fineDetent:
        await dialDetent(velocity: 0.7, spec: spec, isAccent: profile == HapticProfile.heavyDetent);
      case HapticProfile.rubberFader:
        await sliderTick(spec: spec, isCenterDetent: true);
    }
  }
}
