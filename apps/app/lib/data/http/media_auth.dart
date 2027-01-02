import 'package:flutter/foundation.dart';
import '../../domain/auth_session.dart';
import '../../platform/network/url_normalizer.dart';

/// Builds origin-scoped Bearer headers on native platforms only.
Map<String, String> buildOriginScopedHeaders({
  required String serverBaseUrl,
  required String targetUrl,
  String? token,
  bool isWeb = kIsWeb,
}) {
  if (isWeb) return const {};
  final cleanToken = token?.trim();
  if (cleanToken == null || cleanToken.isEmpty) return const {};
  if (!UrlNormalizer.isSameOrigin(serverBaseUrl, targetUrl)) return const {};
  return <String, String>{'Authorization': 'Bearer $cleanToken'};
}

/// Caches short-lived per-book media tokens and refreshes 5 minutes before expiry.
class BookMediaTokenManager {
  final Future<MediaToken> Function(String bookId, {int ttlSeconds}) _mint;
  final Map<String, MediaToken> _cache = {};

  BookMediaTokenManager(this._mint);

  Future<MediaToken> getToken(
    String bookId, {
    int ttlSeconds = 3600,
    bool forceRefresh = false,
  }) async {
    final cached = _cache[bookId];
    if (!forceRefresh && cached != null && !cached.isExpiringSoon()) {
      return cached;
    }
    final fresh = await _mint(bookId, ttlSeconds: ttlSeconds);
    _cache[bookId] = fresh;
    return fresh;
  }

  bool hasFreshToken(String bookId) {
    final cached = _cache[bookId];
    return cached != null && !cached.isExpiringSoon();
  }

  void invalidate(String bookId) => _cache.remove(bookId);

  void clear() => _cache.clear();
}
