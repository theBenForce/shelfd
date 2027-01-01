import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/domain/book.dart';
import 'package:shelf/domain/catalog.dart';
import 'package:shelf/domain/reader.dart';

void main() {
  group('Book', () {
    test('does not invent fake files and resolves reader modes accurately', () {
      final epubBook = Book.fromJson({
        'id': 'b-1',
        'title': 'Dune',
        'layout': 'reflowable',
        'book_type': 'ebook',
      });
      expect(epubBook.files, isEmpty);
      expect(epubBook.resolveReaderMode(), ReaderMode.reflowableEpub);

      final fixedBook = Book.fromJson({
        'id': 'b-2',
        'title': 'Picture Book',
        'layout': 'pre-paginated',
        'book_type': 'ebook',
      });
      expect(fixedBook.resolveReaderMode(), ReaderMode.fixedLayoutEpub);

      final pdfBook = Book.fromJson({
        'id': 'b-3',
        'title': 'Spec Manual',
        'layout': 'pdf',
        'book_type': 'ebook',
        'files': [
          {
            'id': 'f-1',
            'book_id': 'b-3',
            'file_type': 'pdf',
            'file_path': '/lib/spec.pdf',
          },
        ],
      });
      expect(pdfBook.resolveReaderMode(), ReaderMode.pdf);
      expect(pdfBook.hasPdf, isTrue);
      expect(pdfBook.hasReadableEpub, isFalse);

      final hybrid = Book.fromJson({
        'id': 'b-4',
        'title': 'Hybrid',
        'layout': 'reflowable',
        'book_type': 'ebook',
        'files': [
          {'id': 'fe', 'book_id': 'b-4', 'file_type': 'epub', 'file_path': 'h.epub'},
          {'id': 'fp', 'book_id': 'b-4', 'file_type': 'pdf', 'file_path': 'h.pdf'},
        ],
      });
      expect(hybrid.resolveReaderMode(), ReaderMode.reflowableEpub);
      expect(hybrid.resolveReaderMode(formatParam: 'pdf'), ReaderMode.pdf);
    });
  });

  group('ReadalongManifest', () {
    test('binary searches segmentAt and rounds seek duration upward with ceil', () {
      const manifest = ReadalongManifest(
        bookId: 'b-ra',
        hasReadalong: true,
        segments: [
          ReadalongSegment(
            chapterIndex: 1,
            clipBegin: 0,
            clipEnd: 2.0012,
            globalBegin: 0,
            globalEnd: 2.0012,
            text: 'First',
          ),
          ReadalongSegment(
            chapterIndex: 1,
            clipBegin: 2.0012,
            clipEnd: 5.5,
            globalBegin: 2.0012,
            globalEnd: 5.5,
            text: 'Second',
          ),
        ],
      );

      expect(manifest.segmentAt(0.5)?.text, 'First');
      expect(manifest.segmentAt(2.5)?.text, 'Second');
      expect(manifest.segmentAt(9.0), isNull);

      final seekTarget = ReadalongManifest.segmentSeekDuration(manifest.segments[1]);
      expect(seekTarget.inMilliseconds, 2002);
    });
  });

  group('buildFixedSpreads & rotation anchor', () {
    test('preserves anchor page across single and two-page spread toggles', () {
      const spine = [
        SpineItem(id: 'p1', bookId: 'b', chapterIndex: 1, title: 'Page 1'),
        SpineItem(id: 'p2', bookId: 'b', chapterIndex: 2, title: 'Page 2'),
        SpineItem(id: 'p3', bookId: 'b', chapterIndex: 3, title: 'Page 3'),
        SpineItem(
          id: 'p4',
          bookId: 'b',
          chapterIndex: 4,
          title: 'Gatefold',
          pageWidth: 1600,
          pageHeight: 1000,
        ),
        SpineItem(id: 'p5', bookId: 'b', chapterIndex: 5, title: 'Page 5'),
      ];

      final twoPage = buildFixedSpreads(spine, allowTwoPage: true);
      expect(twoPage, hasLength(4)); // [p1], [p2,p3], [p4 gatefold], [p5]
      expect(twoPage[1].isSingle, isFalse);
      expect(twoPage[2].isGatefold, isTrue);

      final anchor = spine[2]; // Page 3
      final single = buildFixedSpreads(spine, allowTwoPage: false);
      final singleIdx = findSpreadIndexForAnchor(single, anchor, spine: spine);
      expect(singleIdx, 2);

      final backToTwo = findSpreadIndexForAnchor(twoPage, anchor, spine: spine);
      expect(backToTwo, 1);
    });
  });

  group('ParsedLibraryQuery & groupBooksIntoStacks', () {
    test('parses faceted prefixes and groups series stacks', () {
      final q = ParsedLibraryQuery.parse('author:"Frank Herbert" genre:Sci-Fi desert');
      expect(q.authorQuery, 'Frank Herbert');
      expect(q.genreQuery, 'Sci-Fi');
      expect(q.titleQuery, 'desert');

      const s = Series(id: 's1', name: 'Dune Chronicles');
      const b1 = Book(
        id: 'b1',
        title: 'Dune',
        synopsis: 'A desert planet saga.',
        series: s,
        seriesSequence: 1,
        authors: [Author(id: 'a1', name: 'Frank Herbert')],
        genres: [Genre(id: 'g1', name: 'Sci-Fi')],
      );
      const b2 = Book(
        id: 'b2',
        title: 'Dune Messiah',
        series: s,
        seriesSequence: 2,
        authors: [Author(id: 'a1', name: 'Frank Herbert')],
      );
      const b3 = Book(id: 'b3', title: 'Standalone');

      expect(q.matchesBook(b1), isTrue);
      final items = groupBooksIntoStacks([b2, b3, b1]);
      expect(items, hasLength(2));
      final stack = items.whereType<SeriesStackGridItem>().single;
      expect(stack.series.id, 's1');
      expect(stack.books.length, 2);
      expect(stack.books.first.id, 'b1');
    });
  });
}
