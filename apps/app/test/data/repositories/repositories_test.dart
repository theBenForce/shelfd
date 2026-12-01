import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/repositories/auth_repository.dart';
import 'package:shelf/data/repositories/book_repository.dart';
import 'package:shelf/data/models/upload_job.dart';
import 'package:shelf/data/repositories/reader_repository.dart';
import 'package:shelf/data/services/api_service.dart';
import 'package:shelf/data/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storageService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    storageService = StorageService(prefs);
  });

  group('Repositories Tests', () {
    test('AuthRepository login and session persistence', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/server/connect-info') {
          return http.Response(
            jsonEncode({'server_name': 'Shelfd', 'version': '1.0.0'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/api/v1/auth/login') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['device_name'] == 'Shelfd Android (Pixel 9)') {
            return http.Response(
              jsonEncode({
                'token': 'jwt-short',
                'api_token': 'shelfd_device_123',
                'api_token_id': 'tok-id-1',
                'user': {'id': 'u1', 'username': 'admin', 'role': 'admin'},
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(jsonEncode({'token': 'token-abc'}), 200,
              headers: {'content-type': 'application/json'});
        } else if (request.url.path == '/api/v1/auth/me') {
          return http.Response(
              jsonEncode({'user': {'id': 'u1', 'username': 'admin', 'role': 'admin'}}), 200,
              headers: {'content-type': 'application/json'});
        } else if (request.method == 'DELETE' && request.url.path == '/api/v1/auth/tokens/tok-id-1') {
          return http.Response('', 204);
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final authRepo = AuthRepository(apiService: apiService, storageService: storageService);

      expect(await authRepo.checkInitialAuth(), isFalse);

      final user = await authRepo.login(
        'http://localhost:8080',
        'admin',
        'pass',
        deviceName: 'Shelfd Android (Pixel 9)',
      );
      expect(user.username, 'admin');
      expect(storageService.getAuthToken(), 'shelfd_device_123');
      expect(storageService.getAuthTokenId(), 'tok-id-1');
      expect(storageService.getServerUrl(), 'http://localhost:8080');
      expect(storageService.getSavedUsername(), 'admin');

      expect(await authRepo.checkInitialAuth(), isTrue);

      await authRepo.logout();
      expect(await authRepo.checkInitialAuth(), isFalse);
      expect(storageService.getServerUrl(), 'http://localhost:8080');

      await authRepo.logout(clearServerUrl: true);
      expect(storageService.getServerUrl(), isNull);
    });

    test('AuthRepository changePassword delegates to ApiService', () async {
      bool called = false;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/auth/change-password') {
          called = true;
          return http.Response(jsonEncode({'message': 'ok'}), 200);
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final authRepo = AuthRepository(apiService: apiService, storageService: storageService);
      await authRepo.changePassword('old-p', 'new-p');
      expect(called, isTrue);
    });

    test('BookRepository getBooks hydrates reading progress', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'data': [
              {
                'id': 'book-1',
                'title': 'Dune',
                'authors': [{'id': 'a1', 'name': 'Frank Herbert'}]
              }
            ],
            'total': 1,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      await storageService.saveReadingProgress('book-1', 0.62);

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

      final books = await bookRepo.getBooks();
      expect(books.length, 1);
      expect(books.first.readingProgress, 0.62);
    });

    test('BookRepository getBooksPage returns PaginatedBooks with hydrated progress', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'books': [
              {
                'id': 'book-1',
                'title': 'Dune',
                'authors': [{'id': 'a1', 'name': 'Frank Herbert'}],
              }
            ],
            'total': 42,
            'limit': 24,
            'offset': 0,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      await storageService.saveReadingProgress('book-1', 0.85);

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

      final pageData = await bookRepo.getBooksPage(page: 1, perPage: 24);
      expect(pageData.books.length, 1);
      expect(pageData.books.first.readingProgress, 0.85);
      expect(pageData.total, 42);
      expect(pageData.hasMore, true);
    });

    test('ReaderRepository caches chapter content and recovers offline', () async {
      int fetchCount = 0;
      final mockClient = MockClient((request) async {
        fetchCount++;
        return http.Response(
          jsonEncode({
            'id': 'c-1',
            'book_id': 'b-1',
            'chapter_index': 1,
            'title': 'Chapter 1',
            'summary': 'Summary',
            'content': 'Online fetched chapter content.',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final readerRepo = ReaderRepository(apiService: apiService, storageService: storageService);

      final ch1 = await readerRepo.loadChapter('b-1', 1);
      expect(ch1.content, 'Online fetched chapter content.');
      expect(fetchCount, 1);

      // Second load should use cache, not hit the network client
      final ch2 = await readerRepo.loadChapter('b-1', 1);
      expect(ch2.content, 'Online fetched chapter content.');
      expect(ch2.title, 'Chapter 1');
      expect(ch2.chapterIndex, 1);
      expect(fetchCount, 1);
    });

    test('ReaderRepository preserves real title and index when loaded with ULID identifier', () async {
      int fetchCount = 0;
      final mockClient = MockClient((request) async {
        fetchCount++;
        return http.Response(
          jsonEncode({
            'id': '01M22YCE6D6GZJAXZC8A39AVKE',
            'book_id': 'b-1',
            'chapter_index': 5,
            'title': 'Chapter 5: Demographic Threat',
            'summary': 'Summary',
            'content': 'Chapter 5 content.',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final readerRepo = ReaderRepository(apiService: apiService, storageService: storageService);

      final ch1 = await readerRepo.loadChapter('b-1', '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(ch1.title, 'Chapter 5: Demographic Threat');
      expect(ch1.chapterIndex, 5);
      expect(ch1.id, '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(fetchCount, 1);

      // Second load from cache must preserve original title and index, not 'Chapter 01M22YCE...'
      final ch2 = await readerRepo.loadChapter('b-1', '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(ch2.title, 'Chapter 5: Demographic Threat');
      expect(ch2.chapterIndex, 5);
      expect(ch2.id, '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(fetchCount, 1);
    });

    test('ReaderRepository legacy raw string cache fallback does not synthesize title from ULID', () async {
      await storageService.cacheChapter('b-1', '01M22YCE6D6GZJAXZC8A39AVKE', 'Legacy cached content');

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: MockClient((_) async => http.Response('', 404)));
      final readerRepo = ReaderRepository(apiService: apiService, storageService: storageService);

      final ch = await readerRepo.loadChapter('b-1', '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(ch.content, 'Legacy cached content');
      expect(ch.title, isEmpty);
    });

    test('BookRepository stageUpload, commitUpload, deleteUploadJob delegate to ApiService', () async {
      final mockClient = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/v1/books/upload/stage') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-repo-1',
              'status': 'staged',
              'filename': 'earthsea.epub',
              'has_cover': false,
              'warnings': [],
              'metadata': {
                'title': 'A Wizard of Earthsea',
                'authors': ['Ursula K. Le Guin'],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/v1/books/upload/jobs/job-repo-1/commit') {
          return http.Response(
            jsonEncode({
              'id': 'book-earthsea-1',
              'title': 'A Wizard of Earthsea',
              'authors': [{'id': 'a1', 'name': 'Ursula K. Le Guin'}],
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'DELETE' && request.url.path == '/api/v1/books/upload/jobs/job-repo-1') {
          return http.Response('', 204);
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

      final job = await bookRepo.stageUpload(filename: 'earthsea.epub', bytes: [1, 2, 3]);
      expect(job.jobId, 'job-repo-1');
      expect(job.metadata.title, 'A Wizard of Earthsea');

      final coverUrl = bookRepo.getUploadJobCoverUrl('job-repo-1');
      expect(coverUrl, 'http://localhost:8080/api/v1/books/upload/jobs/job-repo-1/cover');

      final committed = await bookRepo.commitUpload(
        'job-repo-1',
        const StagedMetadata(
          title: 'A Wizard of Earthsea',
          authors: ['Ursula K. Le Guin'],
        ),
      );
      expect(committed?.id, 'book-earthsea-1');

      await expectLater(bookRepo.deleteUploadJob('job-repo-1'), completes);
    });

    test('BookRepository getStagedUploadJobs delegates to ApiService', () async {
      final mockClient = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/api/v1/books/upload/jobs' &&
            request.url.queryParameters['status'] == 'staged') {
          return http.Response(
            jsonEncode({
              'jobs': [
                {
                  'job_id': 'job-staged-42',
                  'status': 'staged',
                  'filename': 'neuromancer.epub',
                  'has_cover': true,
                  'metadata': {
                    'title': 'Neuromancer',
                    'authors': ['William Gibson'],
                  },
                }
              ],
              'total': 1,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

      final jobs = await bookRepo.getStagedUploadJobs();
      expect(jobs.length, 1);
      expect(jobs.first.jobId, 'job-staged-42');
      expect(jobs.first.filename, 'neuromancer.epub');
      expect(jobs.first.metadata.title, 'Neuromancer');
      expect(jobs.first.metadata.primaryAuthor, 'William Gibson');
    });

    test('StorageService persists auto-commit upload preference', () async {
      expect(storageService.getAutoCommitUploads(), isFalse);
      await storageService.saveAutoCommitUploads(true);
      expect(storageService.getAutoCommitUploads(), isTrue);
      await storageService.saveAutoCommitUploads(false);
      expect(storageService.getAutoCommitUploads(), isFalse);
    });

    test('BookRepository _hydrateBookProgress preserves server progress across getBooksPage, getBookDetail, updateBookMetadata, and mergeBooks', () async {
      final serverBookJson = {
        'id': 'pdf-book-1',
        'title': 'Field Guide',
        'layout': 'pdf',
        'has_pdf': true,
        'reading_progress_by_format': {
          'pdf': {
            'format': 'pdf',
            'file_id': 'f-pdf-1',
            'page_number': 15,
            'total_pages': 30,
            'progress': 0.5,
            'updated_at': '2026-01-01T00:00:00Z',
          },
        },
      };
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/books') {
          return http.Response(
            jsonEncode({'books': [serverBookJson], 'total': 1}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/api/v1/books/pdf-book-1' ||
            request.url.path == '/api/v1/books/pdf-book-1/metadata') {
          return http.Response(
            jsonEncode(serverBookJson),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/api/v1/utilities/merge-books') {
          return http.Response(
            jsonEncode({'book': serverBookJson}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

      final page = await bookRepo.getBooksPage();
      expect(page.books.single.readingProgress, 0.5);

      final detail = await bookRepo.getBookDetail('pdf-book-1');
      expect(detail.readingProgress, 0.5);

      final updated = await bookRepo.updateBookMetadata('pdf-book-1', title: 'Field Guide');
      expect(updated.readingProgress, 0.5);

      final merged = await bookRepo.mergeBooks(
        primaryBookId: 'pdf-book-1',
        duplicateBookIds: const ['dup-1'],
      );
      expect(merged.readingProgress, 0.5);
    });

    test('BookRepository lazily backfills and deletes legacy SharedPreferences progress once', () async {
      SharedPreferences.setMockInitialValues({
        'shelfd_saved_user_id': 'user-1',
        'shelfd_progress_legacy-book': 0.72,
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      int progressPostCount = 0;
      double? postedProgress;
      final mockClient = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/books/legacy-book') {
          return http.Response(
            jsonEncode({'id': 'legacy-book', 'title': 'Legacy EPUB'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/v1/books/legacy-book/progress') {
          progressPostCount++;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          postedProgress = (body['progress'] as num?)?.toDouble();
          return http.Response(
            jsonEncode({'format': 'epub', 'progress': postedProgress}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
      final bookRepo = BookRepository(apiService: apiService, storageService: storage);

      final book = await bookRepo.getBookDetail('legacy-book');
      await Future<void>.delayed(Duration.zero);
      expect(book.readingProgress, 0.72);
      expect(progressPostCount, 1);
      expect(postedProgress, 0.72);
      expect(storage.getLegacyReadingProgress('legacy-book'), isNull);
      expect(storage.getReadingProgress('legacy-book', format: 'epub'), 0.72);

      // Second fetch must not backfill again
      await bookRepo.getBookDetail('legacy-book');
      await Future<void>.delayed(Duration.zero);
      expect(progressPostCount, 1);
    });
  });
}
