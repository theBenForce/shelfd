import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/book.dart';
import '../domain/reader.dart';
import '../platform/html_frame/html_frame.dart';
import 'book_store.dart';
import 'session_controller.dart';

typedef ReadingSessionArgs = ({
  String bookId,
  String? formatParam,
  int? initialChapter,
  int? initialPage,
});

class ReadingSessionState {
  final Book? book;
  final ReaderMode mode;
  final int activeChapterIndex;
  final Chapter? activeChapter;
  final int activePageNumber;
  final int totalPages;
  final String? pdfFileId;
  final ReadalongManifest? readalongManifest;
  final double progress;
  final bool isLoading;
  final bool isLoadingChapter;
  final String? chapterError;
  final String? errorMessage;
  final Map<int, Chapter> chapterCache;

  const ReadingSessionState({
    this.book,
    this.mode = ReaderMode.reflowableEpub,
    this.activeChapterIndex = 1,
    this.activeChapter,
    this.activePageNumber = 1,
    this.totalPages = 0,
    this.pdfFileId,
    this.readalongManifest,
    this.progress = 0.0,
    this.isLoading = false,
    this.isLoadingChapter = false,
    this.chapterError,
    this.errorMessage,
    this.chapterCache = const {},
  });

  ReadingSessionState copyWith({
    Book? book,
    ReaderMode? mode,
    int? activeChapterIndex,
    Chapter? activeChapter,
    bool clearActiveChapter = false,
    int? activePageNumber,
    int? totalPages,
    String? pdfFileId,
    ReadalongManifest? readalongManifest,
    double? progress,
    bool? isLoading,
    bool? isLoadingChapter,
    String? chapterError,
    bool clearChapterError = false,
    String? errorMessage,
    bool clearError = false,
    Map<int, Chapter>? chapterCache,
  }) {
    return ReadingSessionState(
      book: book ?? this.book,
      mode: mode ?? this.mode,
      activeChapterIndex: activeChapterIndex ?? this.activeChapterIndex,
      activeChapter:
          clearActiveChapter ? null : (activeChapter ?? this.activeChapter),
      activePageNumber: activePageNumber ?? this.activePageNumber,
      totalPages: totalPages ?? this.totalPages,
      pdfFileId: pdfFileId ?? this.pdfFileId,
      readalongManifest: readalongManifest ?? this.readalongManifest,
      progress: progress ?? this.progress,
      isLoading: isLoading ?? this.isLoading,
      isLoadingChapter: isLoadingChapter ?? this.isLoadingChapter,
      chapterError:
          clearChapterError ? null : (chapterError ?? this.chapterError),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      chapterCache: chapterCache ?? this.chapterCache,
    );
  }
}

class ReadingSessionController extends Notifier<ReadingSessionState> {
  final ReadingSessionArgs args;
  Timer? _saveTimer;
  Timer? _cookieRefreshTimer;
  bool _dirtyProgress = false;
  bool _disposed = false;
  int _chapterSeq = 0;

  ReadingSessionController(this.args);

  @override
  ReadingSessionState build() {
    ref.watch(activeScopeKeyProvider);
    _disposed = false;
    final readerApi = ref.read(readerApiProvider);
    ref.onDispose(() {
      _disposed = true;
      _saveTimer?.cancel();
      _cookieRefreshTimer?.cancel();
      if (_dirtyProgress) {
        unawaited(_flushProgress(readerApiOverride: readerApi));
      }
    });

    final cached = ref.read(bookStoreProvider)[args.bookId];
    Future.microtask(_bootstrap);
    return ReadingSessionState(
      book: cached,
      isLoading: true,
    );
  }

