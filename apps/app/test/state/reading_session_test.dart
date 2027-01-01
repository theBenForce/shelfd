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

void main() {
  test('restores saved EPUB chapterIndex on reopen', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-1');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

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
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-1');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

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
}
