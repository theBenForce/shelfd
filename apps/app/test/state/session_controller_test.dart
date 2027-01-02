import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/state/session_controller.dart';

void main() {
  test('connectWithPassword persists user id and logout clears session', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

    var logoutCalled = false;
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/server/connect-info') {
        return http.Response(
          jsonEncode({'server_name': 'Study Shelf', 'version': '1.0.0'}),
          200,
        );
      }
      if (req.url.path == '/api/v1/auth/login') {
        return http.Response(
          jsonEncode({
            'token': 'tok-abc',
            'token_id': 'id-1',
            'user': {'id': 'u-42', 'username': 'reader', 'role': 'admin'},
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/auth/logout') {
        logoutCalled = true;
        return http.Response('{}', 200);
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: mock,
            onUnauthorized: onUnauthorized,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final ok = await container.read(authSessionProvider.notifier).connectWithPassword(
          rawServerUrl: 'https://books.example.com',
          username: 'reader',
          password: 'secret',
        );
    expect(ok, isTrue);
    final session = container.read(authSessionProvider);
    expect(session.isAuthenticated, isTrue);
    expect(session.user?.id, 'u-42');
    expect(storage.savedUserId, 'u-42');
    expect(storage.authToken, 'tok-abc');

    await container.read(authSessionProvider.notifier).logout();
    expect(logoutCalled, isTrue);
    expect(container.read(authSessionProvider).isAuthenticated, isFalse);
    expect(storage.authToken, isNull);
  });

  test('restoreSession preserves credentials on transient offline failure', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
      'shelfd_saved_user_id': 'u-99',
      'shelfd_saved_username': 'offline-user',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-offline');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

    final mock = MockClient((req) async {
      throw http.ClientException('network unreachable');
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: mock,
            onUnauthorized: onUnauthorized,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(authSessionProvider.notifier).restoreSession();
    final s = container.read(authSessionProvider);
    expect(s.offline, isTrue);
    expect(s.token, 'tok-offline');
    expect(s.user?.id, 'u-99');
    expect(storage.authToken, 'tok-offline');
  });

  test('restoreSession ignores late 401 response after ProviderContainer disposal', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-stale');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

    final meCompleter = Completer<http.Response>();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/auth/me') {
        return meCompleter.future;
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: mock,
            onUnauthorized: onUnauthorized,
          ),
        ),
      ],
    );

    container.read(activeScopeKeyProvider);
    await Future<void>.delayed(Duration.zero);
    container.dispose();

    meCompleter.complete(
      http.Response(jsonEncode({'error': 'unauthorized'}), 401),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(storage.authToken, 'tok-stale');
  });
}
