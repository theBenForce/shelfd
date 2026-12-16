import 'dart:async';
import '../../ui/core/file_saver/file_saver.dart';
import '../models/author.dart';
import '../models/background_job.dart';
import '../models/book.dart';
import '../models/book_chat.dart';
import '../models/bookmark.dart';
import '../models/duplicate_group.dart';
import '../models/genre.dart';
import '../models/highlight.dart';
import '../models/metadata_search_result.dart';
import '../models/paginated_books.dart';
import '../models/reading_progress.dart';
import '../models/recap.dart';
import '../models/series.dart';
import '../models/topic.dart';
import '../models/upload_job.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';

class BookRepository {
  final ApiService apiService;
  final StorageService storageService;

  BookRepository({
    required this.apiService,
    required this.storageService,
  });

  Future<Book> _hydrateBookProgress(Book book) async {
    final primaryFormat = book.isStandalonePdf ? 'pdf' : 'epub';
    final serverByFormat = Map<String, BookReadingProgress>.from(
      book.readingProgressByFormat,
    );

    // One-time lazy backfill of legacy unscoped shelfd_progress_<bookId> into
    // server 'epub' progress and user-scoped local cache, then delete legacy key.
    final legacyProgress = storageService.getLegacyReadingProgress(book.id);
    if (legacyProgress != null) {
      final serverEpub = serverByFormat['epub'];
      if (legacyProgress > 0.0 && serverEpub?.updatedAt == null) {
        await storageService.saveReadingProgress(
          book.id,
          legacyProgress,
          format: 'epub',
        );
        serverByFormat['epub'] = BookReadingProgress(
          format: 'epub',
          progress: legacyProgress,
          updatedAt: DateTime.now().toUtc(),
        );
        unawaited(
          apiService
              .saveReadingProgress(
                book.id,
                format: 'epub',
                progress: legacyProgress,
              )
              .catchError((_) => serverByFormat['epub']!),
        );
      }
      await storageService.removeLegacyReadingProgress(book.id);
    }

    // Cache any non-zero server progress values locally for offline fallback.
    for (final entry in serverByFormat.entries) {
      if (entry.value.progress > 0.0) {
        await storageService.saveReadingProgress(
          book.id,
          entry.value.progress,
          format: entry.key,
        );
      }
    }

    final serverPrimary = serverByFormat[primaryFormat];
    final localPrimary = storageService.getReadingProgress(
      book.id,
      format: primaryFormat,
    );

    double resolvedProgress;
    if (serverPrimary != null &&
        (serverPrimary.progress > 0.0 || serverPrimary.updatedAt != null)) {
      resolvedProgress = serverPrimary.progress;
    } else if (book.readingProgress > 0.0) {
      resolvedProgress = book.readingProgress;
    } else {
      resolvedProgress = localPrimary;
    }

    return book.copyWith(
      readingProgress: resolvedProgress,
      readingProgressByFormat: serverByFormat,
    );
  }

  Future<PaginatedBooks> getBooksPage({
    int page = 1,
    int perPage = 24,
    String? authorId,
    String? authorName,
    String? genreId,
    String? genreName,
    String? topicId,
    String? topicName,
    String? seriesId,
    String? search,
  }) async {
    final paginated = await apiService.getBooksPage(
      page: page,
      perPage: perPage,
      authorId: authorId,
      authorName: authorName,
      genreId: genreId,
      genreName: genreName,
      topicId: topicId,
      topicName: topicName,
      seriesId: seriesId,
      search: search,
    );

    final hydratedBooks = <Book>[];
    for (final book in paginated.books) {
      hydratedBooks.add(await _hydrateBookProgress(book));
    }

    return PaginatedBooks(
      books: hydratedBooks,
      total: paginated.total,
      page: paginated.page,
      perPage: paginated.perPage,
      limit: paginated.limit,
      offset: paginated.offset,
    );
  }

  Future<List<Book>> getBooks({
    int page = 1,
    int perPage = 24,
    String? authorId,
    String? authorName,
    String? genreId,
    String? genreName,
    String? topicId,
    String? topicName,
    String? seriesId,
    String? search,
  }) async {
    final pageData = await getBooksPage(
      page: page,
      perPage: perPage,
      authorId: authorId,
      authorName: authorName,
      genreId: genreId,
      genreName: genreName,
      topicId: topicId,
      topicName: topicName,
      seriesId: seriesId,
      search: search,
    );
    return pageData.books;
  }

