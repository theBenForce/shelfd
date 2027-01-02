import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/book.dart';
import '../domain/reader.dart';
import '../platform/html_frame/html_frame.dart';
import 'book_store.dart';
import 'session_controller.dart';

final requiresNativeMediaCookieProvider =
    Provider<bool>((ref) => requiresNativeMediaCookie);

typedef SeedHtmlAuthCookieFn = Future<void> Function({
  required String serverBaseUrl,
  required String mediaJwt,
});

final seedHtmlAuthCookieProvider =
    Provider<SeedHtmlAuthCookieFn>((ref) => seedHtmlAuthCookie);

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
  final bool isMediaCookieReady;
  final String? mediaCookieError;
  final int mediaCookieEpoch;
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
    this.isMediaCookieReady = true,
    this.mediaCookieError,
    this.mediaCookieEpoch = 0,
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
    bool? isMediaCookieReady,
    String? mediaCookieError,
    bool clearMediaCookieError = false,
    int? mediaCookieEpoch,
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
      isMediaCookieReady: isMediaCookieReady ?? this.isMediaCookieReady,
      mediaCookieError: clearMediaCookieError
          ? null
          : (mediaCookieError ?? this.mediaCookieError),
      mediaCookieEpoch: mediaCookieEpoch ?? this.mediaCookieEpoch,
      chapterError:
          clearChapterError ? null : (chapterError ?? this.chapterError),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      chapterCache: chapterCache ?? this.chapterCache,
    );
  }
}

class ReadingSessionController extends Notifier<ReadingSessionState> {
  static const String _cookieAuthErrorMessage =
      'Unable to authorize book pages. Check your server connection and try again.';

  final ReadingSessionArgs args;
  Timer? _saveTimer;
  Timer? _cookieRefreshTimer;
  Future<bool>? _cookieRefreshInFlight;
  int? _lastAutoRecoveredChapter;
  bool _dirtyProgress = false;
  ({
    String format,
    String? fileId,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
    double progress,
  })? _pendingProgress;
  bool _disposed = false;
  int _chapterSeq = 0;

  ReadingSessionController(this.args);

