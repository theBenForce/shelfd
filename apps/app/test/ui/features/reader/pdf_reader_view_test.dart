import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/models/audiobook.dart';
import 'package:shelf/data/models/book.dart';
import 'package:shelf/data/models/chapter.dart';
import 'package:shelf/data/models/highlight.dart';
import 'package:shelf/data/services/api_service.dart';
import 'package:shelf/data/services/storage_service.dart';
import 'package:shelf/ui/core/theme.dart';
import 'package:shelf/ui/features/reader/pdf/pdf_outline_drawer.dart';
import 'package:shelf/ui/features/reader/pdf/pdf_reader_view.dart';
import 'package:shelf/ui/features/reader/shared/book_reader_dispatcher.dart';
import 'package:shelf/ui/state/providers.dart';

class _FakePdfViewportAdapter implements PdfViewportAdapter {
  Uri? lastUri;
  Map<String, String> lastHeaders = const {};
  int? lastInitialPage;
  PdfSpreadMode? lastSpreadMode;
  ColorFilter? lastColorFilter;
  final List<int> jumpedPages = [];
  String? lastSearchQuery;
  bool nextMatchCalled = false;
  bool prevMatchCalled = false;

  ValueChanged<int>? _onPageChanged;
  void Function(int totalPages, List<PdfOutlineEntry> outline)? _onDocumentReady;
  ValueChanged<Highlight>? _onHighlightTap;
  Widget Function(
    BuildContext context,
    TextSelectionToolbarAnchors anchors,
    PdfSelectionPayload payload,
    VoidCallback dismiss,
  )? _selectionMenuBuilder;

  PdfSelectionPayload? activeSelection;
  final List<PdfOutlineEntry> outlineEntries;
  final int totalPages;

  _FakePdfViewportAdapter({
    this.outlineEntries = const [
      PdfOutlineEntry(title: 'Chapter 1: Intro', pageNumber: 1),
      PdfOutlineEntry(title: 'Chapter 2: Deep Dive', pageNumber: 5),
    ],
    this.totalPages = 10,
  });

  void simulateDocumentReady() {
    _onDocumentReady?.call(totalPages, outlineEntries);
  }

  void simulatePageChange(int page) {
    _onPageChanged?.call(page);
  }

  void simulateHighlightTap(Highlight hl) {
    _onHighlightTap?.call(hl);
  }

  @override
  Widget buildViewer({
    required BuildContext context,
    required Uri uri,
    required Map<String, String> headers,
    required int initialPageNumber,
    required PdfSpreadMode spreadMode,
    required ColorFilter? pageImageColorFilter,
    required List<Highlight> highlights,
    required String? bookFileId,
    required ValueChanged<int> onPageChanged,
    required void Function(int totalPages, List<PdfOutlineEntry> outline)
        onDocumentReady,
    required ValueChanged<Highlight> onHighlightTap,
    required Widget Function(
      BuildContext context,
      TextSelectionToolbarAnchors anchors,
      PdfSelectionPayload payload,
      VoidCallback dismiss,
    ) selectionMenuBuilder,
  }) {
    lastUri = uri;
    lastHeaders = headers;
    lastInitialPage = initialPageNumber;
    lastSpreadMode = spreadMode;
    lastColorFilter = pageImageColorFilter;
    _onPageChanged = onPageChanged;
    _onDocumentReady = onDocumentReady;
    _onHighlightTap = onHighlightTap;
    _selectionMenuBuilder = selectionMenuBuilder;

    return Stack(
      key: const Key('fake_pdf_viewport'),
      children: [
        Center(
          child: Text(
            'Fake PDF Viewport (${spreadMode.name}, dark=${pageImageColorFilter != null})',
          ),
        ),
        if (activeSelection != null && _selectionMenuBuilder != null)
          _selectionMenuBuilder!(
            context,
            const TextSelectionToolbarAnchors(
              primaryAnchor: Offset(100, 100),
              secondaryAnchor: Offset(100, 140),
            ),
            activeSelection!,
            () => activeSelection = null,
          ),
      ],
    );
  }

