import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../platform/html_frame/html_frame.dart';
import '../../platform/network/sha256.dart';
import '../../platform/pdf/pdf_cache.dart';

abstract class SecureTokenVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

class FlutterSecureTokenVault implements SecureTokenVault {
  final FlutterSecureStorage _storage;

  const FlutterSecureTokenVault([
    this._storage = const FlutterSecureStorage(),
  ]);

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

class InMemorySecureTokenVault implements SecureTokenVault {
  final Map<String, String> _entries = {};
  bool throwPlatformExceptionOnRead = false;

  Map<String, String> get entries => Map<String, String>.unmodifiable(_entries);

  @override
  Future<String?> read(String key) async {
    if (throwPlatformExceptionOnRead) {
      throw PlatformException(
        code: 'KEYSTORE_FAILURE',
        message: 'Simulated Keystore decryption error',
      );
    }
    return _entries[key];
  }

  @override
  Future<void> write(String key, String value) async => _entries[key] = value;

  @override
  Future<void> delete(String key) async => _entries.remove(key);

  @override
  Future<void> deleteAll() async => _entries.clear();
}

/// Manages session credentials, reader preferences, and scope-isolated bounded LRU caches.
class AppStorage {
  final SharedPreferences _prefs;
  final SecureTokenVault _vault;
  bool _hydrated = false;
  String? _cachedToken;
  String? _cachedTokenId;

  AppStorage(this._prefs, {SecureTokenVault? vault})
      : _vault = vault ?? const FlutterSecureTokenVault();

  static const int maxCachedChapters = 24;
  static const int maxCachedBookEntries = 32;

  static const _keyServerUrl = 'shelfd_server_url';
  static const _keyAuthToken = 'shelfd_auth_token';
  static const _keyAuthTokenId = 'shelfd_auth_token_id';
  static const _keySavedUsername = 'shelfd_saved_username';
  static const _keySavedUserId = 'shelfd_saved_user_id';
  static const _keyThemeMode = 'shelfd_theme_mode';
  static const _keyPdfColorMode = 'shelfd_pdf_color_mode';
  static const _keyFontSize = 'shelfd_font_size';
  static const _keyLineHeight = 'shelfd_line_height';
  static const _keyFontFamily = 'shelfd_font_family';
  static const _keyAutoCommitUploads = 'shelfd_auto_commit_uploads';
  static const _keyChapterLru = 'shelfd_lru_chapters';
  static const _keyBookEntryLru = 'shelfd_lru_book_entries';

  static const _scopedPrefixes = [
    'shelfd_ch_',
    'shelfd_hl_',
    'shelfd_prog_',
    'shelfd_aprog_',
    'shelfd_aspd_',
  ];
  static const _legacyPrefixes = [
    'shelfd_progress_',
    'shelfd_audio_progress_',
    'shelfd_audio_speed_',
    'shelfd_chapter_',
    'shelfd_highlights_',
    'plugin_pkce_',
  ];

  static String computeScopeKey(String serverUrl, String? userId) {
    final normalized = serverUrl.trim().toLowerCase();
    final trimmedUid = userId?.trim() ?? '';
    final uid = trimmedUid.isEmpty ? 'anon' : trimmedUid;
    if (normalized.isEmpty) return 'anon';
    return sha256Hex('$normalized|$uid').substring(0, 16);
  }

  String get serverUrl => _prefs.getString(_keyServerUrl) ?? '';
  Future<void> setServerUrl(String url) => _prefs.setString(_keyServerUrl, url);

  String? get savedUsername => _prefs.getString(_keySavedUsername);
  Future<void> setSavedUsername(String? username) => username == null
      ? _prefs.remove(_keySavedUsername)
      : _prefs.setString(_keySavedUsername, username);

  String? get savedUserId => _prefs.getString(_keySavedUserId);
  Future<void> setSavedUserId(String? userId) => userId == null
      ? _prefs.remove(_keySavedUserId)
      : _prefs.setString(_keySavedUserId, userId);