  @override
  ReadingSessionState build() {
    ref.watch(activeScopeKeyProvider);
    _disposed = false;
    _cookieRefreshInFlight = null;
    _lastAutoRecoveredChapter = null;
    _pendingProgress = null;
    _dirtyProgress = false;
    final readerApi = ref.read(readerApiProvider);
    final needsCookie = ref.read(requiresNativeMediaCookieProvider);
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
      isMediaCookieReady: !needsCookie,
    );
  }

  Future<void> _bootstrap() async {
    try {
      final catalogApi = ref.read(catalogApiProvider);
      final readerApi = ref.read(readerApiProvider);
      final storage = ref.read(appStorageProvider);
      final scopeKey = ref.read(activeScopeKeyProvider);
      final needsCookie = ref.read(requiresNativeMediaCookieProvider);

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
      final minChapter =
          (book.spine.isNotEmpty && book.spine.first.chapterIndex == 0) ? 0 : 1;
      final defaultChapter =
          book.spine.isNotEmpty ? book.spine.first.chapterIndex : minChapter;
      final restoredChapter =
          (args.initialChapter != null && args.initialChapter! >= minChapter)
              ? args.initialChapter!
              : (savedEpub?.chapterIndex != null &&
                      savedEpub!.chapterIndex! >= minChapter
                  ? savedEpub.chapterIndex!
                  : (localEpub?.chapterIndex != null &&
                          localEpub!.chapterIndex! >= minChapter
                      ? localEpub.chapterIndex!
                      : defaultChapter));

      final maxSpine = book.spine.length;
      final initialProgress = savedEpub?.progress ??
          localEpub?.progress ??
          (maxSpine > 0 ? (restoredChapter / maxSpine).clamp(0.0, 1.0) : 0.0);

      if (mode == ReaderMode.fixedLayoutEpub && needsCookie) {
        final results = await Future.wait<Object?>([
          _ensureNativeCookie(book.id, forceRefresh: false),
          readalongFuture,
        ]);
        if (_disposed) return;
        final cookieOk = results[0] == true;
        final manifest = results[1] as ReadalongManifest?;
        state = ReadingSessionState(
          book: book,
          mode: mode,
          activeChapterIndex: restoredChapter,
          readalongManifest: manifest,
          progress: initialProgress,
          isLoading: false,
          isLoadingChapter: false,
          isMediaCookieReady: cookieOk,
          mediaCookieError: cookieOk ? null : _cookieAuthErrorMessage,
          mediaCookieEpoch: cookieOk ? 1 : 0,
        );
        return;
      }

      state = ReadingSessionState(
        book: book,
        mode: mode,
        activeChapterIndex: restoredChapter,
        readalongManifest: null,
        progress: initialProgress,
        isLoading: false,
        isLoadingChapter: mode == ReaderMode.reflowableEpub,
        isMediaCookieReady: true,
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

  Future<bool> _ensureNativeCookie(
    String bookId, {
    required bool forceRefresh,
  }) async {
    if (!forceRefresh && _cookieRefreshInFlight != null) {
      return await _cookieRefreshInFlight!;
    }
    if (forceRefresh && _cookieRefreshInFlight != null) {
      await _cookieRefreshInFlight;
      if (_disposed) return false;
    }

    final completer = Completer<bool>();
    _cookieRefreshInFlight = completer.future;
    try {
      final tokenMgr = ref.read(bookMediaTokenManagerProvider);
      final baseUrl = ref.read(shelfdHttpClientProvider).baseUrl;
      final seedFn = ref.read(seedHtmlAuthCookieProvider);
      if (forceRefresh) {
        tokenMgr.invalidate(bookId);
      }
      final mediaToken = await tokenMgr.getToken(
        bookId,
        ttlSeconds: 3600,
        forceRefresh: forceRefresh,
      );
      if (_disposed) {
        completer.complete(false);
        return false;
      }
      await seedFn(
        serverBaseUrl: baseUrl,
        mediaJwt: mediaToken.token,
      );
      if (_disposed) {
        completer.complete(false);
        return false;
      }
      _cookieRefreshTimer?.cancel();
      final refreshIn = mediaToken.expiresAt
              .toUtc()
              .difference(DateTime.now().toUtc()) -
          const Duration(minutes: 5);
      final delay = refreshIn > const Duration(seconds: 30)
          ? refreshIn
          : const Duration(minutes: 5);
      _cookieRefreshTimer = Timer(delay, () {
        if (!_disposed) {
          unawaited(_ensureNativeCookie(bookId, forceRefresh: true));
        }
      });
      completer.complete(true);
      return true;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      if (identical(_cookieRefreshInFlight, completer.future)) {
        _cookieRefreshInFlight = null;
      }
    }
  }

  Future<void> retryMediaCookie() async {
    final book = state.book;
    if (book == null || _disposed) return;
    _lastAutoRecoveredChapter = null;
    state = state.copyWith(
      isMediaCookieReady: false,
      clearMediaCookieError: true,
    );
    final ok = await _ensureNativeCookie(book.id, forceRefresh: true);
    if (_disposed) return;
    state = state.copyWith(
      isMediaCookieReady: ok,
      mediaCookieError: ok ? null : _cookieAuthErrorMessage,
      clearMediaCookieError: ok,
      mediaCookieEpoch: state.mediaCookieEpoch + (ok ? 1 : 0),
    );
  }

  Future<void> ensureMediaCookieOnResume() async {
    if (!ref.read(requiresNativeMediaCookieProvider) ||
        state.mode != ReaderMode.fixedLayoutEpub ||
        state.book == null ||
        _disposed) {
      return;
    }
    final book = state.book!;
    final tokenMgr = ref.read(bookMediaTokenManagerProvider);
    final ok = await _ensureNativeCookie(
      book.id,
      forceRefresh: !tokenMgr.hasFreshToken(book.id),
    );
    if (_disposed) return;
    if (!state.isMediaCookieReady && ok) {
      state = state.copyWith(
        isMediaCookieReady: true,
        clearMediaCookieError: true,
        mediaCookieEpoch: state.mediaCookieEpoch + 1,
      );
    }
  }

  Future<void> handleFrameAuthError([int statusCode = 401]) async {
    final book = state.book;
    if (book == null ||
        !ref.read(requiresNativeMediaCookieProvider) ||
        _disposed) {
      return;
    }
    if (_lastAutoRecoveredChapter == state.activeChapterIndex) {
      state = state.copyWith(
        isMediaCookieReady: false,
        mediaCookieError:
            'Book authorization expired or was rejected by the server. Tap Retry to re-authorize.',
      );
      return;
    }
    _lastAutoRecoveredChapter = state.activeChapterIndex;
    final ok = await _ensureNativeCookie(book.id, forceRefresh: true);
    if (_disposed) return;
    if (ok) {
      state = state.copyWith(
        isMediaCookieReady: true,
        clearMediaCookieError: true,
        mediaCookieEpoch: state.mediaCookieEpoch + 1,
      );
    } else {
      state = state.copyWith(
        isMediaCookieReady: false,
        mediaCookieError: _cookieAuthErrorMessage,
      );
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
    final minChapter =
        (book.spine.isNotEmpty && book.spine.first.chapterIndex == 0) ? 0 : 1;
    final clampedIndex = chapterIndex < minChapter ? minChapter : chapterIndex;
    if (clampedIndex != state.activeChapterIndex) {
      _lastAutoRecoveredChapter = null;
    }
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
    _pendingProgress = (
      format: format,
      fileId: fileId,
      chapterIndex: chapterIndex,
      pageNumber: pageNumber,
      totalPages: totalPages,
      progress: progress,
    );
    _dirtyProgress = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), () {
      unawaited(_flushProgress());
    });
  }

  Future<void> flushProgress() => _flushProgress();

  Future<void> _flushProgress({Object? readerApiOverride}) async {
    final pending = _pendingProgress;
    if (!_dirtyProgress || pending == null) return;
    _dirtyProgress = false;
    _pendingProgress = null;
    _saveTimer?.cancel();
    final isPdf = pending.format == 'pdf';
    try {
      final api = (readerApiOverride ?? ref.read(readerApiProvider)) as dynamic;
      await api.saveReadingProgress(
            args.bookId,
            format: pending.format,
            fileId: isPdf ? pending.fileId : null,
            chapterIndex: isPdf ? null : pending.chapterIndex,
            pageNumber: isPdf ? pending.pageNumber : null,
            totalPages: (isPdf && (pending.totalPages ?? 0) > 0)
                ? pending.totalPages
                : null,
            progress: pending.progress,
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
