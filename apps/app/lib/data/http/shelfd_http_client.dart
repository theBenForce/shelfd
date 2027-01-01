import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../../domain/errors.dart';
import '../../platform/network/url_normalizer.dart';

typedef UnauthorizedCallback = void Function();

const int _maxRedirects = 5;
const Set<int> _redirectStatuses = {301, 302, 303, 307, 308};

/// Immutable HTTP transport for a single `(baseUrl, token)` session snapshot.
class ShelfdHttpClient {
  final String baseUrl;
  final String? token;
  final http.Client _client;
  final bool _ownsClient;
  final UnauthorizedCallback? onUnauthorized;
  final Duration defaultTimeout;

  ShelfdHttpClient({
    required String baseUrl,
    this.token,
    http.Client? client,
    this.onUnauthorized,
    this.defaultTimeout = const Duration(seconds: 15),
  })  : baseUrl = _trimTrailingSlash(baseUrl),
        _client = client ?? http.Client(),
        _ownsClient = client == null;

  static String _trimTrailingSlash(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  String encodePathSegment(String segment) => Uri.encodeComponent(segment);

  Uri buildUri(String path, [Map<String, String>? queryParameters]) {
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final raw = '$baseUrl$normalizedPath';
    final parsed = Uri.parse(raw);
    if (queryParameters == null || queryParameters.isEmpty) {
      return parsed;
    }
    return parsed.replace(
      queryParameters: {...parsed.queryParameters, ...queryParameters},
    );
  }

  Map<String, String> headersForUri(
    Uri uri, {
    bool json = false,
    bool includeAuth = true,
    Map<String, String>? extra,
  }) {
    final headers = <String, String>{
      if (json) 'Content-Type': 'application/json',
      ...?extra,
    };
    final tok = token?.trim();
    if (includeAuth &&
        tok != null &&
        tok.isNotEmpty &&
        UrlNormalizer.isSameOrigin(baseUrl, uri.toString())) {
      headers['Authorization'] = 'Bearer $tok';
    }
    return headers;
  }

  Future<http.Response> get(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
    bool includeAuth = true,
  }) {
    return send(
      method: 'GET',
      uri: buildUri(path, query),
      includeAuth: includeAuth,
      timeout: timeout,
    );
  }

  Future<http.Response> postJson(
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
    bool includeAuth = true,
    bool notifyUnauthorized = true,
  }) {
    return send(
      method: 'POST',
      uri: buildUri(path, query),
      body: body != null ? jsonEncode(body) : null,
      json: body != null,
      includeAuth: includeAuth,
      notifyUnauthorized: notifyUnauthorized,
      timeout: timeout,
    );
  }

  Future<http.Response> putJson(
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
  }) {
    return send(
      method: 'PUT',
      uri: buildUri(path, query),
      body: body != null ? jsonEncode(body) : null,
      json: body != null,
      timeout: timeout,
    );
  }

  Future<http.Response> delete(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) {
    return send(
      method: 'DELETE',
      uri: buildUri(path, query),
      timeout: timeout,
    );
  }

  Future<http.Response> postMultipartBytes(
    String path, {
    required String fieldName,
    required List<int> bytes,
    required String filename,
    Map<String, String>? fields,
    Duration? timeout,
  }) async {
    final uri = buildUri(path);
    final request = http.MultipartRequest('POST', uri)
      ..followRedirects = false
      ..headers.addAll(headersForUri(uri))
      ..files.add(
        http.MultipartFile.fromBytes(fieldName, bytes, filename: filename),
      );
    if (fields != null) request.fields.addAll(fields);
    final streamed =
        await _client.send(request).timeout(timeout ?? const Duration(seconds: 60));
    final response = await http.Response.fromStream(streamed);
    _checkUnauthorized(response, includeAuth: true, notifyUnauthorized: true);
    return response;
  }

  Future<http.StreamedResponse> sendStream(
    http.BaseRequest request, {
    Duration? timeout,
  }) async {
    request.followRedirects = false;
    final headers = headersForUri(request.url);
    request.headers.addAll(headers);
    final future = _client.send(request);
    return timeout != null ? future.timeout(timeout) : future;
  }

  Future<http.Response> send({
    required String method,
    required Uri uri,
    String? body,
    bool json = false,
    bool includeAuth = true,
    bool notifyUnauthorized = true,
    Duration? timeout,
    Map<String, String>? extraHeaders,
  }) async {
    var currentMethod = method;
    var currentUri = uri;
    var currentBody = body;
    var currentJson = json;
    var currentAuth = includeAuth;

    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final request = http.Request(currentMethod, currentUri)
        ..followRedirects = false;
      request.headers.addAll(
        headersForUri(
          currentUri,
          json: currentJson,
          includeAuth: currentAuth,
          extra: extraHeaders,
        ),
      );
      if (currentBody != null) {
        request.body = currentBody;
      }
      final streamed =
          await _client.send(request).timeout(timeout ?? defaultTimeout);
      final response = await http.Response.fromStream(streamed);

      if (_redirectStatuses.contains(response.statusCode)) {
        final loc = response.headers['location'];
        if (loc != null && loc.isNotEmpty && hop < _maxRedirects) {
          final nextUri = currentUri.resolve(loc);
          if (!UrlNormalizer.isSameOrigin(baseUrl, nextUri.toString())) {
            currentAuth = false;
          }
          if (response.statusCode == 303 &&
              currentMethod != 'GET' &&
              currentMethod != 'HEAD') {
            currentMethod = 'GET';
            currentBody = null;
            currentJson = false;
          }
          currentUri = nextUri;
          continue;
        }
      }

      _checkUnauthorized(
        response,
        includeAuth: includeAuth,
        notifyUnauthorized: notifyUnauthorized,
      );
      return response;
    }

    throw const ApiException(502, 'Too many redirects.');
  }

  void _checkUnauthorized(
    http.Response response, {
    required bool includeAuth,
    required bool notifyUnauthorized,
  }) {
    if (response.statusCode == 401 && includeAuth && notifyUnauthorized) {
      onUnauthorized?.call();
    }
  }

  void throwIfError(http.Response response, {String? fallback}) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    throw apiExceptionFromResponse(response, fallback: fallback);
  }

  ApiException apiExceptionFromResponse(
    http.Response response, {
    String? fallback,
  }) {
    var message = fallback ?? 'Request failed (HTTP ${response.statusCode}).';
    final body = response.body.trim();
    if (body.isNotEmpty) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final err = (decoded['error'] ?? decoded['message'])?.toString().trim();
          if (err != null && err.isNotEmpty) message = err;
        }
      } catch (_) {
        if (!body.startsWith('<')) message = body;
      }
    }
    return ApiException(response.statusCode, message);
  }

  Map<String, dynamic> decodeJsonMap(http.Response response, {String? fallback}) {
    throwIfError(response, fallback: fallback);
    final decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw ApiException(response.statusCode, 'Expected JSON object response.');
  }

  List<dynamic> decodeJsonList(
    http.Response response, {
    String? listKey,
    String? fallback,
  }) {
    throwIfError(response, fallback: fallback);
    final decoded = jsonDecode(response.body);
    if (decoded is List) return decoded;
    if (decoded is Map && listKey != null && decoded[listKey] is List) {
      return decoded[listKey] as List<dynamic>;
    }
    return const [];
  }

  Uint8List decodeBytes(http.Response response, {String? fallback}) {
    throwIfError(response, fallback: fallback);
    return response.bodyBytes;
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}