  Future<void> hydrateSecrets() async {
    if (_hydrated) return;
    _hydrated = true;
    try {
      _cachedToken = await _vault.read(_keyAuthToken);
      _cachedTokenId = await _vault.read(_keyAuthTokenId);
    } on PlatformException {
      _cachedToken = null;
      _cachedTokenId = null;
      try {
        await _vault.deleteAll();
      } catch (_) {}
    } catch (_) {
      _cachedToken = null;
      _cachedTokenId = null;
    }

    // Migrate legacy plaintext token out of SharedPreferences if present.
    final legacyToken = _prefs.getString(_keyAuthToken);
    if (legacyToken != null && legacyToken.isNotEmpty) {
      if (_cachedToken == null || _cachedToken!.isEmpty) {
        _cachedToken = legacyToken;
        try {
          await _vault.write(_keyAuthToken, legacyToken);
        } catch (_) {}
      }
      await _prefs.remove(_keyAuthToken);
    }
    final legacyTokenId = _prefs.getString(_keyAuthTokenId);
    if (legacyTokenId != null && legacyTokenId.isNotEmpty) {
      if (_cachedTokenId == null || _cachedTokenId!.isEmpty) {
        _cachedTokenId = legacyTokenId;
        try {
          await _vault.write(_keyAuthTokenId, legacyTokenId);
        } catch (_) {}
      }
      await _prefs.remove(_keyAuthTokenId);
    }
  }

  String? get authToken => _cachedToken;
  String? get authTokenId => _cachedTokenId;

  Future<void> setAuthCredentials({
    required String? token,
    String? tokenId,
  }) async {
    _hydrated = true;
    _cachedToken = token;
    _cachedTokenId = tokenId;
    try {
      if (token == null || token.isEmpty) {
        await _vault.delete(_keyAuthToken);
      } else {
        await _vault.write(_keyAuthToken, token);
      }
      if (tokenId == null || tokenId.isEmpty) {
        await _vault.delete(_keyAuthTokenId);
      } else {
        await _vault.write(_keyAuthTokenId, tokenId);
      }
    } catch (_) {}
    await _prefs.remove(_keyAuthToken);
    await _prefs.remove(_keyAuthTokenId);
  }

  // Reader preferences (preserved across logout).
  String get themeMode => _prefs.getString(_keyThemeMode) ?? 'bone';
  Future<void> setThemeMode(String mode) =>
      _prefs.setString(_keyThemeMode, mode);

  String get pdfColorMode => _prefs.getString(_keyPdfColorMode) ?? 'original';
  Future<void> setPdfColorMode(String mode) =>
      _prefs.setString(_keyPdfColorMode, mode);

  double get fontSize => _prefs.getDouble(_keyFontSize) ?? 18.0;
  Future<void> setFontSize(double size) => _prefs.setDouble(_keyFontSize, size);

  double get lineHeight => _prefs.getDouble(_keyLineHeight) ?? 1.65;
  Future<void> setLineHeight(double height) =>
      _prefs.setDouble(_keyLineHeight, height);

  String get fontFamily => _prefs.getString(_keyFontFamily) ?? 'serif';
  Future<void> setFontFamily(String family) =>
      _prefs.setString(_keyFontFamily, family);

  bool get autoCommitUploads => _prefs.getBool(_keyAutoCommitUploads) ?? false;
  Future<void> setAutoCommitUploads(bool value) =>
      _prefs.setBool(_keyAutoCommitUploads, value);

  // PKCE verifiers (wiped on logout).
  Future<void> savePkceVerifier(String state, String verifier) =>
      _prefs.setString('plugin_pkce_$state', verifier);

  String? consumePkceVerifier(String state) {
    final key = 'plugin_pkce_$state';
    final value = _prefs.getString(key);
    if (value != null) _prefs.remove(key);
    return value;
  }

