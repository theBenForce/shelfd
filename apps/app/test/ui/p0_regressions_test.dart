import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/domain/plugins.dart';
import 'package:shelf/platform/html_frame/html_frame.dart';
import 'package:shelf/state/activity_controller.dart';
import 'package:shelf/state/reading_session.dart';
import 'package:shelf/state/session_controller.dart';
import 'package:shelf/ui/design/primitives.dart';
import 'package:shelf/ui/design/theme.dart';
import 'package:shelf/ui/design/typography.dart';
import 'package:shelf/ui/features/book_detail/book_detail_screen.dart';
import 'package:shelf/ui/features/plugins/schema_form.dart';
import 'package:shelf/ui/features/reader/reader_shell.dart';
import 'package:shelf/ui/features/reader/reflowable/markdown_ast.dart';
import 'package:shelf/ui/features/settings/settings_screen.dart';
import 'package:shelf/ui/features/uploads/uploads_screen.dart';
import 'package:shelf/ui/features/utilities/utilities_screen.dart';

Future<AppStorage> _makeStorage({
  String serverUrl = 'https://books.example.com',
  String token = 'tok-1',
  String userId = 'u-1',
}) async {
  SharedPreferences.setMockInitialValues({
    'shelfd_server_url': serverUrl,
    'shelfd_saved_user_id': userId,
    'shelfd_saved_username': 'reader',
  });
  final prefs = await SharedPreferences.getInstance();
  final vault = InMemorySecureTokenVault();
  await vault.write('shelfd_auth_token', token);
  final storage = AppStorage(prefs, vault: vault);
  await storage.hydrateSecrets();
  return storage;
}

Widget _wrapApp({
  required Widget child,
  required AppStorage storage,
  http.Client? client,
  ReadingPaletteMode palette = ReadingPaletteMode.bone,
}) {
  return ProviderScope(
    overrides: [
      appStorageProvider.overrideWithValue(storage),
      enableLiveSseProvider.overrideWithValue(false),
      if (client != null)
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: client,
            onUnauthorized: onUnauthorized,
          ),
        ),
    ],
    child: MaterialApp(
      theme: buildShelfdTheme(palette),
      home: child,
    ),
  );
}

