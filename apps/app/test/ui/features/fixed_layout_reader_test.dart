import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/models/book.dart';
import 'package:shelf/ui/features/reader/fixed_layout_reader.dart';
import 'package:shelf/ui/state/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Book testFixedBook;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    testFixedBook = const Book(
      id: 'coco-book-1',
      title: 'Coco Read-Along Storybook',
      layout: 'pre-paginated',
      spine: [
        SpineItem(
          id: 'p1',
          bookId: 'coco-book-1',
          chapterIndex: 1,
          title: 'Cover',
          pageWidth: 999,
          pageHeight: 999,
          pageSpread: 'right',
        ),
        SpineItem(
          id: 'p2',
          bookId: 'coco-book-1',
          chapterIndex: 2,
          title: 'Narrator & Cast',
          pageWidth: 999,
          pageHeight: 999,
          pageSpread: 'left',
        ),
        SpineItem(
          id: 'p3',
          bookId: 'coco-book-1',
          chapterIndex: 3,
          title: 'Title Page',
          pageWidth: 999,
          pageHeight: 999,
          pageSpread: 'right',
        ),
        SpineItem(
          id: 'p4',
          bookId: 'coco-book-1',
          chapterIndex: 4,
          title: 'Wide Gatefold Art',
          pageWidth: 2000,
          pageHeight: 1000,
          pageSpread: 'center',
        ),
        SpineItem(
          id: 'p5',
          bookId: 'coco-book-1',
          chapterIndex: 5,
          title: 'Page 5',
          pageWidth: 999,
          pageHeight: 999,
          pageSpread: 'left',
        ),
        SpineItem(
          id: 'p6',
          bookId: 'coco-book-1',
          chapterIndex: 6,
          title: 'Page 6',
          pageWidth: 999,
          pageHeight: 999,
          pageSpread: 'right',
        ),
      ],
    );
  });

  test('Book isFixedLayout evaluates true for pre-paginated books', () {
    expect(testFixedBook.isFixedLayout, isTrue);
    const reflowBook = Book(id: 'r1', title: 'Reflow Book', layout: 'reflowable');
    expect(reflowBook.isFixedLayout, isFalse);
  });

  testWidgets('FixedLayoutReader renders cover as single page on desktop', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: FixedLayoutReader(book: testFixedBook),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Coco Read-Along Storybook'), findsOneWidget);
    // On first spread (Cover), it shows Page 1 of 6
    expect(find.text('Page 1 of 6'), findsWidgets);

    // Verify paper canvas container has white background
    final whiteContainer = find.byWidgetPredicate(
      (w) => w is Container && (w.decoration as BoxDecoration?)?.color == Colors.white,
    );
    expect(whiteContainer, findsWidgets);
  });

  testWidgets('FixedLayoutReader navigates to facing spread (Pages 2-3) on right-zone tap without edge arrows', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: FixedLayoutReader(book: testFixedBook),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Floating edge arrow buttons are removed
    expect(find.byTooltip('Next Page'), findsNothing);
    expect(find.byTooltip('Previous Page'), findsNothing);

    // Tap right-side tap zone to advance
    await tester.tapAt(const Offset(1100, 400));
    await tester.pumpAndSettle();

    // Facing two pages are paired: Pages 2–3
    expect(find.text('Pages 2–3 of 6'), findsOneWidget);

    // Tap left-side tap zone to go back to cover
    await tester.tapAt(const Offset(100, 400));
    await tester.pumpAndSettle();

    expect(find.text('Page 1 of 6'), findsWidgets);
  });

  testWidgets('FixedLayoutReader in portrait mode renders single page and navigates by tap/swipe', (tester) async {
    // Narrow portrait screen
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: FixedLayoutReader(book: testFixedBook),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initial page: Page 1
    expect(find.text('Page 1 of 6'), findsWidgets);
    expect(find.byTooltip('Next Page'), findsNothing);

    // Tap right-side tap zone to advance 1 page
    await tester.tapAt(const Offset(360, 400));
    await tester.pumpAndSettle();

    // In portrait mode, it advances 1 page at a time (Page 2, not Pages 2-3)
    expect(find.text('Page 2 of 6'), findsWidgets);

    // Swipe left to advance to Page 3
    await tester.fling(
      find.byKey(const Key('fixed-layout-stage-gesture')),
      const Offset(-200, 0),
      800,
    );
    await tester.pumpAndSettle();
    expect(find.text('Page 3 of 6'), findsWidgets);

    // Swipe right to return to Page 2
    await tester.fling(
      find.byKey(const Key('fixed-layout-stage-gesture')),
      const Offset(200, 0),
      800,
    );
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 6'), findsWidgets);
  });

  testWidgets('FixedLayoutReader TOC drawer lists all pages and jumps to selection', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: FixedLayoutReader(book: testFixedBook),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open TOC
    final tocBtn = find.byTooltip('Table of Contents');
    expect(tocBtn, findsOneWidget);
    await tester.tap(tocBtn);
    await tester.pumpAndSettle();

    expect(find.text('Table of Contents'), findsOneWidget);
    expect(find.text('Narrator & Cast'), findsOneWidget);
    expect(find.text('Wide Gatefold Art'), findsOneWidget);
    expect(find.text('Page 5'), findsNothing);

    // Tap Wide Gatefold Art
    await tester.tap(find.text('Wide Gatefold Art'));
    await tester.pumpAndSettle();

    // Now on gatefold spread (Page 4)
    expect(find.text('Page 4 of 6'), findsWidgets);
  });

  testWidgets(
      'FixedLayoutReader mobile portrait Read-Along keeps Page 1 of 28 on one line and scales page container',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final mobileReadalongBook = Book(
      id: 'spidey-28',
      title: 'Spidey and His Amazing Friends',
      layout: 'pre-paginated',
      hasReadalong: true,
      durationSeconds: 180.0,
      spine: List.generate(
        28,
        (idx) => SpineItem(
          id: 'spidey-p${idx + 1}',
          bookId: 'spidey-28',
          chapterIndex: idx + 1,
          title: 'Page ${idx + 1}',
          pageWidth: 1024,
          pageHeight: 1024,
        ),
      ),
    );

    const manifest = ReadalongManifest(
      bookId: 'spidey-28',
      hasReadalong: true,
      hasMediaOverlays: true,
      durationSeconds: 180.0,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: FixedLayoutReader(
            book: mobileReadalongBook,
            initialReadalongManifest: manifest,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final pageLabel = find.text('Page 1 of 28');
    expect(pageLabel, findsOneWidget);
    final labelSize = tester.getSize(pageLabel);
    expect(labelSize.height, lessThanOrEqualTo(24.0));
    expect(labelSize.width, greaterThanOrEqualTo(65.0));

    final titleSize = tester.getSize(find.text('Spidey and His Amazing Friends'));
    expect(titleSize.width, greaterThanOrEqualTo(120.0));

    expect(find.byKey(const Key('readalong-play-pause-button')), findsOneWidget);
    expect(find.byKey(const Key('readalong-autoturn-toggle')), findsOneWidget);
    expect(find.byKey(const Key('readalong-cast-button')), findsOneWidget);
    expect(find.byKey(const Key('switch_to_audiobook_button')), findsOneWidget);

    final frameFinder = find.byKey(const Key('html-frame-fixed_spidey-28_1'));
    expect(frameFinder, findsOneWidget);
    final fittedBoxFinder = find.ancestor(
      of: frameFinder,
      matching: find.byType(FittedBox),
    );
    expect(fittedBoxFinder, findsOneWidget);
    final frameNaturalSize = tester.getSize(frameFinder);
    expect(frameNaturalSize.width, closeTo(1024.0, 0.5));
    expect(frameNaturalSize.height, closeTo(1024.0, 0.5));
    final renderedRect = tester.getRect(frameFinder);
    expect(renderedRect.width, closeTo(374.0, 0.5));
    expect(renderedRect.height, closeTo(374.0, 0.5));
  });

  testWidgets(
      'FixedLayoutReader landscape spread fills full screen without white border letterboxing even with system padding',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 459);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(1024, 459),
              padding: EdgeInsets.only(top: 28, bottom: 24),
            ),
            child: FixedLayoutReader(book: testFixedBook),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Advance to two-page spread (Pages 2-3) via swipe left
    await tester.fling(
      find.byKey(const Key('fixed-layout-stage-gesture')),
      const Offset(-250, 0),
      900,
    );
    await tester.pumpAndSettle();

    expect(find.text('Pages 2–3 of 6'), findsOneWidget);
    expect(find.byTooltip('Next Page'), findsNothing);
    expect(find.byTooltip('Previous Page'), findsNothing);

    // Tap center to hide controls
    await tester.tapAt(const Offset(512, 230));
    await tester.pumpAndSettle();

    final leftFrame = find.byKey(const Key('html-frame-fixed_coco-book-1_2'));
    final rightFrame = find.byKey(const Key('html-frame-fixed_coco-book-1_3'));
    expect(leftFrame, findsOneWidget);
    expect(rightFrame, findsOneWidget);

    // Each 999x999 square page must fill full height (459) with exact 1:1 aspect ratio
    // and zero horizontal white-border squish.
    final leftRect = tester.getRect(leftFrame);
    final rightRect = tester.getRect(rightFrame);
    expect(leftRect.height, closeTo(459.0, 1.0));
    expect(leftRect.width, closeTo(459.0, 1.0));
    expect(rightRect.height, closeTo(459.0, 1.0));
    expect(rightRect.width, closeTo(459.0, 1.0));

    // Left container around leftFrame must also match exact 459x459 (no white border)
    final leftContainer = find.ancestor(
      of: leftFrame,
      matching: find.byWidgetPredicate(
        (w) => w is Container && (w.decoration as BoxDecoration?)?.color == Colors.white,
      ),
    );
    expect(leftContainer, findsOneWidget);
    final leftContainerRect = tester.getRect(leftContainer);
    expect(leftContainerRect.width, closeTo(leftRect.width, 0.5));
    expect(leftContainerRect.height, closeTo(leftRect.height, 0.5));

    // Facing pages must meet flush with no center spine divider between them
    expect(rightRect.left, closeTo(leftRect.right, 0.1));
    final gradientDivider = find.byWidgetPredicate(
      (w) => w is Container && (w.decoration as BoxDecoration?)?.gradient != null,
    );
    expect(gradientDivider, findsNothing);
  });
}