  // Bounded LRU scoped caches.
  Future<void> _touchLru(String lruKey, String entryKey, int maxEntries) async {
    final list = List<String>.of(_prefs.getStringList(lruKey) ?? const [])
      ..remove(entryKey)
      ..add(entryKey);
    while (list.length > maxEntries) {
      final evicted = list.removeAt(0);
      await _prefs.remove(evicted);
    }
    await _prefs.setStringList(lruKey, list);
  }

  Future<void> saveCachedChapter({
    required String scopeKey,
    required String bookId,
    required int chapterIndex,
    required Map<String, dynamic> json,
  }) async {
    final key = 'shelfd_ch_${scopeKey}_${bookId}_$chapterIndex';
    await _prefs.setString(key, jsonEncode(json));
    await _touchLru(_keyChapterLru, key, maxCachedChapters);
  }

  Map<String, dynamic>? getCachedChapter({
    required String scopeKey,
    required String bookId,
    required int chapterIndex,
  }) {
    final raw = _prefs.getString('shelfd_ch_${scopeKey}_${bookId}_$chapterIndex');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveReadingProgress({
    required String scopeKey,
    required String bookId,
    required String format,
    required double progress,
    int? chapterIndex,
    int? pageNumber,
  }) async {
    final key = 'shelfd_prog_${scopeKey}_${bookId}_$format';
    await _prefs.setString(
      key,
      jsonEncode({
        'progress': progress,
        'chapter_index': ?chapterIndex,
        'page_number': ?pageNumber,
      }),
    );
    await _touchLru(_keyBookEntryLru, key, maxCachedBookEntries);
  }

  ({double progress, int? chapterIndex, int? pageNumber})? getReadingProgress({
    required String scopeKey,
    required String bookId,
    required String format,
  }) {
    final raw = _prefs.getString('shelfd_prog_${scopeKey}_${bookId}_$format');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return (
        progress: (decoded['progress'] as num?)?.toDouble() ?? 0.0,
        chapterIndex: (decoded['chapter_index'] as num?)?.toInt(),
        pageNumber: (decoded['page_number'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> saveCachedHighlights({
    required String scopeKey,
    required String bookId,
    required List<Map<String, dynamic>> highlights,
  }) async {
    final key = 'shelfd_hl_${scopeKey}_$bookId';
    await _prefs.setString(key, jsonEncode(highlights));
    await _touchLru(_keyBookEntryLru, key, maxCachedBookEntries);
  }

  List<Map<String, dynamic>>? getCachedHighlights({
    required String scopeKey,
    required String bookId,
  }) {
    final raw = _prefs.getString('shelfd_hl_${scopeKey}_$bookId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> saveAudioProgress({
    required String scopeKey,
    required String bookId,
    required double positionSeconds,
    double? speed,
  }) async {
    final key = 'shelfd_aprog_${scopeKey}_$bookId';
    await _prefs.setDouble(key, positionSeconds);
    if (speed != null) {
      await _prefs.setDouble('shelfd_aspd_${scopeKey}_$bookId', speed);
    }
    await _touchLru(_keyBookEntryLru, key, maxCachedBookEntries);
  }

  double? getAudioProgress({
    required String scopeKey,
    required String bookId,
  }) =>
      _prefs.getDouble('shelfd_aprog_${scopeKey}_$bookId');

  double? getAudioSpeed({
    required String scopeKey,
    required String bookId,
  }) =>
      _prefs.getDouble('shelfd_aspd_${scopeKey}_$bookId');

  /// Clears credentials and ALL cached user/session data across logout or 401.
  Future<void> clearAuthSession() async {
    await setAuthCredentials(token: null, tokenId: null);
    await _prefs.remove(_keySavedUserId);
    await _prefs.remove(_keyChapterLru);
    await _prefs.remove(_keyBookEntryLru);

    final keysToRemove = _prefs.getKeys().where((key) {
      return _scopedPrefixes.any(key.startsWith) ||
          _legacyPrefixes.any(key.startsWith);
    }).toList(growable: false);
    for (final key in keysToRemove) {
      await _prefs.remove(key);
    }

    await clearHtmlAuthCookies();
    await purgePdfDiskCache();
  }
}
