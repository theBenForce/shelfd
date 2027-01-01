import '../../domain/auth_session.dart';
import '../http/shelfd_http_client.dart';

class AuthApi {
  final ShelfdHttpClient _http;

  const AuthApi(this._http);

  Future<ServerConnectInfo> getConnectInfo() async {
    final res = await _http.get(
      '/api/v1/server/connect-info',
      includeAuth: false,
      timeout: const Duration(seconds: 8),
    );
    return ServerConnectInfo.fromJson(
      _http.decodeJsonMap(res, fallback: 'Unable to reach Shelfd server.'),
    );
  }

  Future<({String token, String? tokenId, User user})> login({
    required String username,
    required String password,
    String? deviceName,
  }) async {
    final res = await _http.postJson(
      '/api/v1/auth/login',
      body: {
        'username': username.trim(),
        'password': password,
        if (deviceName != null && deviceName.trim().isNotEmpty)
          'device_name': deviceName.trim(),
      },
      includeAuth: false,
      notifyUnauthorized: false,
      timeout: const Duration(seconds: 8),
    );
    final json = _http.decodeJsonMap(res, fallback: 'Invalid username or password.');
    final userJson = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : const <String, dynamic>{};
    final apiToken = (json['api_token'] as String?)?.trim() ?? '';
    final rawToken = apiToken.isNotEmpty
        ? apiToken
        : (json['token'] as String? ?? '');
    final rawTokenId =
        (json['api_token_id'] as String?) ?? (json['token_id'] as String?);
    return (
      token: rawToken,
      tokenId: rawTokenId,
      user: User.fromJson(userJson),
    );
  }

  Future<void> logout() async {
    final res = await _http.postJson(
      '/api/v1/auth/logout',
      notifyUnauthorized: false,
      timeout: const Duration(seconds: 8),
    );
    _http.throwIfError(res, fallback: 'Logout failed.');
  }

  Future<User> getMe() async {
    final res = await _http.get(
      '/api/v1/auth/me',
      timeout: const Duration(seconds: 8),
    );
    final json = _http.decodeJsonMap(res, fallback: 'Session expired.');
    final userJson = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : json;
    return User.fromJson(userJson);
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final res = await _http.postJson(
      '/api/v1/auth/change-password',
      body: {
        'current_password': currentPassword,
        'new_password': newPassword,
      },
      notifyUnauthorized: false,
    );
    _http.throwIfError(res, fallback: 'Could not update password.');
  }

  Future<PairBeginResult> beginPairing() async {
    final res = await _http.postJson('/api/v1/auth/pair/begin');
    return PairBeginResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to start pairing.'),
    );
  }

  Future<({String token, String? tokenId, User user})> exchangePairing({
    required String code,
    required String deviceName,
  }) async {
    final res = await _http.postJson(
      '/api/v1/auth/pair/exchange',
      body: {'code': code.trim(), 'device_name': deviceName.trim()},
      includeAuth: false,
      notifyUnauthorized: false,
      timeout: const Duration(seconds: 8),
    );
    final json = _http.decodeJsonMap(res, fallback: 'Pairing code expired.');
    final userJson = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : const <String, dynamic>{};
    return (
      token: json['token'] as String? ?? '',
      tokenId: (json['id'] as String?) ?? (json['token_id'] as String?),
      user: User.fromJson(userJson),
    );
  }

  Future<List<ApiToken>> listTokens() async {
    final res = await _http.get('/api/v1/auth/tokens');
    final items = _http.decodeJsonList(res, listKey: 'tokens');
    return items
        .whereType<Map>()
        .map((e) => ApiToken.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<CreatedApiToken> createToken({required String name}) async {
    final res = await _http.postJson(
      '/api/v1/auth/tokens',
      body: {'name': name.trim()},
    );
    return CreatedApiToken.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to create API token.'),
    );
  }

  Future<void> revokeToken(String tokenId) async {
    final encoded = _http.encodePathSegment(tokenId);
    final res = await _http.delete('/api/v1/auth/tokens/$encoded');
    _http.throwIfError(res, fallback: 'Failed to revoke API token.');
  }

  Future<MediaToken> mintBookMediaToken(
    String bookId, {
    int ttlSeconds = 3600,
  }) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$encoded/media-token',
      body: {'ttl_seconds': ttlSeconds},
    );
    return MediaToken.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to mint media token.'),
    );
  }
}
