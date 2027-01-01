import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/data/api/activity_api.dart';
import 'package:shelf/data/api/auth_api.dart';
import 'package:shelf/data/api/catalog_api.dart';
import 'package:shelf/data/api/reader_api.dart';
import 'package:shelf/data/api/upload_api.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/domain/annotations.dart';
import 'package:shelf/platform/files/book_file_picker.dart';

File _resolveShelfdBinary() {
  final candidates = [
    File('../server/dist/shelfd'),
    File('apps/server/dist/shelfd'),
  ];
  for (final file in candidates) {
    if (file.existsSync()) return file;
  }
  throw StateError(
    'Could not find built shelfd binary. Run `pnpm --filter @shelfd/server build` first.',
  );
}

Future<int> _reserveFreePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

/// Builds a valid PDF 1.4 document with [pageTexts] (one page per entry).
/// Passing empty strings produces a scanned/zero-text PDF (`text_layer_status = 'none'`).
Uint8List _buildMinimalPdf({
  required String title,
  required String author,
  required List<String> pageTexts,
}) {
  final objects = <String>[];
  final pageObjIds = <int>[];
  final numPages = pageTexts.isEmpty ? 1 : pageTexts.length;
  for (int i = 0; i < numPages; i++) {
    pageObjIds.add(5 + i * 2);
  }

  objects.add('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');
  final kids = pageObjIds.map((id) => '$id 0 R').join(' ');
  objects.add(
    '2 0 obj\n<< /Type /Pages /Kids [$kids] /Count $numPages >>\nendobj\n',
  );
  objects.add(
    '3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n',
  );
  objects.add(
    '4 0 obj\n<< /Title ($title) /Author ($author) >>\nendobj\n',
  );

  for (int i = 0; i < numPages; i++) {
    final pageId = 5 + i * 2;
    final contentId = pageId + 1;
    final text = i < pageTexts.length ? pageTexts[i] : '';
    final escaped = text
        .replaceAll('\\', '\\\\')
        .replaceAll('(', '\\(')
        .replaceAll(')', '\\)');
    final stream = escaped.isNotEmpty
        ? 'BT /F1 12 Tf 72 720 Td ($escaped) Tj ET'
        : 'q 0.9 0.9 0.9 rg 0 0 612 792 re f Q';
    objects.add(
      '$pageId 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents $contentId 0 R >>\nendobj\n',
    );
    objects.add(
      '$contentId 0 obj\n<< /Length ${utf8.encode(stream).length} >>\nstream\n$stream\nendstream\nendobj\n',
    );
  }

  final out = BytesBuilder(copy: false);
  out.add(utf8.encode('%PDF-1.4\n'));
  final offsets = <int>[0];
  for (final obj in objects) {
    offsets.add(out.length);
    out.add(utf8.encode(obj));
  }
  final xrefOffset = out.length;
  out.add(utf8.encode('xref\n0 ${objects.length + 1}\n'));
  out.add(utf8.encode('0000000000 65535 f \n'));
  for (int i = 1; i < offsets.length; i++) {
    out.add(utf8.encode('${offsets[i].toString().padLeft(10, '0')} 00000 n \n'));
  }
  out.add(utf8.encode(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R /Info 4 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n',
  ));
  return out.takeBytes();
}