  @override
  Future<void> goToPage(int pageNumber) async {
    jumpedPages.add(pageNumber);
    _onPageChanged?.call(pageNumber);
  }

  @override
  Future<void> zoomIn() async {}

  @override
  Future<void> zoomOut() async {}

  @override
  void startTextSearch(String query, ValueChanged<PdfSearchProgress> onUpdate) {
    lastSearchQuery = query;
    onUpdate(const PdfSearchProgress(matchCount: 3, currentIndex: 0));
  }

  @override
  Future<void> nextSearchMatch() async {
    nextMatchCalled = true;
  }

  @override
  Future<void> prevSearchMatch() async {
    prevMatchCalled = true;
  }

  @override
  void clearTextSearch() {
    lastSearchQuery = null;
  }

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Book buildSamplePdfBook({
    String textLayerStatus = 'full',
    List<Chapter> chapters = const [
      Chapter(
        id: 'ch-1',
        bookId: 'pdf-1',
        chapterIndex: 1,
        title: 'Intro',
        href: 'page=1-4',
        sourceFormat: 'pdf',
        bookFileId: 'file-pdf-1',
      ),
      Chapter(
        id: 'ch-2',
        bookId: 'pdf-1',
        chapterIndex: 2,
        title: 'Deep Dive',
        href: 'page=5-10',
        sourceFormat: 'pdf',
        bookFileId: 'file-pdf-1',
      ),
    ],
    List<Highlight> highlights = const [],
  }) {
    return Book(
      id: 'pdf-1',
      title: 'Systems Architecture',
      layout: 'pdf',
      textLayerStatus: textLayerStatus,
      chapters: chapters,
      highlights: highlights,
      files: [
        BookFile(
          id: 'file-pdf-1',
          bookId: 'pdf-1',
          fileType: 'pdf',
          filePath: '/library/Ada/Systems Architecture.pdf',
          pageCount: 10,
          textLayerStatus: textLayerStatus,
        ),
      ],
    );
  }

  testWidgets(
      'PdfReaderView supports Dark OLED toggle, spread toggle, outline jump, Previously On badge, search, and 3s progress sync',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);