void main() {
  test('block-scoped read-along match highlights only the active block range', () {
    const block0 = 'fear is mentioned earlier in this prologue paragraph.';
    const block1 = 'I must not fear. Fear is the mind-killer.';
    const segText = 'Fear is the mind-killer.';

    expect(findReadalongMatchInBlock(block0, segText), isNull);
    final match = findReadalongMatchInBlock(block1, segText);
    expect(match, isNotNull);
    expect(block1.substring(match!.startOffset, match.endOffset), segText);
  });

  testWidgets('ShelfdTopBar omits status dot when connectionOnline is null', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfdTheme(ReadingPaletteMode.bone),
        home: const Scaffold(
          appBar: ShelfdTopBar(title: 'Plain Title'),
        ),
      ),
    );
    final dotFinder = find.byWidgetPredicate((w) {
      if (w is! Container) return false;
      final dec = w.decoration;
      return dec is BoxDecoration && dec.shape == BoxShape.circle;
    });
    expect(dotFinder, findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfdTheme(ReadingPaletteMode.bone),
        home: const Scaffold(
          appBar: ShelfdTopBar(title: 'Online Title', connectionOnline: true),
        ),
      ),
    );
    expect(dotFinder, findsOneWidget);
  });

  testWidgets('mobile 375x812 BookDetailScreen Chat with Book tab has zero layout errors', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = await _makeStorage();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-1') {
        return http.Response(
          jsonEncode({
            'id': 'b-1',
            'title': 'Dune',
            'synopsis': 'A story of Arrakis.',
            'layout': 'reflowable',
            'book_type': 'ebook',
            'authors': [{'id': 'a-1', 'name': 'Frank Herbert'}],
            'spine': [{'id': 'c1', 'book_id': 'b-1', 'chapter_index': 1, 'title': 'Ch 1'}],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-1/chat') {
        return http.Response(
          jsonEncode({'reply': 'Fear is the mind-killer.', 'citations': []}),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(
      _wrapApp(
        storage: storage,
        client: mock,
        child: const BookDetailScreen(bookId: 'b-1'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Chat with Book'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat with Book'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Send message'), findsOneWidget);
  });

  testWidgets('SchemaForm keeps secret masked while typing and disposes removed array controllers', (tester) async {
    Map<String, dynamic> latest = const {};
    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfdTheme(ReadingPaletteMode.bone),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SchemaForm(
              schema: const {
                'type': 'object',
                'properties': {
                  'api_key': {'type': 'string', 'title': 'API Key', 'secret': true},
                  'tags': {
                    'type': 'array',
                    'title': 'Tags',
                    'items': {'type': 'string'},
                  },
                },
              },
              initialValues: const {
                'api_key': kPluginSecretRedactedSentinel,
                'tags': ['one', 'two'],
              },
              secretFieldsSet: const {'api_key'},
              onChanged: (v) => latest = v,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final secretField = tester.widget<TextField>(find.byType(TextField).first);
    expect(secretField.obscureText, isTrue);

    await tester.enterText(find.byType(TextField).first, 'new-secret-value');
    await tester.pump();
    final updatedSecretField = tester.widget<TextField>(find.byType(TextField).first);
    expect(updatedSecretField.obscureText, isTrue);
    expect(latest['api_key'], 'new-secret-value');

    // Remove first dynamic array item and ensure clean disposal.
    final removeButtons = find.byIcon(Icons.delete_outline_rounded);
    expect(removeButtons, findsWidgets);
    await tester.tap(removeButtons.first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('UploadsScreen shows Approve All Ready (2) and PDF badge', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = await _makeStorage();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/upload/jobs' &&
          req.url.queryParameters['status'] == 'staged') {
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'job_id': 'j-1',
                'status': 'staged',
                'filename': 'spec.pdf',
                'metadata': {'title': 'Spec Manual', 'authors': ['Ada'], 'book_type': 'pdf'},
              },
              {
                'job_id': 'j-2',
                'status': 'staged',
                'filename': 'novel.epub',
                'metadata': {'title': 'Novel', 'authors': ['Ursula'], 'book_type': 'epub'},
              },
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/upload/jobs') {
        return http.Response(jsonEncode({'jobs': []}), 200);
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(
      _wrapApp(storage: storage, client: mock, child: const UploadsScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Approve All Ready (2)'), findsOneWidget);
    expect(find.text('PDF'), findsWidgets);
  });

  testWidgets('UtilitiesScreen shows file paths/sizes and confirms before merging', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var mergeCalls = 0;
    final storage = await _makeStorage();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/utilities/duplicates') {
        return http.Response(
          jsonEncode({
            'total_groups': 1,
            'total_duplicate_books': 2,
            'groups': [
              {
                'id': 'g-1',
                'match_reason': 'Same title & author',
                'confidence': 0.95,
                'books': [
                  {
                    'id': 'b-1',
                    'title': 'Dune',
                    'authors': [{'id': 'a-1', 'name': 'Frank Herbert'}],
                    'files': [
                      {
                        'id': 'f-1',
                        'book_id': 'b-1',
                        'file_type': 'epub',
                        'file_path': '/library/Herbert/Dune-v1.epub',
                        'file_size_bytes': 2097152,
                      },
                    ],
                  },
                  {
                    'id': 'b-2',
                    'title': 'Dune',
                    'authors': [{'id': 'a-1', 'name': 'Frank Herbert'}],
                    'files': [
                      {
                        'id': 'f-2',
                        'book_id': 'b-2',
                        'file_type': 'epub',
                        'file_path': '/library/Herbert/Dune-dup.epub',
                        'file_size_bytes': 1048576,
                      },
                    ],
                  },
                ],
              },
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/utilities/merge-books') {
        mergeCalls++;
        return http.Response('{}', 200);
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(
      _wrapApp(storage: storage, client: mock, child: const UtilitiesScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Scan for Duplicates').first);
    await tester.pumpAndSettle();

    expect(find.textContaining('/library/Herbert/Dune-dup.epub'), findsOneWidget);
    await tester.tap(find.text('Merge Group'));
    await tester.pumpAndSettle();

    // Must open confirmation dialog before making the destructive POST.
    expect(mergeCalls, 0);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('SettingsScreen creates one-time MCP token and requires confirmation to revoke', (tester) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var deleteCalls = 0;
    final storage = await _makeStorage();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/plugins') {
        return http.Response(jsonEncode({'plugins': []}), 200);
      }
      if (req.url.path == '/api/v1/auth/tokens' && req.method == 'GET') {
        return http.Response(
          jsonEncode({
            'tokens': [
              {'id': 't-old', 'name': 'Old Laptop', 'token_prefix': 'shelfd_old'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/auth/tokens' && req.method == 'POST') {
        return http.Response(
          jsonEncode({
            'token': 'shelfd_one_time_secret_12345',
            'token_info': {
              'id': 't-new',
              'name': 'Claude Desktop',
              'token_prefix': 'shelfd_one',
            },
          }),
          201,
        );
      }
      if (req.url.path == '/api/v1/auth/tokens/t-old' && req.method == 'DELETE') {
        deleteCalls++;
        return http.Response('{}', 200);
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(
      _wrapApp(storage: storage, client: mock, child: const SettingsScreen()),
    );
    await tester.pumpAndSettle();

    final createBtn = find.text('Create API Token');
    await tester.ensureVisible(createBtn);
    await tester.tap(createBtn);
    await tester.pumpAndSettle();

    final nameField = find.byType(TextField).last;
    await tester.enterText(nameField, 'Claude Desktop');
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();

    expect(find.textContaining('shelfd_one_time_secret_12345'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    final revokeBtn = find.text('Revoke').first;
    await tester.ensureVisible(revokeBtn);
    await tester.tap(revokeBtn);
    await tester.pumpAndSettle();
    expect(deleteCalls, 0);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('chip primitives invalidate dry-layout cache and prevent fade clipping when dynamic fonts load', (tester) async {
    GoogleFonts.config.allowRuntimeFetching = false;
    addTearDown(() => GoogleFonts.config.allowRuntimeFetching = true);

    final familiesToLoad = <String>{
      ShelfdTypography.sans(13, weight: FontWeight.w600).fontFamily!,
      ShelfdTypography.sans(13, weight: FontWeight.w500).fontFamily!,
      ShelfdTypography.sans(12, weight: FontWeight.w600).fontFamily!,
      ShelfdTypography.sans(12, weight: FontWeight.w500).fontFamily!,
    };

    final narrowBytes = _loadBundledFontBytes('Roboto-Thin.ttf');
    final mediumBytes = _loadBundledFontBytes('Roboto-Medium.ttf');
    final boldBytes = _loadBundledFontBytes('Roboto-Bold.ttf');

    await tester.runAsync(() async {
      for (final family in familiesToLoad) {
        final loader = FontLoader(family)..addFont(Future.value(narrowBytes));
        await loader.load();
      }
    });

    const pillLabels = [
      'All Books',
      'Unread',
      'Series',
      'Authors',
      'Genres',
      'Topics',
    ];
    const allLabels = [
      ...pillLabels,
      'Earthsea Cycle',
      'Science Fiction',
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildShelfdTheme(ReadingPaletteMode.bone),
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FilterPillsRow<String>(
                options: [
                  for (final label in pillLabels)
                    FilterPillOption(value: label, label: label),
                ],
                selected: pillLabels.first,
                onSelected: (_) {},
              ),
              ShelfdFilterChip(
                label: 'Earthsea Cycle',
                selected: true,
                onSelected: (_) {},
              ),
              ShelfdActionChip(
                label: 'Science Fiction',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final initialWidths = <String, double>{};
    for (final label in allLabels) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(
        paragraph.debugHasOverflowShader,
        isFalse,
        reason: 'Initial fallback render for "$label" should not overflow.',
      );
      initialWidths[label] = paragraph.size.width;
    }
    expect(
      initialWidths['All Books']!,
      lessThan(60.0),
      reason: 'Expected Roboto-Thin to render before frame 0 instead of Ahem.',
    );

    await tester.runAsync(() async {
      for (final family in familiesToLoad) {
        final loader = FontLoader(family)
          ..addFont(Future.value(mediumBytes))
          ..addFont(Future.value(boldBytes));
        await loader.load();
      }
    });
    await tester.pumpAndSettle();

    for (final label in allLabels) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(
        paragraph.debugHasOverflowShader,
        isFalse,
        reason: 'Loaded font render for "$label" clipped with overflow fade shader.',
      );
      expect(
        paragraph.size.width,
        greaterThan(initialWidths[label]!),
        reason: 'Loaded font render for "$label" kept stale narrow fallback width.',
      );
    }
  });

  testWidgets(
      'ReaderShell gates fixed-layout HtmlPageFrame on cookie readiness, preserves slot State on page turns, and retries errors',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = await _makeStorage();
    final seedCompleter = Completer<void>();
    var mintCount = 0;

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/books/b-fxl') {
        return http.Response(
          jsonEncode({
            'id': 'b-fxl',
            'title': 'Fixed Layout Test',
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
        mintCount++;
        return http.Response(
          jsonEncode({
            'token': 'jwt-$mintCount',
            'expires_at': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-fxl-err') {
        return http.Response(
          jsonEncode({
            'id': 'b-fxl-err',
            'title': 'Fixed Layout Retry',
            'layout': 'pre-paginated',
            'spine': [
              {'id': 'p1', 'book_id': 'b-fxl-err', 'chapter_index': 1, 'title': 'Page 1'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/v1/books/b-fxl-err/media-token') {
        mintCount++;
        return http.Response(
          jsonEncode({
            'token': 'jwt-err-$mintCount',
            'expires_at': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String(),
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStorageProvider.overrideWithValue(storage),
          enableLiveSseProvider.overrideWithValue(false),
          requiresNativeMediaCookieProvider.overrideWithValue(true),
          seedHtmlAuthCookieProvider.overrideWithValue(({
            required serverBaseUrl,
            required mediaJwt,
          }) async {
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
        child: MaterialApp(
          theme: buildShelfdTheme(ReadingPaletteMode.bone),
          home: const ReaderShell(bookId: 'b-fxl'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(HtmlPageFrame), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    seedCompleter.complete();
    await tester.pumpAndSettle();

    final frameFinder = find.byType(HtmlPageFrame);
    expect(frameFinder, findsOneWidget);
    expect(
      tester.widget<HtmlPageFrame>(frameFinder).url,
      endsWith('/api/v1/books/b-fxl/chapters/1/html?fit=scale'),
    );
    final initialFrameState = tester.state(frameFinder);

    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<HtmlPageFrame>(frameFinder).url,
      endsWith('/api/v1/books/b-fxl/chapters/2/html?fit=scale'),
    );
    expect(identical(tester.state(frameFinder), initialFrameState), isTrue);

    await tester.tap(find.byTooltip('Previous page'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<HtmlPageFrame>(frameFinder).url,
      endsWith('/api/v1/books/b-fxl/chapters/1/html?fit=scale'),
    );
    expect(identical(tester.state(frameFinder), initialFrameState), isTrue);

    // Phase B: failed cookie seeding displays Retry and recovers on tap.
    var failSeed = true;
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('retry-scope'),
        overrides: [
          appStorageProvider.overrideWithValue(storage),
          enableLiveSseProvider.overrideWithValue(false),
          requiresNativeMediaCookieProvider.overrideWithValue(true),
          seedHtmlAuthCookieProvider.overrideWithValue(({
            required serverBaseUrl,
            required mediaJwt,
          }) async {
            if (failSeed) throw StateError('cookie denied');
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
        child: MaterialApp(
          theme: buildShelfdTheme(ReadingPaletteMode.bone),
          home: const ReaderShell(bookId: 'b-fxl-err'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(HtmlPageFrame), findsNothing);
    expect(find.text('Unable to Authorize Book Pages'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    failSeed = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.byType(HtmlPageFrame), findsOneWidget);
  });
}

ByteData _loadBundledFontBytes(String fileName) {
  final cwd = Directory.current;
  final direct = File('${cwd.path}${Platform.pathSeparator}fonts${Platform.pathSeparator}$fileName');
  final file = direct.existsSync()
      ? direct
      : File('${cwd.path}${Platform.pathSeparator}apps${Platform.pathSeparator}app${Platform.pathSeparator}fonts${Platform.pathSeparator}$fileName');
  final bytes = file.readAsBytesSync();
  return ByteData.sublistView(bytes);
}