  Future<Book> getBookDetail(String id) async {
    final book = await apiService.getBook(id);
    return _hydrateBookProgress(book);
  }

  Future<ReadalongManifest> getBookReadalong(String id) =>
      apiService.getBookReadalong(id);

  String getBookDownloadUrl(String bookId) => apiService.getBookDownloadUrl(bookId);

  Future<List<int>> downloadBookEpub(String bookId) => apiService.downloadBookEpub(bookId);

  Future<List<int>> downloadBookFile(String bookId, String fileId) =>
      apiService.downloadBookFile(bookId, fileId);

  Future<bool> downloadBookPdf(String bookId, {String? fileId}) async {
    final mediaToken = await apiService.mintBookMediaToken(
      bookId,
      ttlSeconds: 60,
    );
    final url = (fileId != null && fileId.isNotEmpty)
        ? apiService.getBookFileDownloadUrl(
            bookId,
            fileId,
            mediaToken: mediaToken.token,
          )
        : apiService.getBookDownloadUrl(
            bookId,
            mediaToken: mediaToken.token,
          );
    return openExternalUrl(url);
  }

  Future<void> deleteBookFile(String bookId, String fileId) =>
      apiService.deleteBookFile(bookId, fileId);

  String getBookMarkdownUrl(String bookId) => apiService.getBookMarkdownUrl(bookId);

  Future<List<int>> downloadBookMarkdown(String bookId) =>
      apiService.downloadBookMarkdown(bookId);

  Future<List<int>> downloadStudyDeck(
    String bookId, {
    required String format,
    required List<int> chapterIndices,
  }) =>
      apiService.downloadStudyDeck(
        bookId,
        format: format,
        chapterIndices: chapterIndices,
      );

  Future<List<Author>> getAuthors() => apiService.getAuthors();
  Future<List<Genre>> getGenres() => apiService.getGenres();
  Future<List<Topic>> getTopics() => apiService.getTopics();
  Future<List<Series>> getSeries() => apiService.getSeries();
  Future<BackgroundJob?> triggerScan() => apiService.triggerLibraryScan();
  Future<BackgroundJob?> regenerateReadalongHighlights(
    String bookId, {
    String? language,
  }) =>
      apiService.regenerateReadalongHighlights(bookId, language: language);

  Future<Bookmark> createBookmark(
    String bookId, {
    required String title,
    double progress = 0.0,
    String? chapterId,
    String? format,
    String? bookFileId,
    int? pageNumber,
    String? location,
  }) =>
      apiService.createBookmark(
        bookId,
        title: title,
        progress: progress,
        chapterId: chapterId,
        format: format,
        bookFileId: bookFileId,
        pageNumber: pageNumber,
        location: location,
      );

  Future<List<Bookmark>> getBookmarks(String bookId) => apiService.getBookmarks(bookId);

  Future<void> deleteBookmark(String bookmarkId, {String? bookId}) =>
      apiService.deleteBookmark(bookmarkId, bookId: bookId);

  Future<Highlight> createHighlight(
    String bookId, {
    required String selectedText,
    String color = 'yellow',
    String? note,
    String? chapterId,
    int? startOffset,
    int? endOffset,
    int? startParagraph,
    int? endParagraph,
    String? location,
    String? format,
    String? bookFileId,
    int? pageNumber,
  }) =>
      apiService.createHighlight(
        bookId,
        selectedText: selectedText,
        color: color,
        note: note,
        chapterId: chapterId,
        startOffset: startOffset,
        endOffset: endOffset,
        startParagraph: startParagraph,
        endParagraph: endParagraph,
        location: location,
        format: format,
        bookFileId: bookFileId,
        pageNumber: pageNumber,
      );

  Future<List<Highlight>> getHighlights(String bookId) => apiService.getHighlights(bookId);

  Future<void> deleteHighlight(String highlightId, {String? bookId}) =>
      apiService.deleteHighlight(highlightId, bookId: bookId);

  Future<BookChatResponse> chatWithBook(
    String bookId,
    String message, {
    List<Map<String, dynamic>>? history,
  }) =>
      apiService.chatWithBook(bookId, message, history: history);