    Map<String, dynamic>? lastProgressBody;
    Map<String, dynamic>? lastRecapBody;
    final mockClient = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/api/v1/books/pdf-1/progress') {
        lastProgressBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(lastProgressBody),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'POST' && request.url.path == '/api/v1/books/pdf-1/recap') {
        lastRecapBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'book_id': 'pdf-1',
            'chapter_index': lastRecapBody!['chapter_index'],
            'summary': 'Summary up to page 5.',
            'cached': false,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'GET' && request.url.path == '/api/v1/books/pdf-1') {
        return http.Response(
          jsonEncode(buildSamplePdfBook().toJson()),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });

    final apiService = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok-secret',
      client: mockClient,
    );
    final adapter = _FakePdfViewportAdapter();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          storageServiceProvider.overrideWithValue(storage),
          apiServiceProvider.overrideWithValue(apiService),
        ],
        child: MaterialApp(
          theme: AppTheme.buildTheme(ReadingThemeMode.bone),
          home: PdfReaderView(
            book: buildSamplePdfBook(),
            viewportAdapter: adapter,
          ),
        ),
      ),
    );
    await tester.pump();

    // Stream URL omits query token and passes origin-scoped Authorization header
    expect(adapter.lastUri.toString(),
        'http://localhost:8080/api/v1/books/pdf-1/files/file-pdf-1/stream');
    expect(adapter.lastHeaders['Authorization'], 'Bearer tok-secret');
    expect(adapter.lastColorFilter, isNull);

    adapter.simulateDocumentReady();
    await tester.pump();

    // 1-tap Dark OLED toggle persists under shelfd_pdf_color_mode
    await tester.tap(find.byKey(const Key('pdf_color_mode_toggle')));
    await tester.pump();
    expect(adapter.lastColorFilter, equals(kPdfDarkOledColorFilter));
    expect(storage.getPdfColorMode(), 'dark');

    // Spread toggle cycles continuous -> singlePage -> facing
    await tester.tap(find.byKey(const Key('pdf_spread_mode_toggle')));
    await tester.pump();
    expect(adapter.lastSpreadMode, PdfSpreadMode.singlePage);
    await tester.tap(find.byKey(const Key('pdf_spread_mode_toggle')));
    await tester.pump();
    expect(adapter.lastSpreadMode, PdfSpreadMode.facing);

    // Search bar opens and queries adapter
    await tester.tap(find.byKey(const Key('pdf_search_button')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('pdf_search_input')), 'pipeline');
    await tester.pump();
    expect(adapter.lastSearchQuery, 'pipeline');
    expect(find.text('1/3'), findsOneWidget);

    // Open outline drawer, jump to page 5, and trigger Previously On
    await tester.tap(find.byKey(const Key('pdf_outline_button')));
    await tester.pumpAndSettle();
    expect(find.text('Chapter 2: Deep Dive'), findsOneWidget);
    await tester.tap(find.text('Chapter 2: Deep Dive'));
    await tester.pumpAndSettle();
    expect(adapter.jumpedPages, contains(5));

    // Wait 3s for debounced server progress sync
    await tester.pump(const Duration(seconds: 4));
    expect(lastProgressBody?['format'], 'pdf');
    expect(lastProgressBody?['page_number'], 5);

    // Open outline drawer again at page 5 and launch Previously On
    await tester.tap(find.byKey(const Key('pdf_outline_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pdf_previously_on_button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('pdf_previously_on_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('previously_on_ceiling_badge')), findsOneWidget);
    expect(find.text('Up to Page 5'), findsOneWidget);
  });

  testWidgets('PdfReaderView shows scanned PDF search notice and hides Previously On when zero pdf chapters exist',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final apiService = ApiService(
      baseUrl: 'http://localhost:8080',
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    final adapter = _FakePdfViewportAdapter(outlineEntries: const []);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          storageServiceProvider.overrideWithValue(storage),
          apiServiceProvider.overrideWithValue(apiService),
        ],
        child: MaterialApp(
          theme: AppTheme.buildTheme(ReadingThemeMode.bone),
          home: PdfReaderView(
            book: buildSamplePdfBook(
              textLayerStatus: 'none',
              chapters: const [],
            ),
            viewportAdapter: adapter,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('pdf_search_button')));
    await tester.pump();
    expect(find.text('Scanned PDF — text search unavailable'), findsOneWidget);

    await tester.tap(find.byKey(const Key('pdf_outline_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pdf_previously_on_button')), findsNothing);
  });

  testWidgets('BookReaderDispatcher mounts PdfReaderView for dual-format ?format=pdf and renders EPUB | PDF switcher',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);

    final dualBookJson = {
      'id': 'dual-1',
      'title': 'Dual Format Guide',
      'layout': 'reflowable',
      'has_pdf': true,
      'files': [
        {
          'id': 'f-epub',
          'book_id': 'dual-1',
          'file_type': 'epub',
          'format': 'epub',
          'file_path': '/library/Ada/guide.epub',
        },
        {
          'id': 'f-pdf',
          'book_id': 'dual-1',
          'file_type': 'pdf',
          'format': 'pdf',
          'file_path': '/library/Ada/guide.pdf',
          'page_count': 20,
        },
      ],
    };

    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v1/books/dual-1') {
        return http.Response(
          jsonEncode(dualBookJson),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });

    final apiService = ApiService(
      baseUrl: 'http://localhost:8080',
      client: mockClient,
    );
    final adapter = _FakePdfViewportAdapter();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          storageServiceProvider.overrideWithValue(storage),
          apiServiceProvider.overrideWithValue(apiService),
        ],
        child: MaterialApp(
          theme: AppTheme.buildTheme(ReadingThemeMode.bone),
          home: BookReaderDispatcher(
            bookId: 'dual-1',
            format: 'pdf',
            page: 3,
            pdfViewportAdapter: adapter,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fake_pdf_viewport')), findsOneWidget);
    expect(find.byKey(const Key('reader_format_switcher')), findsOneWidget);
    expect(adapter.lastInitialPage, 3);
  });
}
