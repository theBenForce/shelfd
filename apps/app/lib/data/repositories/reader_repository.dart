import '../models/chapter.dart';
import '../models/reading_progress.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';

class ReaderRepository {
  final ApiService apiService;
  final StorageService storageService;

  ReaderRepository({
    required this.apiService,
    required this.storageService,
  });

  Future<Chapter> loadChapter(String bookId, dynamic chapterIdentifier) async {
    final cachedData = storageService.getCachedChapterData(bookId, chapterIdentifier);
    if (cachedData != null) {
      return Chapter.fromJson(cachedData);
    }

    final cached = storageService.getCachedChapter(bookId, chapterIdentifier);
    if (cached != null && cached.isNotEmpty) {
      final index = chapterIdentifier is int ? chapterIdentifier : 0;
      final fallbackTitle = chapterIdentifier is int ? 'Chapter $chapterIdentifier' : '';
      return Chapter(
        id: '${bookId}_$chapterIdentifier',
        bookId: bookId,
        chapterIndex: index,
        title: fallbackTitle,
        content: cached,
      );
    }

    final chapter = await apiService.getChapter(bookId, chapterIdentifier);
    if (chapter.content != null) {
      await storageService.cacheChapterData(bookId, chapterIdentifier, chapter.toJson());
      if (chapterIdentifier != chapter.id && chapter.id.isNotEmpty) {
        await storageService.cacheChapterData(bookId, chapter.id, chapter.toJson());
      }
    }
    return chapter;
  }

  Future<void> updateProgress(
    String bookId,
    double progress, {
    String format = 'epub',
  }) async {
    await storageService.saveReadingProgress(
      bookId,
      progress,
      format: format,
    );
  }

  double getProgress(String bookId, {String format = 'epub'}) {
    return storageService.getReadingProgress(bookId, format: format);
  }

  Future<BookReadingProgress> getReadingProgress(
    String bookId, {
    String format = 'epub',
  }) async {
    try {
      final remote = await apiService.getReadingProgress(
        bookId,
        format: format,
      );
      if (remote.progress > 0.0 || remote.updatedAt != null) {
        await storageService.saveReadingProgress(
          bookId,
          remote.progress,
          format: format,
        );
      }
      return remote;
    } catch (_) {
      final local = storageService.getReadingProgress(bookId, format: format);
      return BookReadingProgress(format: format, progress: local);
    }
  }

  Future<BookReadingProgress> saveReadingProgress(
    String bookId, {
    required String format,
    String? fileId,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
    required double progress,
  }) async {
    await storageService.saveReadingProgress(
      bookId,
      progress,
      format: format,
    );
    return apiService.saveReadingProgress(
      bookId,
      format: format,
      fileId: fileId,
      chapterIndex: chapterIndex,
      pageNumber: pageNumber,
      totalPages: totalPages,
      progress: progress,
    );
  }
}