  Future<void> _bootstrap() async {
    try {
      final catalogApi = ref.read(catalogApiProvider);
      final readerApi = ref.read(readerApiProvider);
      final storage = ref.read(appStorageProvider);
      final scopeKey = ref.read(activeScopeKeyProvider);

      Book book;
      try {
        book = await catalogApi.getBook(args.bookId);
        if (_disposed) return;
        ref.read(bookStoreProvider.notifier).upsert(book);
      } catch (e) {
        final offlineBook = ref.read(bookStoreProvider)[args.bookId];
        if (offlineBook == null) rethrow;
        book = offlineBook;
      }
      if (_disposed) return;

      final mode = book.resolveReaderMode(formatParam: args.formatParam);

      // Start read-along manifest fetch in parallel when available.
      final readalongFuture = (book.hasReadalong || book.canReadAlong)
          ? readerApi
              .getBookReadalong(book.id)
              .catchError((_) => null)
          : Future<ReadalongManifest?>.value(null);

      // Refresh HttpOnly media cookie for native fixed-layout WebViews.
      if (requiresNativeMediaCookie && mode == ReaderMode.fixedLayoutEpub) {
        unawaited(_refreshNativeCookie(book.id));
      }

      if (mode == ReaderMode.pdf) {
        final savedPdf = book.progressForFormat('pdf');
        final localPdf = storage.getReadingProgress(
          scopeKey: scopeKey,
          bookId: book.id,
          format: 'pdf',
        );
        final initialPage = (args.initialPage != null && args.initialPage! > 0)
            ? args.initialPage!
            : (savedPdf?.pageNumber != null && savedPdf!.pageNumber! > 0
                ? savedPdf.pageNumber!
                : (localPdf?.pageNumber != null && localPdf!.pageNumber! > 0
                    ? localPdf.pageNumber!
                    : 1));
        final pdfFile = book.primaryPdfFile;
        final totalPages = savedPdf?.totalPages ?? pdfFile?.pageCount ?? 0;
        final progress = savedPdf?.progress ??
            localPdf?.progress ??
            (totalPages > 0 ? (initialPage / totalPages).clamp(0.0, 1.0) : 0.0);
        final manifest = await readalongFuture;
        if (_disposed) return;
        state = ReadingSessionState(
          book: book,
          mode: mode,
          activePageNumber: initialPage,
          totalPages: totalPages,
          pdfFileId: pdfFile?.id,
          readalongManifest: manifest,
          progress: progress,
          isLoading: false,
        );
        return;
      }

      // EPUB (reflowable or fixed-layout): restore saved chapter index before load.
      final savedEpub = book.progressForFormat('epub');
      final localEpub = storage.getReadingProgress(
        scopeKey: scopeKey,
        bookId: book.id,
        format: 'epub',
      );
      final defaultChapter =
          book.spine.isNotEmpty ? book.spine.first.chapterIndex : 1;
      final restoredChapter =
          (args.initialChapter != null && args.initialChapter! > 0)
              ? args.initialChapter!
              : (savedEpub?.chapterIndex != null && savedEpub!.chapterIndex! > 0
                  ? savedEpub.chapterIndex!
                  : (localEpub?.chapterIndex != null &&
                          localEpub!.chapterIndex! > 0
                      ? localEpub.chapterIndex!
                      : defaultChapter));

      final maxSpine = book.spine.length;
      final initialProgress = savedEpub?.progress ??
          localEpub?.progress ??
          (maxSpine > 0 ? (restoredChapter / maxSpine).clamp(0.0, 1.0) : 0.0);

      state = ReadingSessionState(
        book: book,
        mode: mode,
        activeChapterIndex: restoredChapter,
        readalongManifest: null,
        progress: initialProgress,
        isLoading: false,
        isLoadingChapter: mode == ReaderMode.reflowableEpub,
      );

      if (mode == ReaderMode.reflowableEpub) {
        await Future.wait([
          goToChapter(restoredChapter, persistProgress: false),
          readalongFuture.then((m) {
            if (!_disposed && m != null) {
              state = state.copyWith(readalongManifest: m);
            }
          }),
        ]);
      } else {
        final manifest = await readalongFuture;
        if (!_disposed && manifest != null) {
          state = state.copyWith(readalongManifest: manifest);
        }
      }
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(
        isLoading: false,
        isLoadingChapter: false,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> _refreshNativeCookie(String bookId) async {
    try {
      final tokenMgr = ref.read(bookMediaTokenManagerProvider);
      final baseUrl = ref.read(shelfdHttpClientProvider).baseUrl;
      final mediaToken = await tokenMgr.getToken(bookId, ttlSeconds: 3600);
      if (_disposed) return;
      await seedHtmlAuthCookie(
        serverBaseUrl: baseUrl,
        mediaJwt: mediaToken.token,
      );
      _cookieRefreshTimer?.cancel();
      final refreshIn = mediaToken.expiresAt
          .toUtc()
          .difference(DateTime.now().toUtc()) -
          const Duration(minutes: 5);
      final delay = refreshIn > const Duration(seconds: 30)
          ? refreshIn
          : const Duration(minutes: 5);
      _cookieRefreshTimer = Timer(delay, () {
        if (!_disposed) unawaited(_refreshNativeCookie(bookId));
      });
    } catch (_) {
      // Cookie refresh failure surfaces naturally if the iframe returns 401.
    }
  }

  Future<void> refreshBook() async {
    try {
      final updated = await ref.read(catalogApiProvider).getBook(args.bookId);
      if (_disposed) return;
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated);
    } catch (_) {}
  }

  Future<void> goToChapter(
    int chapterIndex, {
    bool persistProgress = true,
  }) async {
    final book = state.book;
    if (book == null) return;
    final clampedIndex = chapterIndex < 1 ? 1 : chapterIndex;
    final seq = ++_chapterSeq;

    final maxCount = book.spine.isNotEmpty ? book.spine.length : 1;
    final nextProgress = (clampedIndex / maxCount).clamp(0.0, 1.0);

    // Fixed-layout pages render directly via URL iframe/WebView; no JSON fetch needed.
    if (state.mode == ReaderMode.fixedLayoutEpub) {
      state = state.copyWith(
        activeChapterIndex: clampedIndex,
        progress: nextProgress,
        isLoadingChapter: false,
        clearChapterError: true,
      );
      if (persistProgress) {
        _scheduleProgressSave(
          format: 'epub',
          chapterIndex: clampedIndex,
          progress: nextProgress,
        );
      }
      return;
    }

    final existing = state.chapterCache[clampedIndex];
    if (existing != null) {
      state = state.copyWith(
        activeChapterIndex: clampedIndex,
        activeChapter: existing,
        progress: nextProgress,
        isLoadingChapter: false,
        clearChapterError: true,
      );
      if (persistProgress) {
        _scheduleProgressSave(
          format: 'epub',
          chapterIndex: clampedIndex,
          progress: nextProgress,
        );
      }
      return;
    }

    state = state.copyWith(
      activeChapterIndex: clampedIndex,
      progress: nextProgress,
      isLoadingChapter: true,
      clearChapterError: true,
    );

    final readerApi = ref.read(readerApiProvider);
    final storage = ref.read(appStorageProvider);
    final scopeKey = ref.read(activeScopeKeyProvider);

    try {
      final chapter = await readerApi.getChapter(book.id, clampedIndex);
      if (_disposed || seq != _chapterSeq) return;
      final nextCache = Map<int, Chapter>.of(state.chapterCache)
        ..[clampedIndex] = chapter;
      state = state.copyWith(
        activeChapter: chapter,
        chapterCache: nextCache,
        isLoadingChapter: false,
        clearChapterError: true,
      );
      await storage.saveCachedChapter(
        scopeKey: scopeKey,
        bookId: book.id,
        chapterIndex: clampedIndex,
        json: chapter.toJson(),
      );
    } catch (e) {
      if (_disposed || seq != _chapterSeq) return;
      final cachedJson = storage.getCachedChapter(
        scopeKey: scopeKey,
        bookId: book.id,
        chapterIndex: clampedIndex,
      );
      if (cachedJson != null) {
        final cached = Chapter.fromJson(cachedJson);
        final nextCache = Map<int, Chapter>.of(state.chapterCache)
          ..[clampedIndex] = cached;
        state = state.copyWith(
          activeChapter: cached,
          chapterCache: nextCache,
          isLoadingChapter: false,
          clearChapterError: true,
        );
      } else {
        state = state.copyWith(
          isLoadingChapter: false,
          chapterError: e.toString(),
        );
      }
    }

    if (persistProgress && !_disposed) {
      _scheduleProgressSave(
        format: 'epub',
        chapterIndex: clampedIndex,
        progress: nextProgress,
      );
    }
  }

  void reportPdfPage(int pageNumber, int totalPages) {
    final safePage = pageNumber < 1 ? 1 : pageNumber;
    final safeTotal = totalPages > 0 ? totalPages : state.totalPages;
    final nextProgress =
        safeTotal > 0 ? (safePage / safeTotal).clamp(0.0, 1.0) : state.progress;
    state = state.copyWith(
      activePageNumber: safePage,
      totalPages: safeTotal,
      progress: nextProgress,
    );
    _scheduleProgressSave(
      format: 'pdf',
      fileId: state.pdfFileId,
      pageNumber: safePage,
      totalPages: safeTotal > 0 ? safeTotal : null,
      progress: nextProgress,
    );
  }

  String buildFixedPageUrl(dynamic chapterIdentifier) =>
      ref.read(readerApiProvider).buildChapterHtmlUrl(
            args.bookId,
            chapterIdentifier,
          );

  void _scheduleProgressSave({
    required String format,
    String? fileId,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
    required double progress,
  }) {
    ref.read(bookStoreProvider.notifier).patchProgress(
          bookId: args.bookId,
          format: format,
          chapterIndex: chapterIndex,
          pageNumber: pageNumber,
          totalPages: totalPages,
          progress: progress,
        );
    unawaited(ref.read(appStorageProvider).saveReadingProgress(
          scopeKey: ref.read(activeScopeKeyProvider),
          bookId: args.bookId,
          format: format,
          progress: progress,
          chapterIndex: chapterIndex,
          pageNumber: pageNumber,
        ));
    _dirtyProgress = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), () {
      unawaited(_flushProgress());
    });
  }

  Future<void> flushProgress() => _flushProgress();

  Future<void> _flushProgress({Object? readerApiOverride}) async {
    if (!_dirtyProgress) return;
    _dirtyProgress = false;
    _saveTimer?.cancel();
    final isPdf = state.mode == ReaderMode.pdf;
    try {
      final api = (readerApiOverride ?? ref.read(readerApiProvider)) as dynamic;
      await api.saveReadingProgress(
            args.bookId,
            format: isPdf ? 'pdf' : 'epub',
            fileId: isPdf ? state.pdfFileId : null,
            chapterIndex: isPdf ? null : state.activeChapterIndex,
            pageNumber: isPdf ? state.activePageNumber : null,
            totalPages: (isPdf && state.totalPages > 0) ? state.totalPages : null,
            progress: state.progress,
          );
    } catch (_) {
      // Progress remains patched in bookStoreProvider and retries on next change.
    }
  }
}

final readingSessionProvider = NotifierProvider.autoDispose
    .family<ReadingSessionController, ReadingSessionState, ReadingSessionArgs>(
  ReadingSessionController.new,
);
