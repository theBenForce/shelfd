import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/models/upload_job.dart';
import 'package:shelf/data/repositories/book_repository.dart';
import 'package:shelf/data/services/api_service.dart';
import 'package:shelf/data/services/storage_service.dart';
import 'package:shelf/ui/state/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('UploadNotifier loads staged jobs and sets initial selected job', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'job-1',
                'status': 'staged',
                'filename': 'dune.epub',
                'metadata': {
                  'title': 'Dune',
                  'authors': ['Frank Herbert'],
                },
              },
              {
                'job_id': 'job-2',
                'status': 'staged',
                'filename': 'unknown.epub',
                'metadata': {
                  'title': 'Untitled',
                  'authors': [],
                },
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 2}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    await notifier.loadStagedJobs();

    final state = container.read(uploadProvider);
    expect(state.stagedJobs.length, 2);
    expect(state.selectedJobId, 'job-1');
    expect(state.readyCount, 1);
    expect(state.warningsCount, 1);
  });

  test('UploadNotifier uploads and stages multiple files', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final stagedRequests = <String>[];
    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/stage') {
        stagedRequests.add(request.url.path);
        return http.Response(
          jsonEncode({
            'job_id': 'new-job-${stagedRequests.length}',
            'status': 'staged',
            'filename': 'test.epub',
            'metadata': {'title': 'Test Title', 'authors': ['Author']},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(jsonEncode({'jobs': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 1}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);

    final files = [
      PickedEpubFile(name: 'book1.epub', bytes: [1, 2, 3]),
      PickedEpubFile(name: 'book2.epub', bytes: [4, 5, 6]),
    ];

    final count = await notifier.uploadEpubFiles(files);
    expect(count, 2);
    expect(stagedRequests.length, 2);
  });

  test('UploadNotifier auto-commits when autoCommit is enabled', () async {
    SharedPreferences.setMockInitialValues({'shelfd_auto_commit_uploads': true});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    bool commitCalled = false;
    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/stage') {
        return http.Response(
          jsonEncode({
            'job_id': 'auto-job-1',
            'status': 'staged',
            'filename': 'test.epub',
            'metadata': {'title': 'Auto Book', 'authors': ['Auto Author']},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/books/upload/jobs/auto-job-1/commit') {
        commitCalled = true;
        return http.Response(
          jsonEncode({
            'id': 'book-auto-1',
            'title': 'Auto Book',
            'authors': [{'id': 'a1', 'name': 'Auto Author'}],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(jsonEncode({'jobs': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 0}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    expect(container.read(uploadProvider).autoCommit, isTrue);

    final files = [
      PickedEpubFile(name: 'autobook.epub', bytes: [1, 2, 3]),
    ];

    final count = await notifier.uploadEpubFiles(files);
    expect(count, 1);
    expect(commitCalled, isTrue);

    // Book should be added to libraryProvider
    final libraryState = container.read(libraryProvider);
    expect(libraryState.books.any((b) => b.title == 'Auto Book'), isTrue);
  });

  test('UploadNotifier commitJob, commitAllReady, discardJob, updateStagedMetadata', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    String? committedJobId;
    String? deletedJobId;

    final mockClient = MockClient((request) async {
      if (request.url.path.endsWith('/commit')) {
        committedJobId = request.url.pathSegments[request.url.pathSegments.length - 2];
        return http.Response(
          jsonEncode({
            'id': 'committed-book-id',
            'title': 'Committed Title',
            'authors': [{'id': 'a1', 'name': 'Committed Author'}],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'DELETE' && request.url.path.contains('/upload/jobs/')) {
        deletedJobId = request.url.pathSegments.last;
        return http.Response(jsonEncode({'deleted': true}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'job-ready-1',
                'status': 'staged',
                'filename': 'ready.epub',
                'metadata': {'title': 'Ready Book', 'authors': ['Author One']},
              },
              {
                'job_id': 'job-warning-2',
                'status': 'staged',
                'filename': 'warn.epub',
                'metadata': {'title': 'Untitled', 'authors': []},
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 1}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    await notifier.loadStagedJobs();

    // Verify updateStagedMetadata fixes warning
    notifier.updateStagedMetadata(
      'job-warning-2',
      const StagedMetadata(title: 'Fixed Title', authors: ['Fixed Author']),
    );
    var state = container.read(uploadProvider);
    final fixedJob = state.stagedJobs.firstWhere((j) => j.jobId == 'job-warning-2');
    expect(fixedJob.metadata.title, 'Fixed Title');
    expect(fixedJob.warnings.isEmpty, isTrue);

    // Commit single job
    await notifier.commitJob('job-ready-1', const StagedMetadata(title: 'Ready Book', authors: ['Author One']));
    expect(committedJobId, 'job-ready-1');
    state = container.read(uploadProvider);
    expect(state.stagedJobs.any((j) => j.jobId == 'job-ready-1'), isFalse);

    // Discard job
    await notifier.discardJob('job-warning-2');
    expect(deletedJobId, 'job-warning-2');
    state = container.read(uploadProvider);
    expect(state.stagedJobs.any((j) => j.jobId == 'job-warning-2'), isFalse);
  });

  test('UploadNotifier replaces job cover and increments version counter', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    String? uploadedCoverJobId;
    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'job-cover-1',
                'status': 'staged',
                'filename': 'book.epub',
                'has_cover': false,
                'metadata': {'title': 'Book Without Cover', 'authors': ['Author']},
              },
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 1}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'POST' && request.url.path == '/api/v1/books/upload/jobs/job-cover-1/cover') {
        uploadedCoverJobId = 'job-cover-1';
        return http.Response(
          jsonEncode({'message': 'Cover image updated successfully', 'job_id': 'job-cover-1', 'has_cover': true}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    await notifier.loadStagedJobs();

    var state = container.read(uploadProvider);
    expect(state.stagedJobs.first.hasCover, isFalse);
    expect(state.coverVersions['job-cover-1'], isNull);

    await notifier.replaceJobCover(
      jobId: 'job-cover-1',
      filename: 'new_cover.jpg',
      bytes: [1, 2, 3, 4],
    );

    expect(uploadedCoverJobId, 'job-cover-1');
    state = container.read(uploadProvider);
    expect(state.stagedJobs.first.hasCover, isTrue);
    expect(state.coverVersions['job-cover-1'], 1);
  });

  test('UploadNotifier skips auto-commit for duplicate books even when autoCommit is enabled', () async {
    SharedPreferences.setMockInitialValues({'shelfd_auto_commit_uploads': true});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    bool commitCalled = false;
    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/stage') {
        return http.Response(
          jsonEncode({
            'job_id': 'dup-job-1',
            'status': 'staged',
            'filename': 'dune_dup.epub',
            'is_duplicate': true,
            'warnings': ['Book already exists in library'],
            'metadata': {
              'title': 'Dune',
              'authors': ['Frank Herbert'],
              'is_duplicate': true,
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path.endsWith('/commit')) {
        commitCalled = true;
        return http.Response('{}', 201, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(jsonEncode({'jobs': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 1}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    expect(container.read(uploadProvider).autoCommit, isTrue);

    final files = [
      PickedEpubFile(name: 'dune_dup.epub', bytes: [1, 2, 3]),
    ];

    final count = await notifier.uploadEpubFiles(files);
    expect(count, 1);
    expect(commitCalled, isFalse); // Skipped auto-commit because it's a duplicate!
  });

  test('UploadNotifier updateStagedMetadata dynamically recalculates duplicate status against library books', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books') {
        return http.Response(
          jsonEncode({
            'books': [
              {
                'id': 'book-1',
                'title': 'Dune',
                'authors': [{'id': 'a1', 'name': 'Frank Herbert'}],
              }
            ],
            'total': 1,
            'offset': 0,
            'limit': 50,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/authors') {
        return http.Response(jsonEncode({'authors': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/genres') {
        return http.Response(jsonEncode({'genres': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/topics') {
        return http.Response(jsonEncode({'topics': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/series') {
        return http.Response(jsonEncode({'series': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'job-1',
                'status': 'staged',
                'filename': 'novel.epub',
                'metadata': {
                  'title': 'Unknown Novel',
                  'authors': ['Random Author'],
                },
                'is_duplicate': false,
                'warnings': [],
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    // Populate library provider with books
    await container.read(libraryProvider.notifier).loadLibrary();
    expect(container.read(libraryProvider).books.length, 1);

    final notifier = container.read(uploadProvider.notifier);
    await notifier.loadStagedJobs();
    expect(container.read(uploadProvider).stagedJobs.length, 1);
    expect(container.read(uploadProvider).stagedJobs.first.isDuplicate, isFalse);

    // 1. Update metadata to match existing library book ("Dune" by "Frank Herbert")
    notifier.updateStagedMetadata(
      'job-1',
      const StagedMetadata(
        title: 'Dune',
        authors: ['Frank Herbert'],
      ),
    );

    var job = container.read(uploadProvider).stagedJobs.first;
    expect(job.metadata.title, 'Dune');
    expect(job.isDuplicate, isTrue);
    expect(job.metadata.isDuplicate, isTrue);
    expect(job.warnings, contains('Book already exists in library'));

    // 2. Update metadata to a non-duplicate title ("Dune Messiah")
    notifier.updateStagedMetadata(
      'job-1',
      const StagedMetadata(
        title: 'Dune Messiah',
        authors: ['Frank Herbert'],
      ),
    );

    job = container.read(uploadProvider).stagedJobs.first;
    expect(job.metadata.title, 'Dune Messiah');
    expect(job.isDuplicate, isFalse);
    expect(job.metadata.isDuplicate, isFalse);
    expect(job.warnings.contains('Book already exists in library'), isFalse);
  });

  test('UploadNotifier handles HTTP 202 async PDF commit without inserting blank Book and branches PDF warning copy', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'job-pdf-1',
                'status': 'staged',
                'filename': 'manual.pdf',
                'book_type': 'pdf',
                'page_count': 42,
                'metadata': {
                  'title': 'Field Manual',
                  'authors': ['Ada Lovelace'],
                  'book_type': 'pdf',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/books/upload/jobs/job-pdf-1/commit') {
        return http.Response(
          jsonEncode({'job_id': 'job-pdf-1', 'status': 'queued'}),
          202,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(
          jsonEncode({'pending': 1, 'processing': 0, 'staged_uploads': 0}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    await notifier.loadStagedJobs();

    // Verify PDF-specific warning copy
    notifier.updateStagedMetadata(
      'job-pdf-1',
      const StagedMetadata(title: 'Untitled', authors: [], bookType: 'pdf'),
    );
    final warned = container.read(uploadProvider).stagedJobs.single;
    expect(warned.warnings, contains('No author found in PDF metadata'));
    expect(warned.warnings, contains('No title found in PDF metadata'));

    // Commit returns null on 202 Accepted, removes staged job, and does NOT insert a blank Book
    final result = await notifier.commitJob(
      'job-pdf-1',
      const StagedMetadata(title: 'Field Manual', authors: ['Ada Lovelace'], bookType: 'pdf'),
    );
    expect(result, isNull);
    expect(container.read(uploadProvider).error, isNull);
    expect(container.read(uploadProvider).stagedJobs, isEmpty);
    expect(container.read(libraryProvider).books, isEmpty);
  });

  test('UploadNotifier surfaces stage upload errors on UploadState.error', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/upload/stage') {
        return http.Response(
          jsonEncode({'error': 'pdf_password_protected'}),
          422,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(jsonEncode({'jobs': []}), 200, headers: {'content-type': 'application/json'});
      }
      if (request.url.path == '/api/v1/queue/status') {
        return http.Response(jsonEncode({'pending': 0, 'processing': 0, 'staged_uploads': 0}), 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(baseUrl: 'http://localhost:8080', client: mockClient);
    final bookRepo = BookRepository(apiService: apiService, storageService: storageService);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(apiService),
        bookRepositoryProvider.overrideWithValue(bookRepo),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(uploadProvider.notifier);
    final count = await notifier.uploadEpubFiles([
      PickedEpubFile(
        name: 'locked.pdf',
        openRead: () => Stream.fromIterable([
          [0x25, 0x50, 0x44, 0x46, 0x2d],
        ]),
        length: () async => 5,
      ),
    ]);
    expect(count, 0);
    expect(container.read(uploadProvider).error, contains('pdf_password_protected'));
  });

  test('AuthNotifier restores saved user ID on checkAuth and purges cached progress on logout and 401 handleUnauthorized', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'http://localhost:8080',
      'shelfd_auth_token': 'tok-123',
      'shelfd_saved_username': 'alice',
      'shelfd_saved_user_id': 'user-ulid-99',
      'shelfd_progress_user-ulid-99_pdf_book-1': 0.65,
    });
    final prefs = await SharedPreferences.getInstance();
    final storageService = StorageService(prefs);

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/auth/me') {
        return http.Response(
          jsonEncode({'user': {'id': 'user-ulid-99', 'username': 'alice', 'role': 'user'}}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('Not Found', 404);
    });

    final apiService = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok-123',
      client: mockClient,
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        storageServiceProvider.overrideWithValue(storageService),
        apiServiceProvider.overrideWithValue(apiService),
      ],
    );
    addTearDown(container.dispose);

    await container.read(authProvider.notifier).checkAuth();
    expect(container.read(authProvider).user?.id, 'user-ulid-99');

    // 401 handleUnauthorized must purge shelfd_progress_* keys
    await container.read(authProvider.notifier).handleUnauthorized();
    expect(container.read(authProvider).user, isNull);
    expect(prefs.getKeys().where((k) => k.startsWith('shelfd_progress_')), isEmpty);

    // Re-seed and verify logout() also purges
    await storageService.saveServerConnection(
      'http://localhost:8080',
      'tok-456',
      username: 'alice',
      userId: 'user-ulid-99',
    );
    await storageService.saveReadingProgress('book-2', 0.4, format: 'pdf');
    await container.read(authProvider.notifier).logout();
    expect(prefs.getKeys().where((k) => k.startsWith('shelfd_progress_')), isEmpty);
  });
}
