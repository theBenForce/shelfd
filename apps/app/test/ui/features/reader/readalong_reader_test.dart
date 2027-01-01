import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/models/author.dart';
import 'package:shelf/data/models/book.dart';
import 'package:shelf/data/models/chapter.dart';
import 'package:shelf/data/models/highlight.dart';
import 'package:shelf/data/services/api_service.dart';
import 'package:shelf/platform/wake_lock.dart';
import 'package:shelf/ui/core/theme.dart';
import 'package:shelf/ui/features/audiobook/audiobook_player_view.dart';
import 'package:shelf/ui/features/audiobook/widgets/mini_player_bar.dart';
import 'package:shelf/ui/features/reader/fixed_layout_reader.dart';
import 'package:shelf/ui/features/reader/html_view.dart';
import 'package:shelf/ui/features/reader/reader_markdown.dart';
import 'package:shelf/ui/features/reader/reader_view.dart';
import 'package:shelf/ui/state/providers.dart';

class _RecordingWakeLock implements ScreenWakeLock {
  final List<bool> calls = <bool>[];
  bool isEnabled = false;

  @override
  Future<void> setEnabled(bool enabled) async {
    calls.add(enabled);
    isEnabled = enabled;
  }
}

class _StubBookDetailNotifier extends BookDetailNotifier {
  final Book mockBook;
  _StubBookDetailNotifier(this.mockBook) : super(mockBook.id);

  @override
  BookDetailState build() => BookDetailState(book: mockBook, isLoading: false);

  @override
  Future<void> loadBook() async {}
}

class _MockReadalongApiService extends ApiService {
  _MockReadalongApiService(this.manifest, {this.initialProgress})
      : super(baseUrl: 'http://localhost:8080');

  final ReadalongManifest manifest;
  AudiobookProgress? initialProgress;
  AudiobookProgress? lastSavedProgress;

  @override
  Future<ReadalongManifest> getBookReadalong(String id) async => manifest;

  @override
  Future<List<AudioChapter>> getAudioChapters(String bookId) async => const [];

  @override
  Future<AudiobookProgress> getAudiobookProgress(String bookId) async =>
      initialProgress ??
      AudiobookProgress(bookId: bookId, positionSeconds: 0.0, speed: 1.0);

  @override
  Future<AudiobookProgress> saveAudiobookProgress(
    String bookId, {
    required double positionSeconds,
    double speed = 1.0,
    bool isCompleted = false,
  }) async {
    final saved = AudiobookProgress(
      bookId: bookId,
      positionSeconds: positionSeconds,
      speed: speed,
      isCompleted: isCompleted,
    );
    initialProgress = saved;
    lastSavedProgress = saved;
    return saved;
  }

