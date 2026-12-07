import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'local_crypto.dart';

/// Provides the 256-bit key used to encrypt the local cache.
abstract class LocalKeyStore {
  Future<Uint8List?> getOrCreateKey();
  Future<void> deleteKey();
}

/// Stores a per-install random key in the platform keystore
/// (Android Keystore / iOS Keychain / Windows DPAPI / Linux libsecret).
///
/// If the keystore is unavailable (for example in unit tests or on an
/// unsupported platform) a process-wide fallback key is used. That keeps the
/// cache encrypted but means it cannot be read after the process exits, which
/// is the safe failure mode: the data is discarded and re-synced.
class SecureLocalKeyStore implements LocalKeyStore {
  SecureLocalKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _storageKey = 'rentdesk.local_cache_key.v1';

  static Uint8List? _processFallbackKey;

  final FlutterSecureStorage _storage;
  Uint8List? _cachedKey;

  @override
  Future<Uint8List?> getOrCreateKey() async {
    if (_cachedKey != null) return _cachedKey;

    if (kIsWeb) {
      // The web build is memory-only; the key only needs to live for the
      // current session.
      _cachedKey = _processFallbackKey ??= LocalCrypto.generateKey();
      return _cachedKey;
    }

    try {
      final existing = await _storage.read(key: _storageKey);
      if (existing != null && existing.isNotEmpty) {
        final decoded = LocalCrypto.decodeKey(existing);
        if (decoded != null) {
          _cachedKey = decoded;
          return _cachedKey;
        }
      }

      final generated = LocalCrypto.generateKey();
      await _storage.write(
        key: _storageKey,
        value: LocalCrypto.encodeKey(generated),
      );
      _cachedKey = generated;
      return _cachedKey;
    } catch (e) {
      debugPrint('SecureLocalKeyStore unavailable, using process key: $e');
      _cachedKey = _processFallbackKey ??= LocalCrypto.generateKey();
      return _cachedKey;
    }
  }

  @override
  Future<void> deleteKey() async {
    _cachedKey = null;
    if (kIsWeb) return;
    try {
      await _storage.delete(key: _storageKey);
    } catch (e) {
      debugPrint('SecureLocalKeyStore delete failed: $e');
    }
  }
}

/// Test helper that always returns a fixed key so encrypted caches can be
/// round-tripped without platform channels.
class FixedLocalKeyStore implements LocalKeyStore {
  FixedLocalKeyStore(Uint8List key) : _key = key;

  final Uint8List _key;

  @override
  Future<Uint8List?> getOrCreateKey() async => _key;

  @override
  Future<void> deleteKey() async {}
}
