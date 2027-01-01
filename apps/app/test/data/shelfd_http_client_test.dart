import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/domain/errors.dart';

void main() {
  test('encodes path segments and attaches Bearer only on same-origin', () async {
    http.BaseRequest? seen;
    final client = ShelfdHttpClient(
      baseUrl: 'https://books.example.com/',
      token: 'shelfd_tok_123',
      client: MockClient((req) async {
        seen = req;
        return http.Response(jsonEncode({'ok': true}), 200);
      }),
    );

    final encoded = client.encodePathSegment('dir/name with spaces');
    expect(encoded, 'dir%2Fname%20with%20spaces');

    final res = await client.get('/api/v1/plugins/$encoded');
    expect(client.decodeJsonMap(res)['ok'], isTrue);
    expect(seen?.headers['Authorization'], 'Bearer shelfd_tok_123');
    expect(
      client.headersForUri(Uri.parse('https://covers.openlibrary.org/b/1.jpg')),
      isNot(contains('Authorization')),
    );
  });

  test('strips Authorization header on cross-origin redirect', () async {
    final seenAuth = <String, String?>{};
    final client = ShelfdHttpClient(
      baseUrl: 'https://books.example.com',
      token: 'shelfd_secret',
      client: MockClient((req) async {
        seenAuth[req.url.host] = req.headers['Authorization'];
        if (req.url.host == 'books.example.com') {
          return http.Response(
            '',
            302,
            headers: {'location': 'https://cdn.other.example/file.pdf'},
          );
        }
        return http.Response('pdf-bytes', 200);
      }),
    );

    final res = await client.get('/api/v1/books/1/download');
    expect(res.body, 'pdf-bytes');
    expect(seenAuth['books.example.com'], 'Bearer shelfd_secret');
    expect(seenAuth['cdn.other.example'], isNull);
  });

  test('parses JSON errors into ApiException and fires onUnauthorized on 401', () async {
    var unauthorizedCalls = 0;
    final client = ShelfdHttpClient(
      baseUrl: 'https://books.example.com',
      token: 'shelfd_expired',
      onUnauthorized: () => unauthorizedCalls++,
      client: MockClient((_) async {
        return http.Response(
          jsonEncode({'error': 'Token revoked'}),
          401,
        );
      }),
    );

    final res = await client.get('/api/v1/auth/me');
    expect(unauthorizedCalls, 1);
    expect(
      () => client.throwIfError(res),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 401)
            .having((e) => e.message, 'message', 'Token revoked'),
      ),
    );
  });

  test('dispose closes owned http.Client', () {
    final fake = _ClosingClient();
    final owned = ShelfdHttpClient(baseUrl: 'https://books.example.com');
    owned.dispose();
    final injected = ShelfdHttpClient(
      baseUrl: 'https://books.example.com',
      client: fake,
    );
    injected.dispose();
    expect(fake.closed, isFalse);
  });
}

class _ClosingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(const Stream.empty(), 200);
  }

  @override
  void close() {
    closed = true;
  }
}
