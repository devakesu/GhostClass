import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ghostclass/models/user.dart';
import 'package:ghostclass/providers/academic_provider.dart';
import 'package:ghostclass/services/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Keys for all secure storage entries.
/// Centralised here so key names never drift across the codebase.
abstract final class _Keys {
  static const ezygoToken = 'ezygo_token';
  static const supabaseUserId = 'supabase_user_id';
  static const ezygoUserId = 'ezygo_user_id';
  static const username = 'username';
  static const settings = 'user_settings';
  static const profile = 'user_profile';
  static const termsVersion = 'terms_version';
  static const stealthInfo = 'browser_stealth_info';
  static const academicState = 'academic_state';
  static const fcmToken = 'fcm_token';
  static const attestationResult = 'attestation_result';
  static const cacheEncryptionKey = 'cache_encryption_key';
}

/// Wraps [FlutterSecureStorage] with typed helpers.
///
/// All values are encrypted at rest via AES on Android (Keystore) and
/// Keychain on iOS/macOS — no plaintext is ever written to disk.
class SecureStorageService {
  SecureStorageService([
    FlutterSecureStorage? storage,
    Directory? cacheDirOverride,
  ]) : _storage =
           storage ??
           const FlutterSecureStorage(
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.first_unlock,
             ),
           ),
       _cacheDirOverride = cacheDirOverride;

  final FlutterSecureStorage _storage;
  final Directory? _cacheDirOverride;
  enc.Key? _cachedAesKey;
  Directory? _resolvedCacheDir;

  @visibleForTesting
  FlutterSecureStorage get storage => _storage;

  Future<enc.Key> _getOrCreateCacheKey() async {
    if (_cachedAesKey != null) return _cachedAesKey!;
    try {
      final existing = await _safeRead(key: _Keys.cacheEncryptionKey);
      if (existing != null && existing.isNotEmpty) {
        _cachedAesKey = enc.Key.fromBase64(existing);
        return _cachedAesKey!;
      }
    } on Object catch (_) {}

    final randomKey = enc.Key.fromSecureRandom(32);
    try {
      await _safeWrite(key: _Keys.cacheEncryptionKey, value: randomKey.base64);
    } on Object catch (e) {
      AppLogger.w('SecureStorage: Could not persist cache encryption key: $e');
    }
    _cachedAesKey = randomKey;
    return randomKey;
  }

  Future<Directory> _getCacheDirectory() async {
    if (_resolvedCacheDir != null) return _resolvedCacheDir!;

    final override = _cacheDirOverride;
    if (override != null) {
      if (!override.existsSync()) {
        override.createSync(recursive: true);
      }
      _resolvedCacheDir = override;
      return override;
    }
    Directory? baseDir;
    try {
      baseDir = await getApplicationSupportDirectory();
    } on Object catch (_) {
      baseDir = Directory.systemTemp;
    }
    final cacheDir = Directory(p.join(baseDir.path, 'ghostclass_enc_cache'));
    if (!cacheDir.existsSync()) {
      cacheDir.createSync(recursive: true);
    }
    _resolvedCacheDir = cacheDir;
    return cacheDir;
  }

  Future<File> _getCacheFile(String key) async {
    final dir = await _getCacheDirectory();
    final hash = sha256.convert(utf8.encode(key)).toString();
    return File(p.join(dir.path, 'cache_$hash.bin'));
  }

  // ─── Safe Storage Helpers ──────────────────────────────────────────────────

  bool _keystoreUnavailable = false;

  Future<void> _safeWrite({required String key, required String value}) async {
    try {
      await _storage.write(key: key, value: value);
    } on Object catch (e, st) {
      if (_keystoreUnavailable) {
        AppLogger.d(
          'SecureStorage: Skipping write for $key (keystore unavailable)',
        );
        rethrow;
      }
      final healed = await _selfHeal(e);
      if (healed) {
        try {
          await _storage.write(key: key, value: value);
          return;
        } on Object catch (retryErr, retrySt) {
          AppLogger.e(
            'SecureStorage: Write failed after self-heal for key: $key',
            retryErr,
            retrySt,
          );
          rethrow;
        }
      }
      AppLogger.e('SecureStorage: Error during write of key: $key', e, st);
      rethrow;
    }
  }

  Future<String?> _safeRead({required String key}) async {
    try {
      return await _storage.read(key: key);
    } on Object catch (e, st) {
      if (_keystoreUnavailable) {
        if (_isUnrecoverableError(e)) return null;
        rethrow;
      }
      await _selfHeal(e);
      if (_isUnrecoverableError(e)) {
        AppLogger.w('SecureStorage: Cleared unreadable key $key after heal');
        return null;
      }
      AppLogger.e('SecureStorage: Error during read of key: $key', e, st);
      rethrow;
    }
  }

  Future<void> _safeDelete({required String key}) async {
    try {
      await _storage.delete(key: key);
    } on Object catch (e, st) {
      if (_keystoreUnavailable) {
        AppLogger.d(
          'SecureStorage: Skipping delete for $key (keystore unavailable)',
        );
        rethrow;
      }
      final healed = await _selfHeal(e);
      if (healed) {
        try {
          await _storage.delete(key: key);
          return;
        } on Object catch (retryErr, retrySt) {
          AppLogger.e(
            'SecureStorage: Delete failed after self-heal for key: $key',
            retryErr,
            retrySt,
          );
          rethrow;
        }
      }
      AppLogger.e('SecureStorage: Error during delete of key: $key', e, st);
      rethrow;
    }
  }

  Future<void> _safeDeleteAll() async {
    try {
      await _storage.deleteAll();
    } on Object catch (e, st) {
      AppLogger.e('SecureStorage: Error during deleteAll', e, st);
      // If deleteAll fails, we can't do much, but we still catch to avoid crashing
    }
  }

  bool _isUnrecoverableError(Object error) {
    final errStr = error.toString();
    return errStr.contains('storage_key_error') ||
        errStr.contains('KeyStoreException') ||
        errStr.contains('javax.crypto.AEADBadTagException');
  }

  Future<bool> _selfHeal(Object error) async {
    if (_keystoreUnavailable || !_isUnrecoverableError(error)) {
      if (!_isUnrecoverableError(error)) {
        AppLogger.w(
          'SecureStorage: Transient error detected ($error), skipping self-heal.',
        );
      }
      return false;
    }
    AppLogger.w(
      'SecureStorage: Executing self-healing routine due to unrecoverable exception: $error',
    );
    try {
      await _storage.deleteAll();
      return true;
    } on Object catch (e, st) {
      _keystoreUnavailable = true;
      AppLogger.e(
        'SecureStorage: Self-healing deleteAll failed; disabling retries for this session',
        e,
        st,
      );
      return false;
    }
  }

  // ─── EzyGo Token ─────────────────────────────────────────────────────────

  Future<void> saveEzygoToken(String token) => token.trim().isEmpty
      ? _safeDelete(key: _Keys.ezygoToken)
      : _safeWrite(key: _Keys.ezygoToken, value: token);

  Future<String?> getEzygoToken() => _safeRead(key: _Keys.ezygoToken);

  /// Return `null` if the stored token is missing or empty to avoid callers
  /// accidentally treating an empty string as a valid token.
  Future<String?> getNormalizedEzygoToken() async {
    final raw = await _safeRead(key: _Keys.ezygoToken);
    if (raw == null) return null;
    final t = raw.trim();
    return t.isEmpty ? null : t;
  }

  Future<void> clearEzygoToken() => _safeDelete(key: _Keys.ezygoToken);

  // ─── FCM Token ───────────────────────────────────────────────────────────

  Future<void> saveFcmToken(String token) => token.trim().isEmpty
      ? _safeDelete(key: _Keys.fcmToken)
      : _safeWrite(key: _Keys.fcmToken, value: token);

  Future<String?> getFcmToken() => _safeRead(key: _Keys.fcmToken);

  Future<String?> getNormalizedFcmToken() async {
    final raw = await _safeRead(key: _Keys.fcmToken);
    if (raw == null) return null;
    final t = raw.trim();
    return t.isEmpty ? null : t;
  }

  // ─── Supabase User ID ────────────────────────────────────────────────────

  Future<void> saveSupabaseUserId(String id) =>
      _safeWrite(key: _Keys.supabaseUserId, value: id);

  Future<String?> getSupabaseUserId() => _safeRead(key: _Keys.supabaseUserId);

  // ─── EzyGo User ID & Username ────────────────────────────────────────────

  Future<void> saveEzygoUserId(String id) =>
      _safeWrite(key: _Keys.ezygoUserId, value: id);

  Future<String?> getEzygoUserId() => _safeRead(key: _Keys.ezygoUserId);

  Future<void> saveUsername(String username) =>
      _safeWrite(key: _Keys.username, value: username);

  Future<String?> getUsername() => _safeRead(key: _Keys.username);

  // ─── User Profile ────────────────────────────────────────────────────────

  Future<void> saveUserProfile(UserProfile profile) =>
      _safeWrite(key: _Keys.profile, value: jsonEncode(profile.toJson()));

  Future<UserProfile?> getUserProfile() async {
    final raw = await _safeRead(key: _Keys.profile);
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      // Backwards compatibility for old profile structure if needed,
      // but here we just rely on fromJson
      return UserProfile.fromJson(data);
    } on Object catch (e) {
      AppLogger.e('SecureStorage: Error decoding profile', e);
      return null;
    }
  }

  // ─── User Settings ───────────────────────────────────────────────────────

  /// Persists user settings as a JSON blob.
  Future<void> saveSettings(UserSettings settings) =>
      _safeWrite(key: _Keys.settings, value: jsonEncode(settings.toJson()));

  /// Returns `null` if no settings have been saved yet.
  Future<UserSettings?> getSettings() async {
    final raw = await _safeRead(key: _Keys.settings);
    if (raw == null) return null;
    try {
      return UserSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object catch (e, st) {
      AppLogger.e('SecureStorage: Error decoding settings', e, st);
      return null;
    }
  }

  // ─── Terms Acceptance ───────────────────────────────────────────────────

  Future<void> saveTermsVersion(String version) {
    final trimmed = version.trim();
    return trimmed.isEmpty
        ? _safeDelete(key: _Keys.termsVersion)
        : _safeWrite(key: _Keys.termsVersion, value: trimmed);
  }

  Future<String?> getTermsVersion() async {
    final raw = await _safeRead(key: _Keys.termsVersion);
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  // ─── Browser Stealth Info ───────────────────────────────────────────────

  Future<void> saveStealthInfo(StealthInfo info) =>
      _safeWrite(key: _Keys.stealthInfo, value: jsonEncode(info.toJson()));

  Future<StealthInfo?> getStealthInfo() async {
    final raw = await _safeRead(key: _Keys.stealthInfo);
    if (raw == null) return null;
    try {
      return StealthInfo.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object catch (e, st) {
      AppLogger.e('SecureStorage: Error decoding stealth info', e, st);
      return null;
    }
  }

  // ─── Generic TTL Cache ──────────────────────────────────────────────────

  /// Persists generic JSON-serializable API responses to an AES-GCM encrypted file,
  /// reserving FlutterSecureStorage exclusively for encryption keys, tokens, and credentials.
  Future<void> saveCachedData(
    String key,
    dynamic data, {
    Duration ttl = const Duration(hours: 24),
  }) async {
    final expiry = DateTime.now().add(ttl).millisecondsSinceEpoch;
    final payload = {'data': data, 'expiry': expiry};
    try {
      final keyBytes = await _getOrCreateCacheKey();
      final iv = enc.IV.fromSecureRandom(12); // Standard 96-bit AES-GCM IV
      final encrypter = enc.Encrypter(enc.AES(keyBytes, mode: enc.AESMode.gcm));
      final jsonStr = jsonEncode(payload);
      final encrypted = encrypter.encrypt(jsonStr, iv: iv);

      final combined = Uint8List.fromList([...iv.bytes, ...encrypted.bytes]);
      final file = await _getCacheFile(key);
      await file.writeAsBytes(combined, flush: true);
    } on Object catch (e, st) {
      AppLogger.e(
        'SecureStorage: Error writing encrypted cache file for $key',
        e,
        st,
      );
    }
  }

  /// Returns cached data if it exists and has not expired.
  /// Checks AES-GCM encrypted file cache first, then falls back to legacy secure storage.
  Future<dynamic> getCachedData(String key) async {
    try {
      final file = await _getCacheFile(key);
      if (file.existsSync()) {
        final bytes = await file.readAsBytes();
        if (bytes.length > 12) {
          final ivBytes = bytes.sublist(0, 12);
          final cipherBytes = bytes.sublist(12);
          final keyBytes = await _getOrCreateCacheKey();
          final encrypter = enc.Encrypter(
            enc.AES(keyBytes, mode: enc.AESMode.gcm),
          );
          final decrypted = encrypter.decrypt(
            enc.Encrypted(cipherBytes),
            iv: enc.IV(ivBytes),
          );
          final decoded = jsonDecode(decrypted) as Map<String, dynamic>;
          final expiry = decoded['expiry'] as int;
          if (DateTime.now().millisecondsSinceEpoch > expiry) {
            try {
              await file.delete();
            } on Object catch (_) {}
            return null;
          }
          return decoded['data'];
        }
      }
    } on Object catch (e) {
      AppLogger.d(
        'SecureStorage: Error reading encrypted cache file for $key: $e',
      );
    }

    // Fallback: check legacy secure storage cache
    final raw = await _safeRead(key: 'cache_$key');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final expiry = decoded['expiry'] as int;
      if (DateTime.now().millisecondsSinceEpoch > expiry) {
        await _safeDelete(key: 'cache_$key');
        return null;
      }
      return decoded['data'];
    } on Object {
      AppLogger.e('SecureStorage: Error decoding cache for $key');
      return null;
    }
  }

  // ─── Academic State ───────────────────────────────────────────────────────

  Future<void> saveAcademicState(AcademicState state) => _safeWrite(
    key: _Keys.academicState,
    value: jsonEncode({'semester': state.semester, 'year': state.year}),
  );

  Future<AcademicState?> getAcademicState() async {
    final raw = await _safeRead(key: _Keys.academicState);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return AcademicState(
        semester: decoded['semester'] as String,
        year: decoded['year'] as String,
      );
    } on Object {
      AppLogger.e('SecureStorage: Error decoding academic state');
      return null;
    }
  }

  // ─── Attestation Result ──────────────────────────────────────────────────

  Future<void> saveAttestationResult(String resultJson) =>
      _safeWrite(key: _Keys.attestationResult, value: resultJson);

  Future<String?> getAttestationResult() =>
      _safeRead(key: _Keys.attestationResult);

  Future<void> clearAttestationResult() =>
      _safeDelete(key: _Keys.attestationResult);

  // ─── Generic Read/Write (Safe access to _storage) ──────────────────────

  Future<void> writeSecure(String key, String value) =>
      _safeWrite(key: key, value: value);

  Future<String?> readSecure(String key) => _safeRead(key: key);

  Future<void> deleteSecure(String key) => _safeDelete(key: key);

  Future<void> deleteCachedData(String key) async {
    try {
      final file = await _getCacheFile(key);
      if (file.existsSync()) {
        await file.delete();
      }
    } on Object catch (_) {}
    await _safeDelete(key: 'cache_$key');
  }

  // ─── Full Clear ──────────────────────────────────────────────────────────

  /// Deletes every key managed by this service. Should be called on logout.
  Future<void> clearAll() async {
    try {
      final dir = await _getCacheDirectory();
      if (dir.existsSync()) {
        final entities = dir.listSync();
        for (final entity in entities) {
          if (entity is File && entity.path.endsWith('.bin')) {
            try {
              entity.deleteSync();
            } on Object catch (_) {}
          }
        }
      }
    } on Object catch (_) {}
    _cachedAesKey = null;
    _resolvedCacheDir = null;
    await _safeDeleteAll();
  }

  /// Deletes all cached keys starting with "cache_" from secure storage and encrypted file cache.
  Future<void> clearAllCachedData() async {
    try {
      final dir = await _getCacheDirectory();
      if (dir.existsSync()) {
        final entities = dir.listSync();
        for (final entity in entities) {
          if (entity is File && entity.path.endsWith('.bin')) {
            try {
              entity.deleteSync();
            } on Object catch (_) {}
          }
        }
      }
    } on Object catch (e) {
      AppLogger.e('SecureStorage: Error clearing cache files', e);
    }

    try {
      final all = await _storage.readAll();
      await Future.wait(
        all.keys
            .where((key) => key.startsWith('cache_'))
            .map((key) => _safeDelete(key: key)),
      );
    } on Object catch (e) {
      AppLogger.e('SecureStorage: Error clearing cached data', e);
    }
  }
}

final secureStorageProvider = Provider<SecureStorageService>(
  (ref) => SecureStorageService(),
);
