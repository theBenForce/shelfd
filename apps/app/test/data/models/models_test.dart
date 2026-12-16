import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shelf/data/models/audiobook.dart';
import 'package:shelf/data/models/author.dart';
import 'package:shelf/data/models/background_job.dart';
import 'package:shelf/data/models/book.dart';
import 'package:shelf/data/models/book_chat.dart';
import 'package:shelf/data/models/bookmark.dart';
import 'package:shelf/data/models/chapter.dart';
import 'package:shelf/data/models/connect_info.dart';
import 'package:shelf/data/models/genre.dart';
import 'package:shelf/data/models/highlight.dart';
import 'package:shelf/data/models/queue_status.dart';
import 'package:shelf/data/models/reading_progress.dart';
import 'package:shelf/data/models/search_result.dart';
import 'package:shelf/data/models/series.dart';
import 'package:shelf/data/models/synoptic.dart';
import 'package:shelf/data/models/upload_job.dart';
import 'package:shelf/data/models/user.dart';

void main() {
  group('Data Models Serialization Tests', () {
    test('User fromJson & toJson', () {
      final json = {
        'id': 'usr-123',
        'username': 'benforce',
        'role': 'admin',
      };
      final user = User.fromJson(json);
      expect(user.id, 'usr-123');
      expect(user.username, 'benforce');
      expect(user.role, 'admin');
      expect(user.toJson(), json);
    });

    test('ServerConnectInfo fromJson & toJson', () {
      final json = {
        'server_name': 'Shelfd Homelab',
        'version': '0.1.0',
        'base_url': 'http://192.168.1.100:8080',
        'capabilities': ['mcp', 'semantic_search'],
        'default_username': 'admin',
      };
      final info = ServerConnectInfo.fromJson(json);
      expect(info.serverName, 'Shelfd Homelab');
      expect(info.version, '0.1.0');
      expect(info.baseUrl, 'http://192.168.1.100:8080');
      expect(info.defaultUsername, 'admin');
      expect(info.capabilities, contains('mcp'));
      expect(info.capabilities, contains('semantic_search'));
      expect(info.toJson(), json);

      final liveServerJson = {
        'server_name': 'Shelfd',
        'version': '1.31.0',
        'api_base': '/api/v1',
        'mcp_base': '/mcp',
        'default_username': 'admin',
      };
      final liveInfo = ServerConnectInfo.fromJson(liveServerJson);
      expect(liveInfo.serverName, 'Shelfd');
      expect(liveInfo.version, '1.31.0');
      expect(liveInfo.apiBase, '/api/v1');
      expect(liveInfo.mcpBase, '/mcp');
      expect(liveInfo.defaultUsername, 'admin');
    });

    test('Author, Genre, Series fromJson & toJson', () {
      final authorJson = {'id': 'auth-1', 'name': 'Ursula K. Le Guin', 'sort_name': 'Le Guin, Ursula K.'};
      final author = Author.fromJson(authorJson);
      expect(author.id, 'auth-1');
      expect(author.name, 'Ursula K. Le Guin');
      expect(author.sortName, 'Le Guin, Ursula K.');
      expect(author.toJson(), authorJson);

      final genreJson = {'id': 'gen-1', 'name': 'Science Fiction'};
      final genre = Genre.fromJson(genreJson);
      expect(genre.id, 'gen-1');
      expect(genre.name, 'Science Fiction');
      expect(genre.toJson(), genreJson);

      final seriesJson = {'id': 'ser-1', 'name': 'Hainish Cycle', 'book_count': 7};
      final series = Series.fromJson(seriesJson);
      expect(series.id, 'ser-1');
      expect(series.name, 'Hainish Cycle');
      expect(series.bookCount, 7);
      expect(series.toJson(), seriesJson);
    });

    test('Book fromJson with nested authors and series', () {
      final bookJson = {
        'id': 'book-42',
        'title': 'The Left Hand of Darkness',
        'synopsis': 'A classic sci-fi novel about Gethen.',
        'cover_url': '/api/v1/books/book-42/cover',
        'authors': [
          {'id': 'auth-1', 'name': 'Ursula K. Le Guin', 'photo_url': '/api/v1/authors/auth-1/photo'}
        ],
        'genres': [
          {'id': 'gen-1', 'name': 'Sci-Fi'}
        ],
        'series': {'id': 'ser-1', 'name': 'Hainish Cycle', 'cover_book_id': 'book-42'},
        'series_sequence': 4.0,
        'spine': [
          {'id': '01J7SPINE1', 'book_id': 'book-42', 'chapter_index': 1, 'title': 'Prologue'}
        ],
      };

      final book = Book.fromJson(bookJson, baseUrl: 'https://shelfd.example.com/');
      expect(book.id, 'book-42');
      expect(book.title, 'The Left Hand of Darkness');
      expect(book.synopsis, 'A classic sci-fi novel about Gethen.');
      expect(book.coverUrl, 'https://shelfd.example.com/api/v1/books/book-42/cover');
      expect(book.authors.length, 1);
      expect(book.authors.first.name, 'Ursula K. Le Guin');
      expect(book.authors.first.photoUrl, 'https://shelfd.example.com/api/v1/authors/auth-1/photo');
      expect(book.genres.first.name, 'Sci-Fi');
      expect(book.series?.name, 'Hainish Cycle');
      expect(book.series?.coverUrl, 'https://shelfd.example.com/api/v1/books/book-42/cover');
      expect(book.seriesSequence, 4.0);
      expect(book.authorDisplay, 'Ursula K. Le Guin');
      expect(book.spine.length, 1);
      expect(book.spine.first.id, '01J7SPINE1');
      expect(book.spine.first.title, 'Prologue');
    });

    test('SpineItem fromJson & toJson', () {
      final json = {
        'id': '01J7SPINE1',
        'book_id': 'book-42',
        'chapter_index': 1,
        'title': 'Prologue',
      };
      final item = SpineItem.fromJson(json);
      expect(item.id, '01J7SPINE1');
      expect(item.bookId, 'book-42');
      expect(item.chapterIndex, 1);
      expect(item.title, 'Prologue');
      expect(item.toJson(), json);
    });

    test('SpineItem hasNamedChapter distinguishes named chapters from generic pages', () {
      const genericPage1 = SpineItem(id: '1', bookId: 'b', chapterIndex: 1, title: 'Page 1');
      const genericPage144 = SpineItem(id: '2', bookId: 'b', chapterIndex: 144, title: 'Page 144');
      const genericPageWithNbsp = SpineItem(id: '3', bookId: 'b', chapterIndex: 2, title: 'Page\u00a02');
      const emptyTitle = SpineItem(id: '4', bookId: 'b', chapterIndex: 3, title: '');
      const whitespaceTitle = SpineItem(id: '5', bookId: 'b', chapterIndex: 4, title: '   ');

      const realChapter = SpineItem(id: '6', bookId: 'b', chapterIndex: 1, title: 'Chapter 1: The Beginning');
      const pageWithSubtitle = SpineItem(id: '7', bookId: 'b', chapterIndex: 5, title: 'Page 5: Map of the Realm');
      const namedSection = SpineItem(id: '8', bookId: 'b', chapterIndex: 10, title: 'Prologue');

      expect(genericPage1.hasNamedChapter, isFalse);
      expect(genericPage144.hasNamedChapter, isFalse);
      expect(genericPageWithNbsp.hasNamedChapter, isFalse);
      expect(emptyTitle.hasNamedChapter, isFalse);
      expect(whitespaceTitle.hasNamedChapter, isFalse);

      expect(realChapter.hasNamedChapter, isTrue);
      expect(pageWithSubtitle.hasNamedChapter, isTrue);
      expect(namedSection.hasNamedChapter, isTrue);
    });

    test('Book namedSpine filters out untitled and generic page spine items', () {
      const book = Book(
        id: 'book-1',
        title: 'Toy Story 4',
        spine: [
          SpineItem(id: '1', bookId: 'book-1', chapterIndex: 1, title: 'Cover'),
          SpineItem(id: '2', bookId: 'book-1', chapterIndex: 2, title: 'Page 2'),
          SpineItem(id: '3', bookId: 'book-1', chapterIndex: 3, title: 'Chapter 1: Lost and Found'),
          SpineItem(id: '4', bookId: 'book-1', chapterIndex: 4, title: ''),
        ],
      );

      expect(book.namedSpine.length, 2);
      expect(book.namedSpine.map((s) => s.title), ['Cover', 'Chapter 1: Lost and Found']);
    });

    test('Chapter fromJson & toJson', () {
      final json = {
        'id': 'chap-1',
        'book_id': 'book-42',
        'chapter_index': 4,
        'title': 'The Archimedes Principle',
        'summary': 'Estraven reflects on the political situation.',
        'content': 'We walked across the snowfields in silence.',
      };
      final chapter = Chapter.fromJson(json);
      expect(chapter.id, 'chap-1');
      expect(chapter.bookId, 'book-42');
      expect(chapter.chapterIndex, 4);
      expect(chapter.title, 'The Archimedes Principle');
      expect(chapter.summary, 'Estraven reflects on the political situation.');
      expect(chapter.content, 'We walked across the snowfields in silence.');
      expect(chapter.toJson(), json);
    });

    test('Chapter fromJson with content_plain key', () {
      final json = {
        'id': 'chap-2',
        'book_id': 'book-42',
        'chapter_index': 5,
        'title': 'Chapter 5',
        'summary': '',
        'content_plain': 'Plain text content from server API.',
      };
      final chapter = Chapter.fromJson(json);
      expect(chapter.id, 'chap-2');
      expect(chapter.content, 'Plain text content from server API.');
    });

    test('SemanticSearchHit fromJson & toJson', () {
      final json = {
        'book_id': 'book-42',
        'book_title': 'The Left Hand of Darkness',
        'author_name': 'Ursula K. Le Guin',
        'chapter_index': 14,
        'chapter_title': 'Across the Gobrin Ice',
        'summary': 'Genly Ai and Estraven haul their sledges across the glacier.',
        'score': 0.94,
      };
      final hit = SemanticSearchHit.fromJson(json);
      expect(hit.bookId, 'book-42');
      expect(hit.bookTitle, 'The Left Hand of Darkness');
      expect(hit.authorName, 'Ursula K. Le Guin');
      expect(hit.chapterIndex, 14);
      expect(hit.chapterTitle, 'Across the Gobrin Ice');
      expect(hit.score, 0.94);
      expect(hit.matchPercentage, 94);
      expect(hit.toJson(), json);
    });

    test('QueueStatus fromJson & toJson', () {
      final json = {
        'total_chapters': 100,
        'indexed_chapters': 40,
        'pending_chapters': 60,
        'pending_uploads': 2,
        'staged_uploads': 0,
        'progress_percent': 40.0,
        'is_active': true,
        'current_book': 'Hyperion',
        'current_chapter': 'The Priest\'s Tale',
      };
      final status = QueueStatus.fromJson(json);
      expect(status.totalChapters, 100);
      expect(status.indexedChapters, 40);
      expect(status.pendingChapters, 60);
      expect(status.pendingUploads, 2);
      expect(status.progressPercent, 40.0);
      expect(status.isActive, isTrue);
      expect(status.currentBook, 'Hyperion');
      expect(status.currentChapter, 'The Priest\'s Tale');
      expect(status.toJson(), json);
    });

    test('Bookmark fromJson & toJson', () {
      final json = {
        'id': 'bm-1',
        'book_id': 'book-42',
        'chapter_id': 'chap-1',
        'title': 'Chapter 4',
        'progress': 0.35,
        'created_at': '2026-09-08T12:00:00.000Z',
      };
      final bm = Bookmark.fromJson(json);
      expect(bm.id, 'bm-1');
      expect(bm.bookId, 'book-42');
      expect(bm.chapterId, 'chap-1');
      expect(bm.title, 'Chapter 4');
      expect(bm.progress, 0.35);
      expect(bm.toJson()['id'], 'bm-1');
      expect(bm.toJson()['progress'], 0.35);
    });

    test('Highlight fromJson & toJson', () {
      final json = {
        'id': 'hl-1',
        'book_id': 'book-42',
        'chapter_id': 'chap-2',
        'selected_text': 'To be or not to be.',
        'note': 'Hamlet soliloquy',
        'color': 'blue',
        'start_offset': 100,
        'end_offset': 120,
        'start_paragraph': 2,
        'end_paragraph': 3,
        'location': 'chap-2:100-120',
        'created_at': '2026-09-08T12:00:00.000Z',
      };
      final hl = Highlight.fromJson(json);
      expect(hl.id, 'hl-1');
      expect(hl.bookId, 'book-42');
      expect(hl.selectedText, 'To be or not to be.');
      expect(hl.note, 'Hamlet soliloquy');
      expect(hl.color, 'blue');
      expect(hl.startOffset, 100);
      expect(hl.endOffset, 120);
      expect(hl.startParagraph, 2);
      expect(hl.endParagraph, 3);
      expect(hl.location, 'chap-2:100-120');
      expect(hl.highlightColor, KindleHighlightColor.blue);
      expect(hl.toJson()['selected_text'], 'To be or not to be.');
      expect(hl.toJson()['color'], 'blue');
      expect(hl.toJson()['start_offset'], 100);
      expect(hl.toJson()['start_paragraph'], 2);
      expect(hl.toJson()['end_paragraph'], 3);
    });

    test('BookCitation, BookChatMessage, BookChatResponse fromJson & toJson', () {
      final citationJson = {
        'chapter_id': 'chap-1',
        'chapter_index': 1,
        'chapter_title': 'Loomings',
        'summary': 'Ishmael travels to New Bedford.',
      };
      final citation = BookCitation.fromJson(citationJson);
      expect(citation.chapterId, 'chap-1');
      expect(citation.chapterIndex, 1);
      expect(citation.chapterTitle, 'Loomings');
      expect(citation.summary, 'Ishmael travels to New Bedford.');
      expect(citation.toJson(), citationJson);

      final msg = BookChatMessage(
        role: 'assistant',
        content: 'Ishmael goes to sea because he feels restless.',
        citations: [citation],
      );
      expect(msg.role, 'assistant');
      expect(msg.citations.length, 1);
      expect(msg.toJson()['role'], 'assistant');
      expect(msg.toJson()['citations'], isNotEmpty);

      final chatRes = BookChatResponse.fromJson({
        'reply': 'This is the reply.',
        'citations': [citationJson],
      });
      expect(chatRes.reply, 'This is the reply.');
      expect(chatRes.citations.length, 1);
    });

    test('Book fromJson with bookmarks and highlights', () {
      final bookJson = {
        'id': 'book-42',
        'title': 'The Left Hand of Darkness',
        'bookmarks': [
          {'id': 'bm-1', 'book_id': 'book-42', 'title': 'My Mark', 'progress': 0.5}
        ],
        'highlights': [
          {'id': 'hl-1', 'book_id': 'book-42', 'selected_text': 'Great quote', 'color': 'yellow'}
        ],
        'publisher': 'Ace Books',
        'published_date': '1969',
        'language': 'en',
        'file_size_bytes': 1024000,
      };

      final book = Book.fromJson(bookJson);
      expect(book.bookmarks.length, 1);
      expect(book.bookmarks.first.title, 'My Mark');
      expect(book.highlights.length, 1);
      expect(book.highlights.first.selectedText, 'Great quote');
      expect(book.publisher, 'Ace Books');
      expect(book.publishedDate, '1969');
      expect(book.language, 'en');
      expect(book.fileSizeBytes, 1024000);
      expect(book.toJson()['publisher'], 'Ace Books');
    });

    test('StagedMetadata and StagedUploadJob fromJson & destinationPathPreview', () {
      final json = {
        'job_id': 'job-abc-123',
        'status': 'staged',
        'filename': 'dune.epub',
        'has_cover': true,
        'warnings': ['No author found in EPUB metadata'],
        'metadata': {
          'title': 'Dune',
          'authors': ['Frank Herbert'],
          'series': 'Dune Chronicles',
          'sequence_number': 1.0,
          'description': 'A desert planet spice story.',
          'publisher': 'Chilton Books',
          'language': 'en',
          'genres': ['Science Fiction', 'Space Opera'],
        },
      };

      final job = StagedUploadJob.fromJson(json);
      expect(job.jobId, 'job-abc-123');
      expect(job.status, 'staged');
      expect(job.filename, 'dune.epub');
      expect(job.hasCover, isTrue);
      expect(job.warnings, contains('No author found in EPUB metadata'));
      expect(job.metadata.title, 'Dune');
      expect(job.metadata.primaryAuthor, 'Frank Herbert');
      expect(job.metadata.series, 'Dune Chronicles');
      expect(job.metadata.sequenceNumber, 1.0);
      expect(job.metadata.description, 'A desert planet spice story.');
      expect(job.metadata.genres, contains('Science Fiction'));

      // Test destination preview
      expect(
        job.metadata.destinationPathPreview,
        '/library/Frank Herbert/Dune/Dune.epub',
      );

      // Path sanitization test
      final dirtyMeta = StagedMetadata(
        title: 'Book: The Special / Edition?',
        authors: ['Author / With: Illegal * Chars'],
      );
      expect(
        dirtyMeta.destinationPathPreview,
        '/library/Author _ With_ Illegal _ Chars/Book_ The Special _ Edition_/Book_ The Special _ Edition_.epub',
      );

      // Empty fallback test
      const emptyMeta = StagedMetadata(
        title: '',
        authors: [],
      );
      expect(emptyMeta.primaryAuthor, 'Unknown');
      expect(emptyMeta.destinationPathPreview, '/library/Unknown/Untitled/Untitled.epub');

      // Test toJson
      final serialized = job.toJson();
      expect(serialized['job_id'], 'job-abc-123');
      expect(serialized['has_cover'], isTrue);
      expect((serialized['metadata'] as Map)['title'], 'Dune');
    });

    test('StagedUploadJob parses string metadata and auto-derives warnings when empty', () {
      final jsonWithStringMeta = {
        'id': 'job-str-999',
        'status': 'staged',
        'filename': 'mindful_sketching.epub',
        'has_cover': false,
        'warnings': <String>[],
        'metadata': '{"title":"Mindful Sketching","authors":["Unknown"]}',
      };

      final job = StagedUploadJob.fromJson(jsonWithStringMeta);
      expect(job.jobId, 'job-str-999');
      expect(job.status, 'staged');
      expect(job.filename, 'mindful_sketching.epub');
      expect(job.metadata.title, 'Mindful Sketching');
      expect(job.metadata.primaryAuthor, 'Unknown');
      expect(job.warnings, contains('No author found in EPUB metadata'));
    });

    test('StagedUploadJob and StagedMetadata duplicate flag detection and serialization', () {
      final dupJson = {
        'job_id': 'job-dup-1',
        'status': 'staged',
        'filename': 'dune_copy.epub',
        'is_duplicate': true,
        'warnings': ['Book already exists in library'],
        'metadata': {
          'title': 'Dune',
          'authors': ['Frank Herbert'],
          'is_duplicate': true,
        },
      };

      final job = StagedUploadJob.fromJson(dupJson);
      expect(job.isDuplicate, isTrue);
      expect(job.metadata.isDuplicate, isTrue);
      expect(job.warnings, contains('Book already exists in library'));
      expect(job.toJson()['is_duplicate'], isTrue);
      expect((job.toJson()['metadata'] as Map)['is_duplicate'], isTrue);

      // Verify copyWith preserves and modifies isDuplicate
      final nonDup = job.copyWith(isDuplicate: false, metadata: job.metadata.copyWith(isDuplicate: false));
      expect(nonDup.isDuplicate, isFalse);
      expect(nonDup.metadata.isDuplicate, isFalse);
    });

    test('QueueStatus fromJson and toJson includes stagedUploads', () {
      final json = {
        'total_chapters': 100,
        'indexed_chapters': 80,
        'pending_chapters': 20,
        'pending_uploads': 2,
        'staged_uploads': 5,
        'progress_percent': 80.0,
        'is_active': true,
      };

      final status = QueueStatus.fromJson(json);
      expect(status.totalChapters, 100);
      expect(status.indexedChapters, 80);
      expect(status.pendingChapters, 20);
      expect(status.pendingUploads, 2);
      expect(status.stagedUploads, 5);
      expect(status.progressPercent, 80.0);
      expect(status.isActive, isTrue);
      expect(status.toJson()['staged_uploads'], 5);
    });

    test('Book PDF capabilities, list-level has_pdf/text_layer_status, and PDF+Audio readalong gating', () {
      final standaloneDigitalPdf = Book.fromJson({
        'id': 'pdf-1',
        'title': 'Digital Manual',
        'layout': 'pdf',
        'file_path': '/library/Author/Digital Manual.pdf',
        'has_pdf': true,
        'text_layer_status': 'full',
        'files': [
          {
            'id': 'f-pdf-1',
            'book_id': 'pdf-1',
            'file_path': '/library/Author/Digital Manual.pdf',
            'format': 'pdf',
            'page_count': 42,
            'text_layer_status': 'full',
          },
        ],
        'reading_progress_by_format': {
          'pdf': {
            'format': 'pdf',
            'file_id': 'f-pdf-1',
            'page_number': 12,
            'total_pages': 42,
            'progress': 0.28,
            'updated_at': '2026-01-01T00:00:00Z',
          },
        },
      });
      expect(standaloneDigitalPdf.isStandalonePdf, isTrue);
      expect(standaloneDigitalPdf.hasPdf, isTrue);
      expect(standaloneDigitalPdf.hasReadableEpub, isFalse);
      expect(standaloneDigitalPdf.hasExtractableText, isTrue);
      expect(standaloneDigitalPdf.primaryPdfFile?.id, 'f-pdf-1');
      expect(standaloneDigitalPdf.canReadAlong, isFalse);
      expect(standaloneDigitalPdf.readingProgressByFormat['pdf']?.pageNumber, 12);

      final scannedPdf = Book.fromJson({
        'id': 'pdf-scan',
        'title': 'Scanned Artbook',
        'layout': 'pdf',
        'has_pdf': true,
        'text_layer_status': 'none',
      });
      expect(scannedPdf.isStandalonePdf, isTrue);
      expect(scannedPdf.hasPdf, isTrue);
      expect(scannedPdf.hasExtractableText, isFalse);

      final pdfWithAudio = Book.fromJson({
        'id': 'pdf-audio',
        'title': 'Field Guide + Audio',
        'layout': 'pdf',
        'has_audio': true,
        'has_pdf': true,
        'text_layer_status': 'full',
        'readalong_status': 'ready',
        'files': [
          {'id': 'f-pdf', 'book_id': 'pdf-audio', 'file_path': '/lib/00-Map.pdf', 'format': 'pdf'},
          {'id': 'f-aud', 'book_id': 'pdf-audio', 'file_path': '/lib/01-Track.m4b', 'format': 'm4b'},
        ],
      });
      expect(pdfWithAudio.hasReadableEpub, isFalse);
      expect(pdfWithAudio.canReadAlong, isFalse);
      expect(pdfWithAudio.hasReadalong, isFalse);

      final dualEpubPdf = Book.fromJson({
        'id': 'dual-1',
        'title': 'Dual Format Book',
        'layout': 'reflowable',
        'has_pdf': true,
        'files': [
          {'id': 'f-epub', 'book_id': 'dual-1', 'file_path': '/lib/book.epub', 'format': 'epub'},
          {'id': 'f-pdf', 'book_id': 'dual-1', 'file_path': '/lib/book.pdf', 'format': 'pdf'},
        ],
      });
      expect(dualEpubPdf.isStandalonePdf, isFalse);
      expect(dualEpubPdf.hasReadableEpub, isTrue);
      expect(dualEpubPdf.hasPdf, isTrue);
      expect(dualEpubPdf.hasExtractableText, isTrue);
    });

    test('Chapter parses PDF source_format, book_file_id, and Href page spans', () {
      final ch = Chapter.fromJson({
        'id': 'ch-pdf-1',
        'book_id': 'pdf-1',
        'chapter_index': 2,
        'title': 'Chapter 2',
        'href': 'page=12-25',
        'source_format': 'pdf',
        'book_file_id': 'f-pdf-1',
      });
      expect(ch.sourceFormat, 'pdf');
      expect(ch.bookFileId, 'f-pdf-1');
      expect(ch.startPage, 12);
      expect(ch.endPage, 25);
    });

    test('PdfHighlightLocation normalizes [left, bottom, right, top] <-> pdfrx PdfRect', () {
      const pageWidth = 600.0;
      const pageHeight = 800.0;
      // pdfrx PdfRect(left, top, right, bottom) has top as 2nd positional arg (bottom < top)
      const originalPdfRect = PdfRect(60.0, 640.0, 480.0, 600.0);

      final normalized = PdfHighlightRect(
        left: originalPdfRect.left / pageWidth,
        bottom: originalPdfRect.bottom / pageHeight,
        right: originalPdfRect.right / pageWidth,
        top: originalPdfRect.top / pageHeight,
      );
      final loc = PdfHighlightLocation(
        v: 1,
        page: 7,
        startChar: 10,
        endChar: 42,
        prefix: 'Before ',
        suffix: ' after',
        rects: [normalized],
      );

      final encoded = loc.toJsonString();
      final decoded = PdfHighlightLocation.tryParse(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.page, 7);
      expect(decoded.rects.length, 1);
      final r = decoded.rects.first;
      expect([r.left, r.bottom, r.right, r.top], [0.1, 0.75, 0.8, 0.8]);

      final reconstructed = PdfRect(
        r.left * pageWidth,
        r.top * pageHeight,
        r.right * pageWidth,
        r.bottom * pageHeight,
      );
      expect(reconstructed.left, closeTo(originalPdfRect.left, 1e-6));
      expect(reconstructed.top, closeTo(originalPdfRect.top, 1e-6));
      expect(reconstructed.right, closeTo(originalPdfRect.right, 1e-6));
      expect(reconstructed.bottom, closeTo(originalPdfRect.bottom, 1e-6));

      final highlight = Highlight.fromJson({
        'id': 'hl-pdf-1',
        'book_id': 'pdf-1',
        'selected_text': 'Highlighted PDF sentence',
        'color': 'yellow',
        'format': 'pdf',
        'book_file_id': 'f-pdf-1',
        'page_number': 7,
        'location': encoded,
      });
      expect(highlight.format, 'pdf');
      expect(highlight.pageNumber, 7);
      expect(highlight.pdfLocation?.page, 7);
    });

    test('SemanticSearchHit content fallback, SynopticCitation PDF chipLabel, and StagedUploadJob destination preview', () {
      final hit = SemanticSearchHit.fromJson({
        'book_id': 'pdf-1',
        'book_title': 'Manual',
        'author_name': 'Ada',
        'chapter_index': 1,
        'chapter_title': 'Section 1',
        'content': 'Fallback content excerpt',
        'score': 0.88,
        'source_format': 'pdf',
        'book_file_id': 'f-pdf-1',
        'start_page': 4,
        'end_page': 6,
      });
      expect(hit.summary, 'Fallback content excerpt');
      expect(hit.sourceFormat, 'pdf');
      expect(hit.startPage, 4);
      expect(hit.endPage, 6);

      final singlePageCitation = SynopticCitation.fromJson({
        'book_id': 'pdf-1',
        'book_title': 'Manual',
        'chapter_index': 1,
        'source_format': 'pdf',
        'start_page': 5,
        'end_page': 5,
      });
      expect(singlePageCitation.chipLabel, 'Manual · p. 5');

      final rangePageCitation = SynopticCitation.fromJson({
        'book_id': 'pdf-1',
        'book_title': 'Manual',
        'chapter_index': 2,
        'source_format': 'pdf',
        'start_page': 5,
        'end_page': 8,
      });
      expect(rangePageCitation.chipLabel, 'Manual · pp. 5–8');

      final pdfJob = StagedUploadJob.fromJson({
        'job_id': 'job-pdf-1',
        'status': 'staged',
        'filename': 'manual.pdf',
        'book_type': 'pdf',
        'metadata': {
          'title': 'Field Manual',
          'authors': ['Ada Lovelace'],
          'book_type': 'pdf',
          'page_count': 24,
        },
      });
      expect(pdfJob.metadata.pageCount, 24);
      expect(pdfJob.formatDestinationPreview(), endsWith('.pdf'));

      final bookFile = BookFile.fromJson({
        'id': 'bf-1',
        'book_id': 'pdf-1',
        'file_path': '/library/Ada/manual.pdf',
        'format': 'pdf',
        'text_layer_status': 'none',
      });
      expect(bookFile.textLayerStatus, 'none');

      final progress = BookReadingProgress.fromJson({
        'format': 'pdf',
        'file_id': 'bf-1',
        'page_number': 3,
        'total_pages': 10,
        'progress': 0.3,
      });
      expect(progress.format, 'pdf');
      expect(progress.pageNumber, 3);
    });

    test('BackgroundJob parses readalongSync kind and formats kindLabel', () {
      final job = BackgroundJob.fromJson({
        'id': 'job-ra-1',
        'kind': BackgroundJobKind.readalongSync,
        'title': 'Regenerating highlights: Story',
        'status': 'running',
        'current': 45,
        'total': 100,
        'item_progress_pct': 45.0,
        'metadata': {'book_id': 'book-ra-1'},
      });

      expect(job.kind, 'readalong_sync');
      expect(job.kindLabel, 'Read-Along Sync');
      expect(job.isActive, isTrue);
      expect(job.progressFraction, closeTo(0.45, 1e-6));
      expect(job.metadata?['book_id'], 'book-ra-1');
    });
  });
}