  String getUploadJobCoverUrl(String jobId, {int? version}) =>
      apiService.getUploadJobCoverUrl(jobId, version: version);

  Future<void> uploadJobCover({
    required String jobId,
    required String filename,
    required List<int> bytes,
  }) =>
      apiService.uploadJobCover(
        jobId: jobId,
        filename: filename,
        bytes: bytes,
      );

  Future<StagedUploadJob> stageUpload({
    required String filename,
    required List<int> bytes,
    String? coverFilename,
    List<int>? coverBytes,
    void Function(int sent, int total)? onProgress,
  }) =>
      apiService.stageUploadBook(
        filename: filename,
        bytes: bytes,
        coverFilename: coverFilename,
        coverBytes: coverBytes,
        onProgress: onProgress,
      );

  Future<StagedUploadJob> stageUploadStream({
    required String filename,
    Stream<List<int>> Function()? openRead,
    Future<int> Function()? length,
    Object? webBlob,
    List<int>? bytes,
    String? coverFilename,
    List<int>? coverBytes,
    Object? coverWebBlob,
    void Function(int sent, int total)? onProgress,
  }) =>
      apiService.stageUploadBookStream(
        filename: filename,
        openRead: openRead,
        length: length,
        webBlob: webBlob,
        bytes: bytes,
        coverFilename: coverFilename,
        coverBytes: coverBytes,
        coverWebBlob: coverWebBlob,
        onProgress: onProgress,
      );

  Future<Book?> commitUpload(String jobId, StagedMetadata metadata) async {
    final book = await apiService.commitUploadJob(jobId, metadata);
    if (book == null) return null;
    return _hydrateBookProgress(book);
  }

  Future<List<StagedUploadJob>> getStagedUploadJobs() =>
      apiService.getStagedUploadJobs();

  Future<void> deleteUploadJob(String jobId) =>
      apiService.deleteUploadJob(jobId);

  Future<Book> updateBookMetadata(
    String bookId, {
    required String title,
    List<String>? authors,
    String? series,
    double? sequenceNumber,
    String? description,
    String? publisher,
    String? language,
    List<String>? genres,
    List<String>? topics,
  }) async {
    final book = await apiService.updateBookMetadata(
      bookId,
      title: title,
      authors: authors,
      series: series,
      sequenceNumber: sequenceNumber,
      description: description,
      publisher: publisher,
      language: language,
      genres: genres,
      topics: topics,
    );
    return _hydrateBookProgress(book);
  }

  Future<void> uploadBookCover({
    required String bookId,
    required String filename,
    required List<int> bytes,
  }) =>
      apiService.uploadBookCover(
        bookId: bookId,
        filename: filename,
        bytes: bytes,
      );

  Future<DuplicateScanResult> getDuplicateBooks() =>
      apiService.getDuplicateBooks();

  Future<Book> mergeBooks({
    required String primaryBookId,
    required List<String> duplicateBookIds,
    MergeOptions? options,
  }) async {
    final book = await apiService.mergeBooks(
      primaryBookId: primaryBookId,
      duplicateBookIds: duplicateBookIds,
      options: options,
    );
    return _hydrateBookProgress(book);
  }

  Future<List<MetadataSearchResult>> searchMetadata({
    String? query,
    String? title,
    String? author,
    String? isbn,
    String? provider,
  }) =>
      apiService.searchMetadata(
        query: query,
        title: title,
        author: author,
        isbn: isbn,
        provider: provider,
      );

  Future<void> fetchBookCoverFromUrl(String bookId, String coverUrl) =>
      apiService.fetchBookCoverFromUrl(bookId, coverUrl);

  Future<void> fetchJobCoverFromUrl(String jobId, String coverUrl) =>
      apiService.fetchJobCoverFromUrl(jobId, coverUrl);

  Future<BookRecap> getBookRecap(
    String bookId, {
    required int chapterIndex,
    int paragraphOffset = 0,
    bool forceRefresh = false,
  }) =>
      apiService.getBookRecap(
        bookId,
        chapterIndex: chapterIndex,
        paragraphOffset: paragraphOffset,
        forceRefresh: forceRefresh,
      );
}
