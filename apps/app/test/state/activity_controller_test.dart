import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/state/activity_controller.dart';
import 'package:shelf/state/session_controller.dart';

class _FakeSseHttpClient extends http.BaseClient {
  int eventConnections = 0;
  final List<StreamController<List<int>>> streams = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/api/v1/queue/events') {
      eventConnections++;
      final ctrl = StreamController<List<int>>();
      streams.add(ctrl);
      return http.StreamedResponse(
        ctrl.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    if (request.url.path == '/api/v1/auth/me') {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({'id': 'u-1', 'username': 'a', 'role': 'user'}))),
        200,
      );
    }
    if (request.url.path == '/api/v1/jobs') {
      return http.StreamedResponse(Stream.value(utf8.encode('{"jobs":[]}')), 200);
    }
    return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
  }

  void pushEvent(int index, String eventName, Map<String, dynamic> data) {
    streams[index].add(utf8.encode('event: $eventName\ndata: ${jsonEncode(data)}\n\n'));
  }

  @override
  void close() {
    for (final s in streams) {
      if (!s.isClosed) s.close();
    }
  }
}

void main() {
  test('ref.invalidate restarts SSE cleanly with a fresh cancellation token', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
      'shelfd_saved_user_id': 'u-1',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-1');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

    final fakeClient = _FakeSseHttpClient();
    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        enableLiveSseProvider.overrideWithValue(true),
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: fakeClient,
            onUnauthorized: onUnauthorized,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(authSessionProvider.notifier).restoreSession();
    final sub = container.listen(activityControllerProvider, (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(fakeClient.eventConnections, 1);
    fakeClient.pushEvent(0, 'scan_status', {'status': 'started'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(container.read(activityControllerProvider).isScanning, isTrue);

    container.invalidate(activityControllerProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fakeClient.eventConnections, 2);

    fakeClient.pushEvent(1, 'upload_job', {'job_id': 'j-1', 'status': 'staged'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(container.read(activityControllerProvider).uploadRevision, 1);
  });
}
