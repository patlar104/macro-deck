import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../transport/deck_transport.dart';

/// Persists client identity and paired macOS hosts (anchored by Bonjour `hostId` + pinned cert SHA-256)
/// inside platform secure storage (iOS Keychain / Android EncryptedSharedPreferences).
class HostStorage {
  static const _clientIdKey = 'macrodeck.client_id';
  static const _pairedHostKey = 'macrodeck.paired_host.v1';

  final FlutterSecureStorage _storage;

  HostStorage([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  Future<String> getOrCreateClientId() async {
    final existing = await _storage.read(key: _clientIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final created = const Uuid().v4();
    await _storage.write(key: _clientIdKey, value: created);
    return created;
  }

  Future<PairedHost?> loadPairedHost() async {
    final raw = await _storage.read(key: _pairedHostKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return PairedHost.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> savePairedHost(PairedHost host) async {
    await _storage.write(key: _pairedHostKey, value: jsonEncode(host.toJson()));
  }

  Future<void> clearPairedHost() async {
    await _storage.delete(key: _pairedHostKey);
  }
}
