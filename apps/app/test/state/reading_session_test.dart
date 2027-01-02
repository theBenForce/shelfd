import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/domain/reader.dart';
import 'package:shelf/state/reading_session.dart';
import 'package:shelf/state/session_controller.dart';

Future<AppStorage> _makeTestStorage() async {
  SharedPreferences.setMockInitialValues({
    'shelfd_server_url': 'https://books.example.com',
  });
  final prefs = await SharedPreferences.getInstance();
  final vault = InMemorySecureTokenVault();
  await vault.write('shelfd_auth_token', 'tok-1');
  final storage = AppStorage(prefs, vault: vault);
  await storage.hydrateSecrets();
  return storage;
}

void main() {
  test('restores saved EPUB chapterIndex on reopen', () async {
    final storage = await _makeTestStorage();

    final requestedPaths = <String>[];
    final mock = MockClient((req) async {
      requestedPaths.add(req.url.path);
      if (req.url.path == '/api/v1/books/b-epub') {
        return http.Response(
          jsonEncode({
            'id': 'b-epub',
            'title': 'Dune',
            'layout': 'reflowable',
            'spine': [
              {'id': 'c1', 'book_id': 'b-epub', 'chapter_index': 1, 'title': 'Ch 1'},
              {'id': 'c2', 'book_id': 'b-epub', 'chapter_index': 2, 'title': 'Ch 2'},
              {'id': 'c3', 'book_id': 'b-epub', 'chapter_index': 3, 'title': 'Ch 3'},
            ],
            'reading_progress_by_format': {
              'epub': {'format': 'epub', 'chapter_index': 3, 'progress': 0.75},
            },
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-epub/chapters/3') {
        return http.Response(
          jsonEncode({
            'id': 'c3',
            'book_id': 'b-epub',
            'chapter_index': 3,
            'title': 'Chapter 3',
            'content': 'Resumed content.',
          }),
          200,
        );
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

    const args = (bookId: 'b-epub', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final state = container.read(readingSessionProvider(args));
    expect(state.mode, ReaderMode.reflowableEpub);
    expect(state.activeChapterIndex, 3);
    expect(state.activeChapter?.title, 'Chapter 3');
    expect(requestedPaths, contains('/api/v1/books/b-epub/chapters/3'));
    expect(requestedPaths, isNot(contains('/api/v1/books/b-epub/chapters/1')));
  });

  test('skips /chapters/1 for standalone PDF and restores saved page', () async {
    final storage = await _makeTestStorage();

    final requestedPaths = <String>[];
    final mock = MockClient((req) async {
      requestedPaths.add(req.url.path);
      if (req.url.path == '/api/v1/books/b-pdf') {
        return http.Response(
          jsonEncode({
            'id': 'b-pdf',
            'title': 'Manual',
            'layout': 'pdf',
            'files': [
              {'id': 'f-pdf', 'book_id': 'b-pdf', 'file_type': 'pdf', 'file_path': 'manual.pdf', 'page_count': 42},
            ],
            'reading_progress_by_format': {
              'pdf': {'format': 'pdf', 'page_number': 17, 'total_pages': 42, 'progress': 0.4},
            },
          }),
          200,
        );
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

    const args = (bookId: 'b-pdf', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final state = container.read(readingSessionProvider(args));
    expect(state.mode, ReaderMode.pdf);
    expect(state.activePageNumber, 17);
    expect(state.totalPages, 42);
    expect(state.pdfFileId, 'f-pdf');
    expect(requestedPaths.any((p) => p.contains('/chapters/')), isFalse);
  });

  test('fixed-layout EPUB waits for media cookie seed before clearing isLoading', () async {
    final storage = await _makeTestStorage();
    final seedCompleter = Completer<void>();
    final seededTokens = <String>[];

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-fxl') {
        return http.Response(
          jsonEncode({
            'id': 'b-fxl',
            'title': 'Picture Book',
            'layout': 'pre-paginated',
            'spine': [
              {'id': 'p1', 'book_id': 'b-fxl', 'chapter_index': 1, 'title': 'Page 1'},
              {'id': 'p2', 'book_id': 'b-fxl', 'chapter_index': 2, 'title': 'Page 2'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-fxl/media-token') {
        return http.Response(
          jsonEncode({
            'token': 'jwt-1',
            'expires_at': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        requiresNativeMediaCookieProvider.overrideWithValue(true),
        seedHtmlAuthCookieProvider.overrideWithValue(({
          required serverBaseUrl,
          required mediaJwt,
        }) async {
          seededTokens.add(mediaJwt);
          await seedCompleter.future;
        }),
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

    const args = (bookId: 'b-fxl', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final pending = container.read(readingSessionProvider(args));
    expect(pending.isLoading, isTrue);
    expect(pending.isMediaCookieReady, isFalse);

    seedCompleter.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final ready = container.read(readingSessionProvider(args));
    expect(ready.isLoading, isFalse);
    expect(ready.isMediaCookieReady, isTrue);
    expect(ready.mediaCookieError, isNull);
    expect(ready.mediaCookieEpoch, 1);
    expect(seededTokens, ['jwt-1']);
  });

  test('cookie seed failure surfaces error and retryMediaCookie recovers', () async {
    final storage = await _makeTestStorage();
    var mintCount = 0;
    var failSeed = true;

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-fxl-fail') {
        return http.Response(
          jsonEncode({
            'id': 'b-fxl-fail',
            'title': 'Comic',
            'layout': 'pre-paginated',
            'spine': [
              {'id': 'p1', 'book_id': 'b-fxl-fail', 'chapter_index': 1, 'title': 'Page 1'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-fxl-fail/media-token') {
        mintCount++;
        return http.Response(
          jsonEncode({
            'token': 'jwt-$mintCount',
            'expires_at': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        requiresNativeMediaCookieProvider.overrideWithValue(true),
        seedHtmlAuthCookieProvider.overrideWithValue(({
          required serverBaseUrl,
          required mediaJwt,
        }) async {
          if (failSeed) throw StateError('cookie write failed');
        }),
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

    const args = (bookId: 'b-fxl-fail', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final failed = container.read(readingSessionProvider(args));
    expect(failed.isLoading, isFalse);
    expect(failed.isMediaCookieReady, isFalse);
    expect(failed.mediaCookieError, isNotNull);
    expect(mintCount, 1);

    failSeed = false;
    await container.read(readingSessionProvider(args).notifier).retryMediaCookie();

    final recovered = container.read(readingSessionProvider(args));
    expect(recovered.isMediaCookieReady, isTrue);
    expect(recovered.mediaCookieError, isNull);
    expect(recovered.mediaCookieEpoch, 1);
    expect(mintCount, 2);
  });

  test('handleFrameAuthError refreshes once per chapter then surfaces error on repeat', () async {
    final storage = await _makeTestStorage();
    var mintCount = 0;

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-fxl-401') {
        return http.Response(
          jsonEncode({
            'id': 'b-fxl-401',
            'title': 'Atlas',
            'layout': 'pre-paginated',
            'spine': [
              {'id': 'p1', 'book_id': 'b-fxl-401', 'chapter_index': 1, 'title': 'Page 1'},
              {'id': 'p2', 'book_id': 'b-fxl-401', 'chapter_index': 2, 'title': 'Page 2'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-fxl-401/media-token') {
        mintCount++;
        return http.Response(
          jsonEncode({
            'token': 'jwt-$mintCount',
            'expires_at': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        requiresNativeMediaCookieProvider.overrideWithValue(true),
        seedHtmlAuthCookieProvider.overrideWithValue(({
          required serverBaseUrl,
          required mediaJwt,
        }) async {}),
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

    const args = (bookId: 'b-fxl-401', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final notifier = container.read(readingSessionProvider(args).notifier);
    expect(container.read(readingSessionProvider(args)).mediaCookieEpoch, 1);
    expect(mintCount, 1);

    await notifier.handleFrameAuthError(401);
    final afterFirst = container.read(readingSessionProvider(args));
    expect(afterFirst.isMediaCookieReady, isTrue);
    expect(afterFirst.mediaCookieEpoch, 2);
    expect(mintCount, 2);

    await notifier.handleFrameAuthError(401);
    final afterRepeat = container.read(readingSessionProvider(args));
    expect(afterRepeat.isMediaCookieReady, isFalse);
    expect(afterRepeat.mediaCookieError, isNotNull);
    expect(mintCount, 2);

    await notifier.goToChapter(2);
    await notifier.handleFrameAuthError(401);
    final afterNextChapter = container.read(readingSessionProvider(args));
    expect(afterNextChapter.isMediaCookieReady, isTrue);
    expect(afterNextChapter.mediaCookieEpoch, 3);
    expect(mintCount, 3);
  });

  test('supports 0-indexed fixed-layout spine navigation', () async {
    final storage = await _makeTestStorage();

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-zero') {
        return http.Response(
          jsonEncode({
            'id': 'b-zero',
            'title': 'Zero Indexed',
            'layout': 'pre-paginated',
            'spine': [
              {'id': 'p0', 'book_id': 'b-zero', 'chapter_index': 0, 'title': 'Cover'},
              {'id': 'p1', 'book_id': 'b-zero', 'chapter_index': 1, 'title': 'Page 1'},
            ],
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        requiresNativeMediaCookieProvider.overrideWithValue(false),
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

    const args = (bookId: 'b-zero', formatParam: null, initialChapter: null, initialPage: null);
    final sub = container.listen(readingSessionProvider(args), (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final notifier = container.read(readingSessionProvider(args).notifier);
    expect(container.read(readingSessionProvider(args)).activeChapterIndex, 0);

    await notifier.goToChapter(1);
    expect(container.read(readingSessionProvider(args)).activeChapterIndex, 1);

    await notifier.goToChapter(0);
    expect(container.read(readingSessionProvider(args)).activeChapterIndex, 0);
  });
}