  @override
  String getAudioStreamUrl(String bookId) =>
      'http://localhost:8080/api/v1/audiobooks/$bookId/stream';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetHtmlFrameHighlightsForTest();
  });

  group('ReadalongManifest & Book read-along model', () {
    test('parses has_readalong and SMIL segments accurately', () {
      final book = Book.fromJson({
        'id': 'book-1',
        'title': 'Four Silly Skeletons',
        'book_type': 'ebook',
        'has_readalong': true,
        'duration_seconds': 9.0,
        'authors': [
          {'id': 'a1', 'name': 'Mark Sperring & Sue Hendra'},
        ],
      });

      expect(book.isAudiobook, isFalse);
      expect(book.hasReadalong, isTrue);
      expect(book.canReadAlong, isTrue);
      expect(book.durationSeconds, 9.0);

      final manifest = ReadalongManifest.fromJson({
        'book_id': 'book-1',
        'has_readalong': true,
        'has_media_overlays': true,
        'active_class': '-epub-media-overlay-active',
        'playback_active_class': '-epub-media-overlay-playing',
        'duration_seconds': 9.0,
        'segments': [
          {
            'chapter_index': 1,
            'fragment_id': 'w1',
            'text': 'Four silly skeletons',
            'clip_begin': 0.0,
            'clip_end': 4.0,
            'global_begin': 0.0,
            'global_end': 4.0,
          },
          {
            'chapter_index': 2,
            'fragment_id': 'w2',
            'text': 'dancing in the night!',
            'clip_begin': 0.0,
            'clip_end': 5.0,
            'global_begin': 4.0,
            'global_end': 9.0,
          },
        ],
      });

      expect(manifest.segmentAt(1.5)?.fragmentId, 'w1');
      expect(manifest.segmentAt(1.5)?.text, 'Four silly skeletons');
      expect(manifest.segmentAt(5.2)?.fragmentId, 'w2');
      expect(manifest.segmentAt(5.2)?.chapterIndex, 2);
    });
  });

  group('FixedLayoutReader Read-Along playback, highlighting, and page turning', () {
    testWidgets('plays audio, highlights spoken phrases without subtitle bubble, and turns pages automatically',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final manifest = ReadalongManifest(
        bookId: 'b-skeletons',
        hasReadalong: true,
        hasMediaOverlays: true,
        durationSeconds: 9.0,
        segments: const [
          ReadalongSegment(
            chapterIndex: 1,
            chapterHref: 'OEBPS/xhtml/page01.xhtml',
            fragmentId: 'w1',
            text: 'Four silly skeletons',
            clipBegin: 0.0,
            clipEnd: 4.0,
            globalBegin: 0.0,
            globalEnd: 4.0,
          ),
          ReadalongSegment(
            chapterIndex: 2,
            chapterHref: 'OEBPS/xhtml/page02.xhtml',
            fragmentId: 'w2',
            text: 'dancing in the night!',
            clipBegin: 0.0,
            clipEnd: 5.0,
            globalBegin: 4.0,
            globalEnd: 9.0,
          ),
        ],
      );

      final book = Book(
        id: 'b-skeletons',
        title: 'Four Silly Skeletons',
        layout: 'pre-paginated',
        bookType: 'ebook',
        hasReadalong: true,
        durationSeconds: 9.0,
        authors: const [Author(id: 'a1', name: 'Mark Sperring & Sue Hendra')],
        spine: const [
          SpineItem(
            id: 'ch1',
            bookId: 'b-skeletons',
            chapterIndex: 1,
            title: 'Page 1',
            href: 'OEBPS/xhtml/page01.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
          SpineItem(
            id: 'ch2',
            bookId: 'b-skeletons',
            chapterIndex: 2,
            title: 'Page 2',
            href: 'OEBPS/xhtml/page02.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
        ],
      );

      final engine = SimulatedAudioPlayerEngine(
        initialDuration: const Duration(seconds: 9),
      );
      final api = _MockReadalongApiService(manifest);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
          child: MaterialApp(
            home: FixedLayoutReader(
              book: book,
              initialReadalongManifest: manifest,
            ),
          ),
        ),
      );
      await tester.pump();

      // Starts on Page 1 of 2
      expect(find.text('Page 1 of 2'), findsOneWidget);
      expect(find.byKey(const Key('readalong-play-pause-button')), findsOneWidget);

      // Tap Play Read-Along
      await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
      await tester.pump();

      // Seek to 1.0s -> Chapter 1 fragment "w1" is highlighted on Page 1 without bottom subtitle bubble
      await engine.seek(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byKey(const Key('readalong-overlay-pill')), findsNothing);
      expect(activeFragmentForViewKey('fixed_b-skeletons_1'), 'w1');
      expect(activeFragmentForViewKey('fixed_b-skeletons_2'), '');
      expect(find.text('Page 1 of 2'), findsOneWidget);

      // Seek to 5.0s -> Advances to Chapter 2 fragment "w2" and auto-turns to Page 2
      await engine.seek(const Duration(seconds: 5));
      await tester.pump();
      expect(find.byKey(const Key('readalong-overlay-pill')), findsNothing);
      expect(activeFragmentForViewKey('fixed_b-skeletons_1'), '');
      expect(activeFragmentForViewKey('fixed_b-skeletons_2'), 'w2');
      expect(find.text('Page 2 of 2'), findsOneWidget);

      await engine.stop();
      await tester.pump();
    });

    testWidgets('scopes word highlights to only the active page on a two-page facing spread',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      // Both Page 2 (left) and Page 3 (right) reuse identical fragment IDs ('w1', 'w9')
      final manifest = ReadalongManifest(
        bookId: 'b-spidey',
        hasReadalong: true,
        hasMediaOverlays: true,
        durationSeconds: 12.0,
        segments: const [
          ReadalongSegment(
            chapterIndex: 2,
            chapterHref: 'OEBPS/xhtml/page02.xhtml',
            fragmentId: 'w9',
            text: 'Junkyard.',
            clipBegin: 0.0,
            clipEnd: 4.0,
            globalBegin: 0.0,
            globalEnd: 4.0,
          ),
          ReadalongSegment(
            chapterIndex: 3,
            chapterHref: 'OEBPS/xhtml/page03.xhtml',
            fragmentId: 'w9',
            text: 'Goblin.',
            clipBegin: 4.0,
            clipEnd: 8.0,
            globalBegin: 4.0,
            globalEnd: 8.0,
          ),
          ReadalongSegment(
            chapterIndex: 4,
            chapterHref: 'OEBPS/xhtml/page04.xhtml',
            fragmentId: 'w1',
            text: 'Spidey!',
            clipBegin: 8.0,
            clipEnd: 12.0,
            globalBegin: 8.0,
            globalEnd: 12.0,
          ),
        ],
      );

      final book = Book(
        id: 'b-spidey',
        title: 'Spidey and His Amazing Friends',
        layout: 'pre-paginated',
        bookType: 'ebook',
        hasReadalong: true,
        durationSeconds: 12.0,
        spine: const [
          SpineItem(
            id: 'p1',
            bookId: 'b-spidey',
            chapterIndex: 1,
            title: 'Cover',
            href: 'OEBPS/xhtml/cover.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
          SpineItem(
            id: 'p2',
            bookId: 'b-spidey',
            chapterIndex: 2,
            title: 'Page 2',
            href: 'OEBPS/xhtml/page02.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
          SpineItem(
            id: 'p3',
            bookId: 'b-spidey',
            chapterIndex: 3,
            title: 'Page 3',
            href: 'OEBPS/xhtml/page03.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
          SpineItem(
            id: 'p4',
            bookId: 'b-spidey',
            chapterIndex: 4,
            title: 'Page 4',
            href: 'OEBPS/xhtml/page04.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
          SpineItem(
            id: 'p5',
            bookId: 'b-spidey',
            chapterIndex: 5,
            title: 'Page 5',
            href: 'OEBPS/xhtml/page05.xhtml',
            pageWidth: 600,
            pageHeight: 800,
          ),
        ],
      );

      final engine = SimulatedAudioPlayerEngine(
        initialDuration: const Duration(seconds: 12),
      );
      final api = _MockReadalongApiService(manifest);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
          child: MaterialApp(
            home: FixedLayoutReader(
              book: book,
              initialChapterIdentifier: 'p2',
              initialReadalongManifest: manifest,
            ),
          ),
        ),
      );
      await tester.pump();

      // Two-page facing spread: Pages 2–3 of 5
      expect(find.text('Pages 2–3 of 5'), findsOneWidget);
      expect(find.byKey(const Key('html-frame-fixed_b-spidey_2')), findsOneWidget);
      expect(find.byKey(const Key('html-frame-fixed_b-spidey_3')), findsOneWidget);

      await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
      await tester.pump();

      // At 2.0s (Page 2): ONLY left page (page 2) highlights 'w9'; right page (page 3) is empty
      await engine.seek(const Duration(seconds: 2));
      await tester.pump();
      expect(find.byKey(const Key('readalong-overlay-pill')), findsNothing);
      expect(activeFragmentForViewKey('fixed_b-spidey_2'), 'w9');
      expect(activeFragmentForViewKey('fixed_b-spidey_3'), '');
      expect(lastReadalongHighlight?.chapterHref, 'OEBPS/xhtml/page02.xhtml');

      // At 5.0s (Page 3): stays on Pages 2–3 spread, clears left page (page 2), highlights ONLY right page (page 3)
      await engine.seek(const Duration(seconds: 5));
      await tester.pump();
      expect(find.text('Pages 2–3 of 5'), findsOneWidget);
      expect(activeFragmentForViewKey('fixed_b-spidey_2'), '');
      expect(activeFragmentForViewKey('fixed_b-spidey_3'), 'w9');
      expect(lastReadalongHighlight?.chapterHref, 'OEBPS/xhtml/page03.xhtml');

      // At 9.0s (Page 4): auto-turns to Pages 4–5 spread and highlights ONLY left page (page 4)
      await engine.seek(const Duration(seconds: 9));
      await tester.pump();
      expect(find.text('Pages 4–5 of 5'), findsOneWidget);
      expect(activeFragmentForViewKey('fixed_b-spidey_4'), 'w1');
      expect(activeFragmentForViewKey('fixed_b-spidey_5'), '');

      await engine.stop();
      await tester.pump();
    });

    testWidgets(
      'toggles seamlessly between Audiobook player, Read-Along reader, and MiniPlayerBar while preserving playback position',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final manifest = ReadalongManifest(
          bookId: 'b-toggle',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 10.0,
          segments: const [
            ReadalongSegment(
              chapterIndex: 1,
              chapterHref: 'OEBPS/xhtml/page01.xhtml',
              fragmentId: 'w1',
              text: 'Page one text',
              clipBegin: 0.0,
              clipEnd: 4.0,
              globalBegin: 0.0,
              globalEnd: 4.0,
            ),
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'w2',
              text: 'Page two text',
              clipBegin: 4.0,
              clipEnd: 10.0,
              globalBegin: 4.0,
              globalEnd: 10.0,
            ),
          ],
        );

        final book = Book(
          id: 'b-toggle',
          title: 'Four Silly Skeletons',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 10.0,
          authors: const [Author(id: 'a1', name: 'Sue Hendra')],
          spine: const [
            SpineItem(
              id: 'ch1',
              bookId: 'b-toggle',
              chapterIndex: 1,
              title: 'Page 1',
              href: 'OEBPS/xhtml/page01.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'ch2',
              bookId: 'b-toggle',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 10),
        );
        final api = _MockReadalongApiService(manifest);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
            bookDetailProvider('b-toggle').overrideWith(() => _StubBookDetailNotifier(book)),
          ],
        );
        addTearDown(() => container.dispose());

        final router = GoRouter(
          initialLocation: '/books',
          routes: [
            GoRoute(
              path: '/books',
              builder: (context, state) => const Scaffold(
                body: Center(child: Text('Library')),
                bottomNavigationBar: MiniPlayerBar(),
              ),
            ),
            GoRoute(
              path: '/books/:bookId/listen',
              builder: (context, state) => AudiobookPlayerView(
                bookId: state.pathParameters['bookId']!,
              ),
            ),
            GoRoute(
              path: '/books/:bookId/read',
              builder: (context, state) => ReaderView(
                bookId: state.pathParameters['bookId']!,
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: AppTheme.buildTheme(ReadingThemeMode.dark),
              routerConfig: router,
            ),
          ),
        );
        await tester.pump();

        // 1. Start playing the readalong book as an audiobook and advance to 5.0s (Page 2)
        router.push('/books/b-toggle/listen');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(AudiobookPlayerView), findsOneWidget);
        expect(find.byKey(const Key('audio_player_mode_toggle')), findsOneWidget);
        expect(find.byKey(const Key('switch_to_readalong_button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('audio_player_play_pause_button')));
        await tester.pump();
        await engine.seek(const Duration(seconds: 5));
        await tester.pump();

        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(container.read(audioPlayerProvider).position, const Duration(seconds: 5));
        expect(container.read(audioPlayerProvider).playbackMode, AudioPlaybackMode.audiobook);

        // 2. Toggle from Audiobook -> Read-Along
        await tester.tap(find.byKey(const Key('switch_to_readalong_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Opens Read-Along directly on Page 2 at 5.0s while keeping playback running
        expect(find.byType(FixedLayoutReader), findsOneWidget);
        expect(find.text('Page 2 of 2'), findsOneWidget);
        expect(find.byKey(const Key('switch_to_audiobook_button')), findsOneWidget);
        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(container.read(audioPlayerProvider).position.inSeconds, greaterThanOrEqualTo(5));
        expect(container.read(audioPlayerProvider).playbackMode, AudioPlaybackMode.readalong);

        // 3. Toggle from Read-Along -> Audiobook
        await tester.tap(find.byKey(const Key('switch_to_audiobook_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(AudiobookPlayerView), findsOneWidget);
        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(container.read(audioPlayerProvider).position.inSeconds, greaterThanOrEqualTo(5));
        expect(container.read(audioPlayerProvider).playbackMode, AudioPlaybackMode.audiobook);

        // 4. Minimize back to Library and verify MiniPlayerBar mode toggle switches to Read-Along
        await tester.tap(find.byKey(const Key('audio_player_back_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Library'), findsOneWidget);
        expect(find.byKey(const Key('mini_player_mode_toggle')), findsOneWidget);

        await tester.tap(find.byKey(const Key('mini_player_mode_toggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(FixedLayoutReader), findsOneWidget);
        expect(container.read(audioPlayerProvider).playbackMode, AudioPlaybackMode.readalong);
        expect(container.read(audioPlayerProvider).position.inSeconds, greaterThanOrEqualTo(5));

        await engine.stop();
        // Stop AudioPlayerNotifier to cancel its _syncTimer (periodic 10s progress sync)
        // which is started by play() but never cancelled when toggling away from player view.
        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );

    testWidgets(
      'queues multi-track read-along audio playlist and holds screen wake lock only while playing',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final manifest = ReadalongManifest.fromJson({
          'book_id': 'b-long',
          'has_readalong': true,
          'has_media_overlays': true,
          'duration_seconds': 15.0,
          'audio_tracks': [
            {
              'audio_src': 'OEBPS/audio/track1.mp3',
              'stream_url': '/api/v1/books/b-long/assets/OEBPS/audio/track1.mp3',
              'global_begin': 0.0,
              'global_end': 6.0,
              'duration_seconds': 6.0,
            },
            {
              'audio_src': 'OEBPS/audio/track2.mp3',
              'stream_url': '/api/v1/books/b-long/assets/OEBPS/audio/track2.mp3',
              'global_begin': 6.0,
              'global_end': 15.0,
              'duration_seconds': 9.0,
            },
          ],
          'segments': [
            {
              'chapter_index': 1,
              'chapter_href': 'OEBPS/xhtml/page01.xhtml',
              'fragment_id': 'p1_w1',
              'text': 'Track one word',
              'audio_src': 'OEBPS/audio/track1.mp3',
              'clip_begin': 0.0,
              'clip_end': 6.0,
              'global_begin': 0.0,
              'global_end': 6.0,
            },
            {
              'chapter_index': 2,
              'chapter_href': 'OEBPS/xhtml/page02.xhtml',
              'fragment_id': 'p2_w1',
              'text': 'Track two word',
              'audio_src': 'OEBPS/audio/track2.mp3',
              'clip_begin': 0.0,
              'clip_end': 9.0,
              'global_begin': 6.0,
              'global_end': 15.0,
            },
          ],
        });

        final book = Book(
          id: 'b-long',
          title: 'Long Multi-Track Storybook',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 15.0,
          spine: const [
            SpineItem(
              id: 'ch1',
              bookId: 'b-long',
              chapterIndex: 1,
              title: 'Page 1',
              href: 'OEBPS/xhtml/page01.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'ch2',
              bookId: 'b-long',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 15),
        );
        final api = _MockReadalongApiService(manifest);
        final wakeLock = _RecordingWakeLock();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              apiServiceProvider.overrideWithValue(api),
              audioPlayerEngineProvider.overrideWithValue(engine),
              screenWakeLockProvider.overrideWithValue(wakeLock),
            ],
            child: MaterialApp(
              home: FixedLayoutReader(
                book: book,
                initialReadalongManifest: manifest,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(wakeLock.isEnabled, isFalse);

        // Start playback -> queues both tracks in engine.lastPlaylist and enables wake lock.
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        expect(engine.lastPlaylist.length, 2);
        expect(
          engine.lastPlaylist[0].url,
          'http://localhost:8080/api/v1/books/b-long/assets/OEBPS/audio/track1.mp3',
        );
        expect(
          engine.lastPlaylist[1].url,
          'http://localhost:8080/api/v1/books/b-long/assets/OEBPS/audio/track2.mp3',
        );
        expect(wakeLock.isEnabled, isTrue);

        // Advance into track 2 -> turns page and highlights p2_w1.
        await engine.seek(const Duration(seconds: 8));
        await tester.pump();
        expect(find.text('Page 2 of 2'), findsOneWidget);
        expect(activeFragmentForViewKey('fixed_b-long_2'), 'p2_w1');

        // Pause -> releases wake lock.
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        expect(wakeLock.isEnabled, isFalse);

        // Resume, then unmount reader -> releases wake lock on dispose.
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        expect(wakeLock.isEnabled, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(wakeLock.isEnabled, isFalse);

        await engine.stop();
      },
    );

    testWidgets(
      'restarts read-along from beginning and returns to first page when play is tapped after finishing',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        const manifest = ReadalongManifest(
          bookId: 'b-finish',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 9.0,
          segments: [
            ReadalongSegment(
              chapterIndex: 1,
              chapterHref: 'OEBPS/xhtml/page01.xhtml',
              fragmentId: 'w1',
              text: 'Page one',
              clipBegin: 0.0,
              clipEnd: 4.0,
              globalBegin: 0.0,
              globalEnd: 4.0,
            ),
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'w2',
              text: 'Page two',
              clipBegin: 0.0,
              clipEnd: 5.0,
              globalBegin: 4.0,
              globalEnd: 9.0,
            ),
          ],
        );

        const book = Book(
          id: 'b-finish',
          title: 'Finish Restart Book',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 9.0,
          spine: [
            SpineItem(
              id: 'ch1',
              bookId: 'b-finish',
              chapterIndex: 1,
              title: 'Page 1',
              href: 'OEBPS/xhtml/page01.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'ch2',
              bookId: 'b-finish',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 9),
        );
        final api = _MockReadalongApiService(manifest);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
        );
        addTearDown(() => container.dispose());

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: FixedLayoutReader(
                book: book,
                initialReadalongManifest: manifest,
              ),
            ),
          ),
        );
        await tester.pump();

        // Start playback, advance near end, and let engine finish
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        await engine.seek(const Duration(milliseconds: 8850));
        await tester.pump();
        expect(find.text('Page 2 of 2'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 300));
        var state = container.read(audioPlayerProvider);
        expect(state.status, AudioPlaybackStatus.completed);
        expect(state.isCompleted, isTrue);
        expect(state.isPlaying, isFalse);

        // Tap Play again -> flips back to Page 1 and restarts from 0:00
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();

        state = container.read(audioPlayerProvider);
        expect(state.isPlaying, isTrue);
        expect(state.isCompleted, isFalse);
        expect(state.position, lessThan(const Duration(seconds: 1)));
        expect(find.text('Page 1 of 2'), findsOneWidget);
        expect(activeFragmentForViewKey('fixed_b-finish_1'), 'w1');

        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );

    testWidgets(
      'restarts read-along from 0:00 when opening book with saved completed progress',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        const manifest = ReadalongManifest(
          bookId: 'b-saved-end',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 9.0,
          segments: [
            ReadalongSegment(
              chapterIndex: 1,
              chapterHref: 'OEBPS/xhtml/page01.xhtml',
              fragmentId: 'w1',
              text: 'Start line',
              clipBegin: 0.0,
              clipEnd: 4.0,
              globalBegin: 0.0,
              globalEnd: 4.0,
            ),
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'w2',
              text: 'End line',
              clipBegin: 0.0,
              clipEnd: 5.0,
              globalBegin: 4.0,
              globalEnd: 9.0,
            ),
          ],
        );

        const book = Book(
          id: 'b-saved-end',
          title: 'Saved End Readalong',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 9.0,
          spine: [
            SpineItem(
              id: 'ch1',
              bookId: 'b-saved-end',
              chapterIndex: 1,
              title: 'Page 1',
              href: 'OEBPS/xhtml/page01.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'ch2',
              bookId: 'b-saved-end',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 9),
        );
        final api = _MockReadalongApiService(
          manifest,
          initialProgress: AudiobookProgress(
            bookId: 'b-saved-end',
            positionSeconds: 9.0,
            speed: 1.0,
            isCompleted: true,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
        );
        addTearDown(() => container.dispose());

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: FixedLayoutReader(
                book: book,
                initialReadalongManifest: manifest,
              ),
            ),
          ),
        );
        await tester.pump();

        // Tap Play on freshly opened completed book -> starts from 0:00, does not finish immediately
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();

        var state = container.read(audioPlayerProvider);
        expect(state.isPlaying, isTrue);
        expect(state.isCompleted, isFalse);
        expect(state.position, lessThan(const Duration(seconds: 1)));
        expect(find.text('Page 1 of 2'), findsOneWidget);
        expect(api.lastSavedProgress?.positionSeconds, 0.0);
        expect(api.lastSavedProgress?.isCompleted, isFalse);

        // Seek near end of completed book and verify play(restartIfAtEnd: false) plays that spot
        await container.read(audioPlayerProvider.notifier).pause();
        await container.read(audioPlayerProvider.notifier).seek(const Duration(milliseconds: 8600));
        await container.read(audioPlayerProvider.notifier).play(restartIfAtEnd: false);
        await tester.pump();

        state = container.read(audioPlayerProvider);
        expect(state.isPlaying, isTrue);
        expect(state.position, greaterThanOrEqualTo(const Duration(milliseconds: 8600)));
        expect(activeFragmentForViewKey('fixed_b-saved-end_2'), 'w2');

        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );

    testWidgets(
      'scrubbing bottom slider forward/backward while playing and paused seeks to target page start without snapping back',
      (tester) async {
        tester.view.physicalSize = const Size(500, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        const manifest = ReadalongManifest(
          bookId: 'b-scrub',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 12.0,
          segments: [
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'p2_w1',
              text: 'Once',
              clipBegin: 0.0,
              clipEnd: 2.0,
              globalBegin: 0.0,
              globalEnd: 2.0,
            ),
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'p2_w2',
              text: 'upon',
              clipBegin: 2.0,
              clipEnd: 4.0,
              globalBegin: 2.0,
              globalEnd: 4.0,
            ),
            ReadalongSegment(
              chapterIndex: 3,
              chapterHref: 'OEBPS/xhtml/page03.xhtml',
              fragmentId: 'p3_w1',
              text: 'Peter',
              clipBegin: 0.0,
              clipEnd: 4.0,
              globalBegin: 4.0,
              globalEnd: 8.0,
            ),
            ReadalongSegment(
              chapterIndex: 4,
              chapterHref: 'OEBPS/xhtml/page04.xhtml',
              fragmentId: 'p4_w1',
              text: 'Garden',
              clipBegin: 0.0,
              clipEnd: 4.0,
              globalBegin: 8.0,
              globalEnd: 12.0,
            ),
          ],
        );

        const book = Book(
          id: 'b-scrub',
          title: 'Scrub Sync Storybook',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 12.0,
          spine: [
            SpineItem(
              id: 'p1',
              bookId: 'b-scrub',
              chapterIndex: 1,
              title: 'Cover',
              href: 'OEBPS/xhtml/cover.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p2',
              bookId: 'b-scrub',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p3',
              bookId: 'b-scrub',
              chapterIndex: 3,
              title: 'Page 3',
              href: 'OEBPS/xhtml/page03.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p4',
              bookId: 'b-scrub',
              chapterIndex: 4,
              title: 'Page 4',
              href: 'OEBPS/xhtml/page04.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final seekHistory = <Duration>[];
        final engine = _RecordingSimulatedAudioEngine(
          initialDuration: const Duration(seconds: 12),
          onSeekRecorded: seekHistory.add,
        );
        final api = _MockReadalongApiService(manifest);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
        );
        addTearDown(() => container.dispose());

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: FixedLayoutReader(
                book: book,
                initialReadalongManifest: manifest,
              ),
            ),
          ),
        );
        await tester.pump();

        // Start playback
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        seekHistory.clear();

        final sliderFinder = find.byKey(const Key('fixed-layout-page-slider'));
        final slider = tester.widget<Slider>(sliderFinder);

        // 1. Simulate dragging across Page 2 -> Page 3 -> Page 4: should only seek on onChangeEnd
        slider.onChangeStart?.call(0.0);
        slider.onChanged?.call(1.0);
        await tester.pump();
        slider.onChanged?.call(2.0);
        await tester.pump();
        slider.onChanged?.call(3.0);
        await tester.pump();
        expect(seekHistory, isEmpty);
        expect(find.text('Page 4 of 4'), findsOneWidget);

        slider.onChangeEnd?.call(3.0);
        await tester.pump();
        await tester.pump();
        expect(seekHistory, [const Duration(seconds: 8)]);
        expect(container.read(audioPlayerProvider).position, const Duration(seconds: 8));
        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(find.text('Page 4 of 4'), findsOneWidget);
        expect(activeFragmentForViewKey('fixed_b-scrub_4'), 'p4_w1');

        // 2. Scrub backward directly via onChanged (keyboard/accessibility) to Page 2
        seekHistory.clear();
        tester.widget<Slider>(sliderFinder).onChanged?.call(1.0);
        await tester.pump();
        await tester.pump();
        expect(seekHistory, [Duration.zero]);
        expect(container.read(audioPlayerProvider).position, Duration.zero);
        expect(find.text('Page 2 of 4'), findsOneWidget);
        expect(activeFragmentForViewKey('fixed_b-scrub_2'), 'p2_w1');

        // 3. Pause and scrub forward to Page 3 -> seeks to 4.0s and stays paused
        await tester.tap(find.byKey(const Key('readalong-play-pause-button')));
        await tester.pump();
        expect(container.read(audioPlayerProvider).isPlaying, isFalse);

        seekHistory.clear();
        final pausedSlider = tester.widget<Slider>(sliderFinder);
        pausedSlider.onChangeStart?.call(1.0);
        pausedSlider.onChanged?.call(2.0);
        pausedSlider.onChangeEnd?.call(2.0);
        await tester.pump();
        await tester.pump();
        expect(seekHistory, [const Duration(seconds: 4)]);
        expect(container.read(audioPlayerProvider).position, const Duration(seconds: 4));
        expect(container.read(audioPlayerProvider).isPlaying, isFalse);
        expect(find.text('Page 3 of 4'), findsOneWidget);
        expect(activeFragmentForViewKey('fixed_b-scrub_3'), 'p3_w1');

        // 4. Scrub to wordless Cover (Page 1) -> rewinds audio to 0:00
        seekHistory.clear();
        final coverSlider = tester.widget<Slider>(sliderFinder);
        coverSlider.onChangeStart?.call(2.0);
        coverSlider.onChanged?.call(0.0);
        coverSlider.onChangeEnd?.call(0.0);
        await tester.pump();
        await tester.pump();
        expect(seekHistory, [Duration.zero]);
        expect(container.read(audioPlayerProvider).position, Duration.zero);
        expect(find.text('Page 1 of 4'), findsOneWidget);

        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );

    testWidgets(
      'tapping words jumps audio accurately with sub-millisecond ceil precision, candidate IDs, and facing-spread scoping',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        const manifest = ReadalongManifest(
          bookId: 'b-wordtap',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 12.0,
          segments: [
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'w2',
              text: 'LeftWord',
              clipBegin: 0.0,
              clipEnd: 2.3454,
              globalBegin: 0.0,
              globalEnd: 2.3454,
            ),
            ReadalongSegment(
              chapterIndex: 2,
              chapterHref: 'OEBPS/xhtml/page02.xhtml',
              fragmentId: 'w9',
              text: 'LeftNine',
              clipBegin: 2.3454,
              clipEnd: 5.0,
              globalBegin: 2.3454,
              globalEnd: 5.0,
            ),
            ReadalongSegment(
              chapterIndex: 3,
              chapterHref: 'OEBPS/xhtml/page03.xhtml',
              fragmentId: 'w9',
              text: 'RightNine',
              clipBegin: 5.0,
              clipEnd: 8.5,
              globalBegin: 5.0,
              globalEnd: 8.5,
            ),
            ReadalongSegment(
              chapterIndex: 4,
              chapterHref: 'OEBPS/xhtml/page04.xhtml',
              fragmentId: 'only_p4',
              text: 'OtherPage',
              clipBegin: 8.5,
              clipEnd: 12.0,
              globalBegin: 8.5,
              globalEnd: 12.0,
            ),
          ],
        );

        const book = Book(
          id: 'b-wordtap',
          title: 'Word Tap Storybook',
          layout: 'pre-paginated',
          bookType: 'ebook',
          hasReadalong: true,
          durationSeconds: 12.0,
          spine: [
            SpineItem(
              id: 'p1',
              bookId: 'b-wordtap',
              chapterIndex: 1,
              title: 'Cover',
              href: 'OEBPS/xhtml/cover.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p2',
              bookId: 'b-wordtap',
              chapterIndex: 2,
              title: 'Page 2',
              href: 'OEBPS/xhtml/page02.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p3',
              bookId: 'b-wordtap',
              chapterIndex: 3,
              title: 'Page 3',
              href: 'OEBPS/xhtml/page03.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
            SpineItem(
              id: 'p4',
              bookId: 'b-wordtap',
              chapterIndex: 4,
              title: 'Page 4',
              href: 'OEBPS/xhtml/page04.xhtml',
              pageWidth: 600,
              pageHeight: 800,
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 12),
        );
        final api = _MockReadalongApiService(manifest);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
          ],
        );
        addTearDown(() => container.dispose());

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: FixedLayoutReader(
                book: book,
                initialChapterIdentifier: 'p2',
                initialReadalongManifest: manifest,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Pages 2–3 of 4'), findsOneWidget);
        expect(container.read(audioPlayerProvider).isPlaying, isFalse);

        // 1. Tap word while idle with nested non-SMIL candidate + sub-millisecond globalBegin 2.3454s
        simulateHtmlFrameReadalongClickForTest(
          'fixed_b-wordtap_2',
          'inner_non_smil',
          relX: 0.5,
          candidateFragmentIds: const ['inner_non_smil', 'w9'],
        );
        await tester.pump();
        await tester.pump();
        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(
          container.read(audioPlayerProvider).position,
          greaterThanOrEqualTo(const Duration(milliseconds: 2346)),
        );
        expect(activeFragmentForViewKey('fixed_b-wordtap_2'), 'w9');
        expect(activeFragmentForViewKey('fixed_b-wordtap_3'), '');

        // 2. Tap duplicate fragment ID 'w9' on RIGHT page -> jumps to Page 3's 'w9' (5.0s), NOT Page 2's 'w9'
        simulateHtmlFrameReadalongClickForTest(
          'fixed_b-wordtap_3',
          'w9',
          relX: 0.5,
          candidateFragmentIds: const ['w9'],
        );
        await tester.pump();
        await tester.pump();
        expect(
          container.read(audioPlayerProvider).position,
          greaterThanOrEqualTo(const Duration(seconds: 5)),
        );
        expect(activeFragmentForViewKey('fixed_b-wordtap_2'), '');
        expect(activeFragmentForViewKey('fixed_b-wordtap_3'), 'w9');

        // 3. Tap non-SMIL / foreign ID on Page 2 -> does NOT jump to Page 4
        final posBefore = container.read(audioPlayerProvider).position;
        simulateHtmlFrameReadalongClickForTest(
          'fixed_b-wordtap_2',
          'only_p4',
          relX: 0.5,
          candidateFragmentIds: const ['only_p4'],
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('Pages 2–3 of 4'), findsOneWidget);
        expect(
          (container.read(audioPlayerProvider).position - posBefore).abs(),
          lessThan(const Duration(milliseconds: 500)),
        );

        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );
  });

  group('Reflowable ReaderView Read-Along word tap & mapping', () {
    test('mapReadalongSegmentsToBlocks handles inline markdown, word boundaries, and repeated words in order', () {
      final blocks = parseReaderBlocks('A *cat* saw a **dog** and the cat ran.');
      const segs = [
        ReadalongSegment(chapterIndex: 1, text: 'A', globalBegin: 0.0, globalEnd: 0.5, clipBegin: 0.0, clipEnd: 0.5),
        ReadalongSegment(chapterIndex: 1, text: 'cat', globalBegin: 0.5, globalEnd: 1.0, clipBegin: 0.5, clipEnd: 1.0),
        ReadalongSegment(chapterIndex: 1, text: 'a', globalBegin: 1.5, globalEnd: 2.0, clipBegin: 1.5, clipEnd: 2.0),
        ReadalongSegment(chapterIndex: 1, text: 'dog', globalBegin: 2.0, globalEnd: 2.5, clipBegin: 2.0, clipEnd: 2.5),
        ReadalongSegment(chapterIndex: 1, text: 'cat', globalBegin: 3.5, globalEnd: 4.0, clipBegin: 3.5, clipEnd: 4.0),
      ];

      final mapped = mapReadalongSegmentsToBlocks(blocks, segs);
      final ranges = mapped[0]!;
      expect(ranges.length, 5);
      final plain = plainTextFromInlineMarkdown(blocks[0].text);
      expect(plain.substring(ranges[0].start, ranges[0].end), 'A');
      expect(plain.substring(ranges[1].start, ranges[1].end), 'cat');
      expect(plain.substring(ranges[2].start, ranges[2].end), 'a');
      expect(plain.substring(ranges[3].start, ranges[3].end), 'dog');
      expect(plain.substring(ranges[4].start, ranges[4].end), 'cat');
      // Repeated 'a' and 'cat' must point to later occurrences than the first ones.
      expect(ranges[2].start, greaterThan(ranges[1].end));
      expect(ranges[4].start, greaterThan(ranges[3].end));
    });

    testWidgets(
      'tapping repeated words in ReaderView jumps audio to each word timestamp while preserving highlight taps',
      (tester) async {
        tester.view.physicalSize = const Size(900, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        const content = 'cat jump cat';
        const chapter = Chapter(
          id: 'ch-reflow-1',
          bookId: 'b-reflow',
          chapterIndex: 1,
          title: 'Chapter 1',
          content: content,
        );
        const manifest = ReadalongManifest(
          bookId: 'b-reflow',
          hasReadalong: true,
          hasMediaOverlays: true,
          durationSeconds: 6.0,
          segments: [
            ReadalongSegment(
              chapterIndex: 1,
              fragmentId: 'w1',
              text: 'cat',
              clipBegin: 0.0,
              clipEnd: 2.0,
              globalBegin: 0.0,
              globalEnd: 2.0,
            ),
            ReadalongSegment(
              chapterIndex: 1,
              fragmentId: 'w2',
              text: 'jump',
              clipBegin: 2.0,
              clipEnd: 4.0,
              globalBegin: 2.0,
              globalEnd: 4.0,
            ),
            ReadalongSegment(
              chapterIndex: 1,
              fragmentId: 'w3',
              text: 'cat',
              clipBegin: 4.0,
              clipEnd: 6.0,
              globalBegin: 4.0,
              globalEnd: 6.0,
            ),
          ],
        );

        final book = Book(
          id: 'b-reflow',
          title: 'Reflow Readalong Book',
          layout: 'reflowable',
          hasReadalong: true,
          durationSeconds: 6.0,
          spine: const [
            SpineItem(
              id: 'ch-reflow-1',
              bookId: 'b-reflow',
              chapterIndex: 1,
              title: 'Chapter 1',
            ),
          ],
          highlights: [
            Highlight(
              id: 'hl-jump',
              bookId: 'b-reflow',
              chapterId: 'ch-reflow-1',
              selectedText: 'jump',
              note: 'Saved note',
              color: 'pink',
              startOffset: 4,
              endOffset: 8,
              startParagraph: 1,
              endParagraph: 1,
              createdAt: DateTime.fromMillisecondsSinceEpoch(0),
            ),
          ],
        );

        final engine = SimulatedAudioPlayerEngine(
          initialDuration: const Duration(seconds: 6),
        );
        final api = _MockReadalongApiService(manifest);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(engine),
            bookDetailProvider('b-reflow').overrideWith(() => _StubBookDetailNotifier(book)),
          ],
        );
        addTearDown(() => container.dispose());

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.buildTheme(ReadingThemeMode.bone),
              home: const ReaderView(
                bookId: 'b-reflow',
                chapterIndex: 1,
                initialChapter: chapter,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textFinder = find.text('cat jump cat');
        expect(textFinder, findsOneWidget);
        final topLeft = tester.getTopLeft(textFinder);
        final size = tester.getSize(textFinder);

        RenderParagraph? findParagraph(RenderObject? root) {
          if (root == null) return null;
          if (root is RenderParagraph) return root;
          RenderParagraph? found;
          root.visitChildren((child) {
            found ??= findParagraph(child);
          });
          return found;
        }

        final paragraph = findParagraph(tester.renderObject(textFinder))!;
        Offset centerOf(int start, int end) => paragraph.localToGlobal(
              paragraph
                  .getBoxesForSelection(
                    TextSelection(baseOffset: start, extentOffset: end),
                  )
                  .first
                  .toRect()
                  .center,
            );

        // Tap empty whitespace past the end of the line -> does NOT start or seek audio
        await tester.tapAt(Offset(topLeft.dx + size.width * 0.85, topLeft.dy + size.height * 0.5));
        await tester.pump(const Duration(milliseconds: 500));
        expect(container.read(audioPlayerProvider).isPlaying, isFalse);
        expect(container.read(audioPlayerProvider).position, Duration.zero);

        // Tap second 'cat' (9..12) -> jumps to 4.0s and starts playing
        await tester.tapAt(centerOf(9, 12));
        await tester.pump();
        await tester.pump();
        expect(container.read(audioPlayerProvider).isPlaying, isTrue);
        expect(
          container.read(audioPlayerProvider).position,
          greaterThanOrEqualTo(const Duration(seconds: 4)),
        );

        // Advance past double-tap window, then tap first 'cat' (0..3) -> rewinds to 0.0s
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tapAt(centerOf(0, 3));
        await tester.pump();
        await tester.pump();
        expect(
          container.read(audioPlayerProvider).position,
          lessThan(const Duration(seconds: 1)),
        );
        expect(find.text('Highlight'), findsNothing);

        // Advance past double-tap window, then tap highlighted word 'jump' (4..8)
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tapAt(centerOf(4, 8));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Highlight'), findsOneWidget);
        expect(find.text('Saved note'), findsOneWidget);
        expect(
          container.read(audioPlayerProvider).position,
          lessThan(const Duration(seconds: 2)),
        );

        await container.read(audioPlayerProvider.notifier).stop();
        await tester.pump();
      },
    );
  });
}

class _RecordingSimulatedAudioEngine extends SimulatedAudioPlayerEngine {
  _RecordingSimulatedAudioEngine({
    super.initialDuration,
    required this.onSeekRecorded,
  });

  final void Function(Duration position) onSeekRecorded;

  @override
  Future<void> seek(Duration position) async {
    onSeekRecorded(position);
    await super.seek(position);
  }
}