Future<String> _waitForBookIdByTitle(
  CatalogApi catalogApi,
  String title, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final res = await catalogApi.listBooks(perPage: 100, search: title);
    for (final b in res.books) {
      if (b.title.toLowerCase() == title.toLowerCase()) {
        return b.id;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw StateError('Timed out waiting for async PDF book "$title" to appear');
}

void main() {
  late String liveBaseUrl;
  late String adminUsername;
  late String adminPassword;
  Process? spawnedServer;
  Directory? spawnedTempDir;
  Directory? spawnedLibraryDir;

  setUpAll(() async {
    adminUsername = (Platform.environment['SHELFD_ADMIN_USERNAME'] ?? '').isNotEmpty
        ? Platform.environment['SHELFD_ADMIN_USERNAME']!
        : 'admin';
    adminPassword = (Platform.environment['SHELFD_ADMIN_PASSWORD'] ?? '').isNotEmpty
        ? Platform.environment['SHELFD_ADMIN_PASSWORD']!
        : 'live-pdf-e2e-pass-123';

    final configuredUrl = (Platform.environment['SHELFD_LIVE_URL'] ?? '').trim();
    if (configuredUrl.isNotEmpty) {
      liveBaseUrl = configuredUrl.endsWith('/')
          ? configuredUrl.substring(0, configuredUrl.length - 1)
          : configuredUrl;
      return;
    }

    final binary = _resolveShelfdBinary();
    final port = await _reserveFreePort();
    final tempDir = Directory.systemTemp.createTempSync('shelfd-pdf-e2e-');
    spawnedTempDir = tempDir;

    final dataDir = Directory('${tempDir.path}/data')..createSync();
    final libraryDir = Directory('${tempDir.path}/library')..createSync();
    final pluginsDir = Directory('${tempDir.path}/plugins')..createSync();
    spawnedLibraryDir = libraryDir;

    liveBaseUrl = 'http://127.0.0.1:$port';
    spawnedServer = await Process.start(
      binary.path,
      const [],
      environment: {
        ...Platform.environment,
        'SHELFD_SERVER_HOST': '127.0.0.1',
        'SHELFD_SERVER_PORT': '$port',
        'SHELFD_STORAGE_DATA_DIR': dataDir.path,
        'SHELFD_SQLITE_PATH': '${dataDir.path}/sqlite.db',
        'SHELFD_STORAGE_LIBRARY_DIR': libraryDir.path,
        'SHELFD_PLUGINS_DIR': pluginsDir.path,
        'SHELFD_CAST_ENABLED': 'false',
        'SHELFD_JWT_SECRET': 'live-pdf-e2e-jwt-secret-key-0123456789',
        'SHELFD_ADMIN_USERNAME': adminUsername,
        'SHELFD_ADMIN_PASSWORD': adminPassword,
      },
    );

    final healthUri = Uri.parse('$liveBaseUrl/health');
    final client = http.Client();
    try {
      bool ready = false;
      for (int attempt = 0; attempt < 60; attempt++) {
        try {
          final resp = await client
              .get(healthUri)
              .timeout(const Duration(milliseconds: 500));
          if (resp.statusCode == 200) {
            ready = true;
            break;
          }
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (!ready) {
        throw StateError('Spawned Shelfd server failed health check at $healthUri');
      }
    } finally {
      client.close();
    }
  });

  tearDownAll(() async {
    spawnedServer?.kill(ProcessSignal.sigterm);
    if (spawnedServer != null) {
      await spawnedServer!.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          spawnedServer?.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
    if (spawnedTempDir != null && spawnedTempDir!.existsSync()) {
      spawnedTempDir!.deleteSync(recursive: true);
    }
  });

  test(
      'PDF end-to-end: streaming 202 commit, scanned PDF 422->200 markdown, 206 byte-range + ETag, progress sync, highlights, and ULID stability',
      () async {
    final rawClient = http.Client();
    addTearDown(rawClient.close);

    final anonHttp = ShelfdHttpClient(baseUrl: liveBaseUrl, client: rawClient);
    final loginRes = await AuthApi(anonHttp).login(
      username: adminUsername,
      password: adminPassword,
      deviceName: 'PDF Live E2E',
    );
    final authHttp = ShelfdHttpClient(
      baseUrl: liveBaseUrl,
      token: loginRes.token,
      client: rawClient,
    );
    final catalogApi = CatalogApi(authHttp);
    final readerApi = ReaderApi(authHttp);
    final uploadApi = UploadApi(authHttp);
    final activityApi = ActivityApi(authHttp);

    // 1. Streaming stage + 202 Accepted async commit of a multi-page digital PDF
    final digitalBytes = _buildMinimalPdf(
      title: 'Live Digital Spec',
      author: 'Ada Lovelace',
      pageTexts: [
        'Chapter 1 Introduction to Analytical Engines and PDF streaming.',
        'Chapter 2 Byte range requests and normalized highlight coordinates.',
      ],
    );
    final stagedDigital = await uploadApi.stageUpload(
      PickedBookFile(
        name: 'live-digital-spec.pdf',
        openRead: () => Stream.fromIterable([
          digitalBytes.sublist(0, digitalBytes.length ~/ 2),
          digitalBytes.sublist(digitalBytes.length ~/ 2),
        ]),
        length: () async => digitalBytes.length,
      ),
      client: rawClient,
    );
    expect(stagedDigital.metadata.bookType, 'pdf');

    final commitRes = await uploadApi.commitJob(
      stagedDigital.jobId,
      stagedDigital.metadata.copyWith(
        title: 'Live Digital Spec',
        authors: const ['Ada Lovelace'],
      ),
    );
    expect(commitRes.queuedAsync, isTrue);
    expect(commitRes.book, isNull);

    final digitalBookId =
        await _waitForBookIdByTitle(catalogApi, 'Live Digital Spec');
    final digitalBook = await catalogApi.getBook(digitalBookId);
    expect(digitalBook.isStandalonePdf, isTrue);
    expect(digitalBook.hasPdf, isTrue);
    expect(digitalBook.primaryPdfFile, isNotNull);
    final pdfFileId = digitalBook.primaryPdfFile!.id;

    // 2. Verify sidecar-clean /library (zero cover.* files created in /library)
    if (spawnedLibraryDir != null) {
      final sidecarCovers = spawnedLibraryDir!
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.uri.pathSegments.last.toLowerCase().startsWith('cover.'))
          .toList();
      expect(sidecarCovers, isEmpty);
    }

    // 3. Verify HEAD and 206 Partial Content byte-range streaming + quoted ETag + CORS headers
    final streamUrl = Uri.parse(
      readerApi.buildAudioStreamUrl(digitalBook.id, fileId: pdfFileId),
    );
    final headReq = http.Request('HEAD', streamUrl)
      ..headers['Authorization'] = 'Bearer ${loginRes.token}'
      ..headers['Origin'] = 'http://localhost:3000';
    final headResp = await rawClient.send(headReq);
    expect(headResp.statusCode, 200);
    expect(headResp.headers['accept-ranges'], 'bytes');
    expect(headResp.headers['etag'], startsWith('"'));
    expect(headResp.headers['etag'], endsWith('"'));

    final rangeReq = http.Request('GET', streamUrl)
      ..headers['Authorization'] = 'Bearer ${loginRes.token}'
      ..headers['Range'] = 'bytes=0-15'
      ..headers['Origin'] = 'http://localhost:3000';
    final rangeStreamed = await rawClient.send(rangeReq);
    final rangeResp = await http.Response.fromStream(rangeStreamed);
    expect(rangeResp.statusCode, 206);
    expect(rangeResp.bodyBytes.length, 16);
    expect(rangeResp.headers['content-range'], startsWith('bytes 0-15/'));
    expect(
      (rangeResp.headers['access-control-expose-headers'] ?? '').toLowerCase(),
      allOf(contains('content-range'), contains('etag')),
    );

    // 4. Cross-device (book_id, user_id, format) progress sync & normalized PDF highlight
    final savedPdfProg = await readerApi.saveReadingProgress(
      digitalBook.id,
      format: 'pdf',
      fileId: pdfFileId,
      pageNumber: 2,
      totalPages: 2,
      progress: 1.0,
    );
    expect(savedPdfProg.pageNumber, 2);

    final savedEpubProg = await readerApi.saveReadingProgress(
      digitalBook.id,
      format: 'epub',
      chapterIndex: 1,
      progress: 0.25,
    );
    expect(savedEpubProg.progress, closeTo(0.25, 1e-6));

    final fetchedPdfProg =
        await readerApi.getReadingProgress(digitalBook.id, format: 'pdf');
    expect(fetchedPdfProg?.pageNumber, 2);

    final hlLocation = const PdfHighlightLocation(
      v: 1,
      page: 2,
      rects: [PdfHighlightRect(left: 0.1, bottom: 0.7, right: 0.8, top: 0.75)],
    ).toJsonString();
    final createdHl = await readerApi.createHighlight(
      digitalBook.id,
      selectedText: 'normalized highlight coordinates',
      color: 'yellow',
      note: 'Persists across rescan',
      format: 'pdf',
      bookFileId: pdfFileId,
      pageNumber: 2,
      location: hlLocation,
    );
    expect(createdHl.format, 'pdf');
    expect(createdHl.pageNumber, 2);

    // Repeat library scan must preserve book_files ULID and highlights
    await activityApi.triggerLibraryScan();
    await Future<void>.delayed(const Duration(seconds: 1));
    final rescannedBook = await catalogApi.getBook(digitalBook.id);
    expect(rescannedBook.primaryPdfFile?.id, pdfFileId);
    expect(rescannedBook.highlights.any((h) => h.id == createdHl.id), isTrue);

    // 5. Scanned zero-text PDF: completes with text_layer_status == 'none',
    // 422 pdf_no_text_layer on empty Markdown export, then 200 after highlight added.
    final scannedBytes = _buildMinimalPdf(
      title: 'Live Scanned Artbook',
      author: 'Grace Hopper',
      pageTexts: [''],
    );
    final stagedScanned = await uploadApi.stageUpload(
      PickedBookFile(
        name: 'live-scanned-artbook.pdf',
        bytes: scannedBytes,
      ),
      client: rawClient,
    );
    final scannedCommit = await uploadApi.commitJob(
      stagedScanned.jobId,
      stagedScanned.metadata.copyWith(
        title: 'Live Scanned Artbook',
        authors: const ['Grace Hopper'],
      ),
    );
    expect(scannedCommit.queuedAsync, isTrue);

    final scannedBookId =
        await _waitForBookIdByTitle(catalogApi, 'Live Scanned Artbook');
    final scannedBook = await catalogApi.getBook(scannedBookId);
    expect(scannedBook.textLayerStatus, 'none');

    // Empty Markdown export rejects with 422 pdf_no_text_layer
    final emptyMdResp = await rawClient.get(
      Uri.parse('$liveBaseUrl/api/v1/books/${scannedBook.id}/markdown'),
      headers: {'Authorization': 'Bearer ${loginRes.token}'},
    );
    expect(emptyMdResp.statusCode, 422);
    expect(emptyMdResp.body, contains('pdf_no_text_layer'));

    // Adding a user highlight note enables 200 Markdown export
    await readerApi.createHighlight(
      scannedBook.id,
      selectedText: 'Plate 1',
      color: 'blue',
      note: 'User annotation on scanned page',
      format: 'pdf',
      bookFileId: scannedBook.primaryPdfFile?.id,
      pageNumber: 1,
      location: const PdfHighlightLocation(
        v: 1,
        page: 1,
        rects: [PdfHighlightRect(left: 0.1, bottom: 0.1, right: 0.5, top: 0.2)],
      ).toJsonString(),
    );
    final annotatedMdResp = await rawClient.get(
      Uri.parse('$liveBaseUrl/api/v1/books/${scannedBook.id}/markdown'),
      headers: {'Authorization': 'Bearer ${loginRes.token}'},
    );
    expect(annotatedMdResp.statusCode, 200);
    expect(annotatedMdResp.body, contains('User annotation on scanned page'));
  });
}
