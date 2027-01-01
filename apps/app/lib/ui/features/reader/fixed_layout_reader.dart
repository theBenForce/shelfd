import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../data/models/book.dart';
import '../../../data/repositories/reader_repository.dart';
import '../../../platform/wake_lock.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../core/typography.dart';
import '../../state/providers.dart';
import '../audiobook/widgets/cast_device_sheet.dart';
import '../recap/previously_on_sheet.dart';
import 'html_view.dart';

enum SpreadMode {
  auto,
  twoPage,
  singlePage,
}

class FixedSpread {
  final int spreadIndex;
  final SpineItem? leftPage;
  final SpineItem rightPage;
  final bool isSingle;
  final bool isGatefold;

  const FixedSpread({
    required this.spreadIndex,
    this.leftPage,
    required this.rightPage,
    required this.isSingle,
    this.isGatefold = false,
  });

  String get label {
    if (isSingle) {
      final idx = rightPage.chapterIndex > 0 ? rightPage.chapterIndex : spreadIndex + 1;
      return 'Page $idx';
    }
    final leftIdx = leftPage!.chapterIndex > 0 ? leftPage!.chapterIndex : spreadIndex * 2;
    final rightIdx = rightPage.chapterIndex > 0 ? rightPage.chapterIndex : leftIdx + 1;
    return 'Pages $leftIdx–$rightIdx';
  }

  bool containsChapter(dynamic identifier) {
    if (identifier == null) return false;
    final idStr = identifier.toString();
    if (rightPage.id == idStr || rightPage.chapterIndex.toString() == idStr) return true;
    if (leftPage != null && (leftPage!.id == idStr || leftPage!.chapterIndex.toString() == idStr)) return true;
    return false;
  }

  bool containsChapterIndex(int chapterIndex, List<SpineItem> spine) {
    if (chapterIndex <= 0) return false;
    if (rightPage.chapterIndex == chapterIndex) return true;
    if (leftPage != null && leftPage!.chapterIndex == chapterIndex) return true;
    final rightPos = spine.indexOf(rightPage);
    if (rightPos >= 0 && (rightPos + 1) == chapterIndex) return true;
    if (leftPage != null) {
      final leftPos = spine.indexOf(leftPage!);
      if (leftPos >= 0 && (leftPos + 1) == chapterIndex) return true;
    }
    return false;
  }
}

class FixedLayoutReader extends ConsumerStatefulWidget {
  final Book book;
  final dynamic initialChapterIdentifier;
  final VoidCallback? onClose;
  final ReadalongManifest? initialReadalongManifest;

  const FixedLayoutReader({
    super.key,
    required this.book,
    this.initialChapterIdentifier,
    this.onClose,
    this.initialReadalongManifest,
  });

  @override
  ConsumerState<FixedLayoutReader> createState() => _FixedLayoutReaderState();
}

class _FixedLayoutReaderState extends ConsumerState<FixedLayoutReader>
    with WidgetsBindingObserver {
  SpreadMode _spreadMode = SpreadMode.auto;
  int _currentSpreadIndex = 0;
  final FocusNode _focusNode = FocusNode();
  bool _controlsVisible = true;
  ReadalongManifest? _readalongManifest;
  ReadalongSegment? _activeSegment;
  bool _autoTurnPages = true;
  late bool _cookieReady;
  String? _cookieError;
  Timer? _mediaTokenRefreshTimer;

  String? _lastHighlightedViewKey;
  String? _lastHighlightedFragmentId;
  bool? _lastHighlightedPlaying;
  final Map<String, Size> _detectedPageSizes = <String, Size>{};
  ScreenWakeLock? _wakeLock;
  bool _wakeLockActive = false;
  double _horizontalDragDelta = 0.0;
  Timer? _progressDebounce;
  bool _hasDirtyProgress = false;
  double _pendingProgress = 0.0;
  int? _pendingChapterIndex;
  ReaderRepository? _readerRepo;
  bool _isScrubbingSlider = false;
  bool _userSelectedSpread = false;
  int _seekSeq = 0;
  bool _seekInFlight = false;
  double? _pendingSeekTargetSec;
  DateTime? _pendingSeekExpiresAt;

  void _flushEpubProgressSync() {
    if (!_hasDirtyProgress) return;
    _hasDirtyProgress = false;
    _progressDebounce?.cancel();
    final readerRepo = _readerRepo;
    if (readerRepo == null) return;
    unawaited(
      readerRepo
          .saveReadingProgress(
            widget.book.id,
            format: 'epub',
            chapterIndex: _pendingChapterIndex,
            progress: _pendingProgress,
          )
          .then<void>((_) {}, onError: (_) {}),
    );
  }

  bool get _hasReadalong =>
      widget.book.canReadAlong ||
      (_readalongManifest?.hasReadalong ?? false) ||
      (_readalongManifest?.segments.isNotEmpty ?? false);

  void _syncWakeLock(AudioPlayerState audioState) {
    final shouldKeepAwake =
        audioState.book?.id == widget.book.id && audioState.isPlaying;
    if (_wakeLockActive == shouldKeepAwake) return;
    _wakeLockActive = shouldKeepAwake;
    unawaited(_wakeLock?.setEnabled(shouldKeepAwake));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    _wakeLock = ref.read(screenWakeLockProvider);
    _readerRepo = ref.read(readerRepositoryProvider);
    _readalongManifest = widget.initialReadalongManifest;
    _cookieReady = !requiresNativeMediaCookie;
    _resolveInitialSpread();
    _syncWakeLock(ref.read(audioPlayerProvider));
    if (!_cookieReady) {
      Future.microtask(_prepareNativeMediaCookie);
    }
    Future.microtask(_loadReadalongManifest);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _flushEpubProgressSync();
    }
  }

  Future<void> _prepareNativeMediaCookie() async {
    _mediaTokenRefreshTimer?.cancel();
    if (mounted && _cookieError != null) {
      setState(() {
        _cookieError = null;
      });
    }
    try {
      final apiService = ref.read(apiServiceProvider);
      final mediaToken = await apiService.mintBookMediaToken(widget.book.id);
      await seedHtmlAuthCookie(
        serverBaseUrl: apiService.baseUrl,
        mediaJwt: mediaToken.token,
      );
      final refreshIn = mediaToken.expiresAt
              .toUtc()
              .difference(DateTime.now().toUtc()) -
          const Duration(minutes: 5);
      final clampedRefresh = refreshIn > const Duration(minutes: 1)
          ? refreshIn
          : const Duration(minutes: 55);
      _mediaTokenRefreshTimer = Timer(clampedRefresh, () {
        if (mounted) {
          _prepareNativeMediaCookie();
        }
      });
      if (mounted) {
        setState(() {
          _cookieReady = true;
          _cookieError = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cookieReady = false;
          _cookieError =
              'Unable to authorize book media. Check your server connection and try again.';
        });
      }
    }
  }

  static String _normalizeHref(String raw) {
    var s = raw.trim().replaceAll('\\', '/');
    final hashIdx = s.indexOf('#');
    if (hashIdx >= 0) {
      s = s.substring(0, hashIdx);
    }
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    return s.toLowerCase();
  }

  String _pageViewKey(SpineItem page) {
    return 'fixed_${widget.book.id}_${page.chapterIndex}';
  }

  SpineItem? _findPageForSegment(ReadalongSegment? seg) {
    if (seg == null) return null;
    final spine = widget.book.spine;
    if (spine.isEmpty) return null;

    final segHref = _normalizeHref(seg.chapterHref);
    if (segHref.isNotEmpty) {
      for (final item in spine) {
        final itemHref = _normalizeHref(item.href ?? '');
        if (itemHref.isNotEmpty && itemHref == segHref) {
          return item;
        }
      }
      final segBase = segHref.split('/').last;
      if (segBase.isNotEmpty) {
        final baseMatches = spine.where((item) {
          final itemHref = _normalizeHref(item.href ?? '');
          return itemHref.isNotEmpty && itemHref.split('/').last == segBase;
        }).toList();
        if (baseMatches.length == 1) {
          return baseMatches.first;
        }
      }
    }

    if (seg.chapterIndex > 0) {
      for (final item in spine) {
        if (item.chapterIndex == seg.chapterIndex) {
          return item;
        }
      }
      if (seg.chapterIndex - 1 < spine.length) {
        return spine[seg.chapterIndex - 1];
      }
    }
    return null;
  }

  bool _segmentMatchesPage(ReadalongSegment seg, SpineItem page) {
    final segHref = _normalizeHref(seg.chapterHref);
    final pageHref = _normalizeHref(page.href ?? '');
    if (segHref.isNotEmpty && pageHref.isNotEmpty) {
      if (segHref == pageHref) return true;
      final segBase = segHref.split('/').last;
      final pageBase = pageHref.split('/').last;
      if (segBase.isNotEmpty && segBase == pageBase) {
        final baseMatches = widget.book.spine.where((item) {
          final itemHref = _normalizeHref(item.href ?? '');
          return itemHref.isNotEmpty && itemHref.split('/').last == segBase;
        }).length;
        return baseMatches == 1;
      }
      return false;
    }
    if (seg.chapterIndex > 0) {
      if (page.chapterIndex == seg.chapterIndex) return true;
      if (page.chapterIndex <= 0) {
        final idx = widget.book.spine.indexOf(page);
        if (idx >= 0 && (idx + 1) == seg.chapterIndex) return true;
      }
    }
    return false;
  }

  ReadalongSegment? _firstSegmentForPage(SpineItem page) {
    final manifest = _readalongManifest;
    if (manifest == null || manifest.segments.isEmpty) return null;
    for (final seg in manifest.segments) {
      if (_segmentMatchesPage(seg, page)) {
        return seg;
      }
    }
    return null;
  }

  ReadalongSegment? _firstSegmentForSpread(FixedSpread spread) {
    if (spread.leftPage != null) {
      final leftSeg = _firstSegmentForPage(spread.leftPage!);
      if (leftSeg != null) return leftSeg;
    }
    return _firstSegmentForPage(spread.rightPage);
  }

  Duration _segmentStartDuration(ReadalongSegment seg) {
    var beginMs = (seg.globalBegin * 1000.0).ceil();
    final endMs = (seg.globalEnd * 1000.0).floor();
    if (seg.globalEnd > seg.globalBegin && beginMs >= endMs) {
      beginMs = (seg.globalBegin * 1000.0).round();
    }
    if (beginMs < 0) beginMs = 0;
    return Duration(milliseconds: beginMs);
  }

  ({ReadalongSegment? segment, Duration? position}) _resolveSeekTargetForSpread(
    int spreadIndex,
    List<FixedSpread> spreads,
  ) {
    final manifest = _readalongManifest;
    if (manifest == null ||
        manifest.segments.isEmpty ||
        spreadIndex < 0 ||
        spreadIndex >= spreads.length) {
      return (segment: null, position: null);
    }

    final directSeg = _firstSegmentForSpread(spreads[spreadIndex]);
    if (directSeg != null) {
      return (segment: directSeg, position: _segmentStartDuration(directSeg));
    }

    ReadalongSegment? prevSeg;
    for (int i = spreadIndex - 1; i >= 0 && prevSeg == null; i--) {
      final s = spreads[i];
      final pages = <SpineItem>[s.rightPage, if (s.leftPage != null) s.leftPage!];
      for (final page in pages) {
        for (int j = manifest.segments.length - 1; j >= 0; j--) {
          final seg = manifest.segments[j];
          if (_segmentMatchesPage(seg, page)) {
            prevSeg = seg;
            break;
          }
        }
        if (prevSeg != null) break;
      }
    }

    ReadalongSegment? nextSeg;
    for (int i = spreadIndex + 1; i < spreads.length && nextSeg == null; i++) {
      nextSeg = _firstSegmentForSpread(spreads[i]);
    }

    if (prevSeg == null && nextSeg != null) {
      return (segment: null, position: Duration.zero);
    }
    if (prevSeg != null && nextSeg != null) {
      if (nextSeg.globalBegin > prevSeg.globalEnd) {
        return (
          segment: null,
          position: Duration(milliseconds: (prevSeg.globalEnd * 1000.0).ceil()),
        );
      }
      return (segment: nextSeg, position: _segmentStartDuration(nextSeg));
    }
    return (segment: null, position: null);
  }

  @override
  void didUpdateWidget(covariant FixedLayoutReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.id != widget.book.id) {
      _detectedPageSizes.clear();
      if (requiresNativeMediaCookie) {
        _cookieReady = false;
        Future.microtask(_prepareNativeMediaCookie);
      }
    }
    if (widget.initialReadalongManifest != null && _readalongManifest == null) {
      _readalongManifest = widget.initialReadalongManifest;
      final audioState = ref.read(audioPlayerProvider);
      if (audioState.book?.id == widget.book.id && audioState.status != AudioPlaybackStatus.idle) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            final latestAudio = ref.read(audioPlayerProvider);
            _onAudioStateChanged(
              latestAudio,
              forceSyncSpread: widget.initialChapterIdentifier == null && !latestAudio.isAtEnd,
            );
          }
        });
      }
    }
  }

  Future<void> _loadReadalongManifest() async {
    final initialAudio = ref.read(audioPlayerProvider);
    if (initialAudio.book?.id == widget.book.id && initialAudio.status != AudioPlaybackStatus.idle) {
      final notifier = ref.read(audioPlayerProvider.notifier);
      notifier.setPlaybackMode(AudioPlaybackMode.readalong);
      notifier.syncBookMetadata(widget.book);
    }

    if (_readalongManifest != null) {
      if (mounted) {
        final audioState = ref.read(audioPlayerProvider);
        if (audioState.book?.id == widget.book.id && audioState.status != AudioPlaybackStatus.idle) {
          _onAudioStateChanged(
            audioState,
            forceSyncSpread: widget.initialChapterIdentifier == null && !audioState.isAtEnd,
          );
        }
      }
      return;
    }
    try {
      final manifest = await ref.read(bookRepositoryProvider).getBookReadalong(widget.book.id);
      if (mounted && (manifest.hasReadalong || manifest.segments.isNotEmpty)) {
        setState(() {
          _readalongManifest = manifest;
        });
        final audioState = ref.read(audioPlayerProvider);
        if (audioState.book?.id == widget.book.id && audioState.status != AudioPlaybackStatus.idle) {
          _onAudioStateChanged(
            audioState,
            forceSyncSpread: widget.initialChapterIdentifier == null && !audioState.isAtEnd,
          );
        }
      }
    } catch (_) {}
  }

  void _emitDeduplicatedHighlight({
    String? targetViewKey,
    required String bookId,
    String? chapterHref,
    required String fragmentId,
    required String activeClass,
    required String playbackActiveClass,
    required bool playing,
  }) {
    if (_lastHighlightedViewKey == targetViewKey &&
        _lastHighlightedFragmentId == fragmentId &&
        _lastHighlightedPlaying == playing) {
      return;
    }
    _lastHighlightedViewKey = targetViewKey;
    _lastHighlightedFragmentId = fragmentId;
    _lastHighlightedPlaying = playing;
    highlightHtmlFrame(
      targetViewKey: targetViewKey,
      bookId: bookId,
      chapterHref: chapterHref,
      fragmentId: fragmentId,
      activeClass: activeClass,
      playbackActiveClass: playbackActiveClass,
      playing: playing,
    );
  }

  void _jumpToStartSpread() {
    final spreads = _currentSpreads;
    if (spreads.isEmpty) return;
    var targetIdx = 0;
    final firstSeg = _readalongManifest?.segmentAt(0.0);
    if (firstSeg != null) {
      final targetPage = _findPageForSegment(firstSeg);
      final idx = spreads.indexWhere(
        (s) => targetPage != null && targetPage.id.isNotEmpty
            ? s.containsChapter(targetPage.id)
            : s.containsChapterIndex(firstSeg.chapterIndex, widget.book.spine),
      );
      if (idx >= 0) {
        targetIdx = idx;
      }
    }
    if (targetIdx != _currentSpreadIndex) {
      _goToSpread(targetIdx, spreads.length);
    }
  }

  Future<void> _seekAudioToPosition({
    required Duration targetPosition,
    ReadalongSegment? targetSegment,
    required bool autoPlayIfPaused,
    required bool loadIfIdle,
  }) async {
    final audioState = ref.read(audioPlayerProvider);
    final notifier = ref.read(audioPlayerProvider.notifier);
    final isLoaded = audioState.book?.id == widget.book.id &&
        audioState.status != AudioPlaybackStatus.idle &&
        audioState.status != AudioPlaybackStatus.error;
    if (!isLoaded && !loadIfIdle) {
      return;
    }

    notifier.setPlaybackMode(AudioPlaybackMode.readalong);
    notifier.syncBookMetadata(widget.book);

    _activeSegment = targetSegment;
    final manifest = _readalongManifest;
    final activeClass = manifest?.activeClass ?? '-epub-media-overlay-active';
    final playbackActiveClass =
        manifest?.playbackActiveClass ?? '-epub-media-overlay-playing';
    if (targetSegment != null) {
      final targetPage = _findPageForSegment(targetSegment);
      final targetViewKey = targetPage != null ? _pageViewKey(targetPage) : null;
      final effectiveChapterHref = (targetPage?.href?.isNotEmpty ?? false)
          ? targetPage!.href!
          : targetSegment.chapterHref;
      _emitDeduplicatedHighlight(
        targetViewKey: targetViewKey,
        bookId: widget.book.id,
        chapterHref: effectiveChapterHref,
        fragmentId: targetSegment.fragmentId,
        activeClass: activeClass,
        playbackActiveClass: playbackActiveClass,
        playing: autoPlayIfPaused || audioState.isPlaying,
      );
    } else {
      _emitDeduplicatedHighlight(
        bookId: widget.book.id,
        fragmentId: '',
        activeClass: activeClass,
        playbackActiveClass: playbackActiveClass,
        playing: autoPlayIfPaused || audioState.isPlaying,
      );
    }

    final seq = ++_seekSeq;
    _seekInFlight = true;
    _pendingSeekTargetSec = targetPosition.inMilliseconds / 1000.0;
    _pendingSeekExpiresAt = DateTime.now().add(const Duration(milliseconds: 800));

    try {
      if (!isLoaded) {
        await notifier.loadBook(
          widget.book,
          initialPosition: targetPosition.inMilliseconds / 1000.0,
          autoPlay: autoPlayIfPaused,
          audioTracks: manifest?.audioTracks,
        );
      } else {
        await notifier.seek(targetPosition);
        if (autoPlayIfPaused && !ref.read(audioPlayerProvider).isPlaying) {
          await notifier.play(restartIfAtEnd: false);
        }
      }
    } finally {
      if (mounted && seq == _seekSeq) {
        _seekInFlight = false;
        _pendingSeekExpiresAt =
            DateTime.now().add(const Duration(milliseconds: 500));
        _onAudioStateChanged(ref.read(audioPlayerProvider));
      }
    }
  }

  void _onAudioStateChanged(
    AudioPlayerState audioState, {
    AudioPlayerState? previousState,
    bool forceSyncSpread = false,
  }) {
    _syncWakeLock(audioState);
    if ((_isScrubbingSlider || _seekInFlight) && !forceSyncSpread) {
      return;
    }
    if (audioState.book?.id != widget.book.id) {
      if (_activeSegment != null) {
        _activeSegment = null;
        _emitDeduplicatedHighlight(
          bookId: widget.book.id,
          fragmentId: '',
          activeClass: _readalongManifest?.activeClass ?? '-epub-media-overlay-active',
          playbackActiveClass: _readalongManifest?.playbackActiveClass ?? '-epub-media-overlay-playing',
          playing: false,
        );
      }
      return;
    }
    final manifest = _readalongManifest;
    if (manifest == null || manifest.segments.isEmpty) return;

    final posSec = audioState.position.inMilliseconds / 1000.0;
    if (_pendingSeekTargetSec != null && !forceSyncSpread) {
      final delta = posSec - _pendingSeekTargetSec!;
      final expired = _pendingSeekExpiresAt == null ||
          DateTime.now().isAfter(_pendingSeekExpiresAt!);
      if (delta >= -0.005 || expired) {
        _pendingSeekTargetSec = null;
        _pendingSeekExpiresAt = null;
      } else if (delta >= -0.25) {
        return;
      } else {
        _pendingSeekTargetSec = null;
        _pendingSeekExpiresAt = null;
      }
    }

    final seg = manifest.segmentAt(posSec);
    _activeSegment = seg;

    final targetPage = _findPageForSegment(seg);
    final targetViewKey = targetPage != null ? _pageViewKey(targetPage) : null;
    final effectiveChapterHref = (targetPage?.href?.isNotEmpty ?? false)
        ? targetPage!.href!
        : (seg?.chapterHref ?? '');

    if (((_autoTurnPages && audioState.isPlaying) || forceSyncSpread) &&
        seg != null &&
        seg.chapterIndex > 0) {
      final spreads = _currentSpreads;
      if (spreads.isNotEmpty && _currentSpreadIndex < spreads.length) {
        final curSpread = spreads[_currentSpreadIndex];
        final onCurrentSpread = targetPage != null && targetPage.id.isNotEmpty
            ? curSpread.containsChapter(targetPage.id)
            : curSpread.containsChapterIndex(seg.chapterIndex, widget.book.spine);
        if (!onCurrentSpread) {
          final targetIdx = spreads.indexWhere(
            (s) => targetPage != null && targetPage.id.isNotEmpty
                ? s.containsChapter(targetPage.id)
                : s.containsChapterIndex(seg.chapterIndex, widget.book.spine),
          );
          if (targetIdx >= 0 && targetIdx != _currentSpreadIndex) {
            _goToSpread(targetIdx, spreads.length);
          }
        }
      }
    } else if (_autoTurnPages &&
        audioState.isPlaying &&
        seg == null &&
        audioState.position <= const Duration(milliseconds: 500) &&
        _currentSpreadIndex > 0 &&
        (previousState == null ||
            previousState.book?.id != widget.book.id ||
            !previousState.isPlaying ||
            previousState.isAtEnd)) {
      _jumpToStartSpread();
    }

    final resolvedFragment =
        seg != null && (targetPage != null || widget.book.spine.isEmpty)
            ? seg.fragmentId
            : '';
    _emitDeduplicatedHighlight(
      targetViewKey: targetViewKey,
      bookId: widget.book.id,
      chapterHref: effectiveChapterHref,
      fragmentId: resolvedFragment,
      activeClass: manifest.activeClass,
      playbackActiveClass: manifest.playbackActiveClass,
      playing: audioState.isPlaying,
    );
  }

  Future<void> _handleReadalongClick(
    String fragmentId, {
    double? pageRelX,
    bool isSinglePage = true,
    bool isLeftPage = false,
    SpineItem? page,
    List<String>? candidateFragmentIds,
  }) async {
    final manifest = _readalongManifest;
    final candidates = <String>[];
    final seen = <String>{};
    if (candidateFragmentIds != null) {
      for (final raw in candidateFragmentIds) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty && seen.add(trimmed)) {
          candidates.add(trimmed);
        }
      }
    }
    final primaryTrimmed = fragmentId.trim();
    if (primaryTrimmed.isNotEmpty && seen.add(primaryTrimmed)) {
      candidates.add(primaryTrimmed);
    }

    if (manifest == null || manifest.segments.isEmpty || candidates.isEmpty) {
      if (pageRelX != null) {
        _handlePageTap(pageRelX, isSinglePage: isSinglePage, isLeftPage: isLeftPage);
      } else {
        _toggleControls();
      }
      return;
    }

    ReadalongSegment? matched;
    if (page != null) {
      for (final cid in candidates) {
        for (final seg in manifest.segments) {
          if (seg.fragmentId == cid && _segmentMatchesPage(seg, page)) {
            matched = seg;
            break;
          }
        }
        if (matched != null) break;
      }
    } else if (_currentSpreads.isNotEmpty &&
        _currentSpreadIndex < _currentSpreads.length) {
      final curSpread = _currentSpreads[_currentSpreadIndex];
      for (final cid in candidates) {
        for (final seg in manifest.segments) {
          if (seg.fragmentId == cid &&
              (curSpread.leftPage != null &&
                      _segmentMatchesPage(seg, curSpread.leftPage!) ||
                  _segmentMatchesPage(seg, curSpread.rightPage))) {
            matched = seg;
            break;
          }
        }
        if (matched != null) break;
      }
    }
    if (matched == null && widget.book.spine.isEmpty) {
      for (final cid in candidates) {
        for (final seg in manifest.segments) {
          if (seg.fragmentId == cid) {
            matched = seg;
            break;
          }
        }
        if (matched != null) break;
      }
    }

    if (matched == null) {
      if (pageRelX != null) {
        _handlePageTap(pageRelX, isSinglePage: isSinglePage, isLeftPage: isLeftPage);
      } else {
        _toggleControls();
      }
      return;
    }

    await _seekAudioToPosition(
      targetPosition: _segmentStartDuration(matched),
      targetSegment: matched,
      autoPlayIfPaused: true,
      loadIfIdle: true,
    );
  }

  void _switchToAudiobook(BuildContext context) {
    ref.read(audioPlayerProvider.notifier).setPlaybackMode(AudioPlaybackMode.audiobook);
    final target = '/books/${widget.book.id}/listen';
    if (context.canPop()) {
      context.pushReplacement(target);
    } else {
      context.go(target);
    }
  }

  Future<void> _toggleReadalongPlayback() async {
    final audioState = ref.read(audioPlayerProvider);
    final notifier = ref.read(audioPlayerProvider.notifier);
    notifier.setPlaybackMode(AudioPlaybackMode.readalong);
    notifier.syncBookMetadata(widget.book);
    if (audioState.book?.id != widget.book.id ||
        audioState.status == AudioPlaybackStatus.idle ||
        audioState.status == AudioPlaybackStatus.error) {
      double? initialPos;
      if (_currentSpreads.isNotEmpty && _currentSpreadIndex < _currentSpreads.length) {
        final curSpread = _currentSpreads[_currentSpreadIndex];
        final firstSeg = _firstSegmentForSpread(curSpread);
        if (firstSeg != null && (firstSeg.globalBegin > 0 || _userSelectedSpread)) {
          initialPos = _segmentStartDuration(firstSeg).inMilliseconds / 1000.0;
        } else if (firstSeg == null && _userSelectedSpread) {
          final target =
              _resolveSeekTargetForSpread(_currentSpreadIndex, _currentSpreads);
          if (target.position != null) {
            initialPos = target.position!.inMilliseconds / 1000.0;
          }
        }
      }
      if (initialPos != null &&
          !_userSelectedSpread &&
          _currentSpreads.isNotEmpty &&
          _currentSpreadIndex == _currentSpreads.length - 1) {
        final durSec = _readalongManifest?.durationSeconds ?? widget.book.durationSeconds;
        if (durSec != null &&
            durSec > 0 &&
            AudioPlayerState.isPositionAtEnd(
              Duration(milliseconds: (initialPos * 1000).round()),
              Duration(milliseconds: (durSec * 1000).round()),
            )) {
          initialPos = null;
        }
      }
      await notifier.loadBook(
        widget.book,
        initialPosition: initialPos,
        autoPlay: true,
        audioTracks: _readalongManifest?.audioTracks,
      );
    } else {
      final wasAtEnd = !audioState.isPlaying && audioState.isAtEnd;
      if (wasAtEnd) {
        _jumpToStartSpread();
      }
      await notifier.togglePlayPause();
    }
  }

  void _toggleControls() {
    setState(() {
      _controlsVisible = !_controlsVisible;
    });
  }

  void _goToNextSpread() {
    if (_currentSpreadIndex < _currentSpreads.length - 1) {
      _goToSpread(
        _currentSpreadIndex + 1,
        _currentSpreads.length,
        syncAudio: _autoTurnPages,
        userInitiated: true,
      );
    }
  }

  void _goToPrevSpread() {
    if (_currentSpreadIndex > 0) {
      _goToSpread(
        _currentSpreadIndex - 1,
        _currentSpreads.length,
        syncAudio: _autoTurnPages,
        userInitiated: true,
      );
    }
  }

  void _handleNormalizedTap(double normalizedX) {
    if (normalizedX < 0.25) {
      _goToPrevSpread();
    } else if (normalizedX > 0.75) {
      _goToNextSpread();
    } else {
      _toggleControls();
    }
  }

  void _handlePageTap(
    double pageRelX, {
    required bool isSinglePage,
    required bool isLeftPage,
  }) {
    final clamped = pageRelX.clamp(0.0, 1.0);
    if (isSinglePage) {
      _handleNormalizedTap(clamped);
    } else if (isLeftPage) {
      _handleNormalizedTap(clamped * 0.5);
    } else {
      _handleNormalizedTap(0.5 + clamped * 0.5);
    }
  }

  void _handleSwipeDelta(int delta) {
    if (delta > 0) {
      _goToNextSpread();
    } else if (delta < 0) {
      _goToPrevSpread();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushEpubProgressSync();
    _progressDebounce?.cancel();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    if (_wakeLockActive) {
      _wakeLockActive = false;
      unawaited(_wakeLock?.setEnabled(false));
    }
    _mediaTokenRefreshTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  void _resolveInitialSpread() {
    final spine = widget.book.spine;
    if (spine.isEmpty) return;

    final spreads = _getSpreads(allowTwoPage: true);
    if (widget.initialChapterIdentifier != null) {
      final matchIdx = spreads.indexWhere((s) => s.containsChapter(widget.initialChapterIdentifier));
      if (matchIdx >= 0) {
        _currentSpreadIndex = matchIdx;
        return;
      }
    }
    _currentSpreadIndex = 0;
  }

  List<FixedSpread> _getSpreads({required bool allowTwoPage}) {
    final spine = widget.book.spine;
    if (spine.isEmpty) return [];

    if (!allowTwoPage) {
      return List.generate(
        spine.length,
        (i) => FixedSpread(
          spreadIndex: i,
          rightPage: spine[i],
          isSingle: true,
          isGatefold: spine[i].isGatefold,
        ),
      );
    }

    final spreads = <FixedSpread>[];
    // Cover is always standalone recto (Page 1 / Index 0)
    spreads.add(FixedSpread(
      spreadIndex: 0,
      rightPage: spine[0],
      isSingle: true,
      isGatefold: spine[0].isGatefold,
    ));

    int i = 1;
    while (i < spine.length) {
      final current = spine[i];
      if (current.isGatefold) {
        spreads.add(FixedSpread(
          spreadIndex: spreads.length,
          rightPage: current,
          isSingle: true,
          isGatefold: true,
        ));
        i++;
        continue;
      }

      if (i + 1 < spine.length) {
        final next = spine[i + 1];
        if (next.isGatefold) {
          spreads.add(FixedSpread(
            spreadIndex: spreads.length,
            rightPage: current,
            isSingle: true,
          ));
          i++;
        } else {
          spreads.add(FixedSpread(
            spreadIndex: spreads.length,
            leftPage: current,
            rightPage: next,
            isSingle: false,
          ));
          i += 2;
        }
      } else {
        spreads.add(FixedSpread(
          spreadIndex: spreads.length,
          rightPage: current,
          isSingle: true,
        ));
        i++;
      }
    }

    return spreads;
  }

  void _goToSpread(
    int index,
    int totalSpreads, {
    bool syncAudio = false,
    bool userInitiated = false,
  }) {
    if (index < 0 || index >= totalSpreads) return;
    if (userInitiated) {
      _userSelectedSpread = true;
    }
    if (index != _currentSpreadIndex) {
      setState(() {
        _currentSpreadIndex = index;
      });
      _saveProgress(index, totalSpreads);
    }
    if (syncAudio &&
        _hasReadalong &&
        _readalongManifest != null &&
        _readalongManifest!.segments.isNotEmpty &&
        index < _currentSpreads.length) {
      final target = _resolveSeekTargetForSpread(index, _currentSpreads);
      if (target.position != null) {
        unawaited(
          _seekAudioToPosition(
            targetPosition: target.position!,
            targetSegment: target.segment,
            autoPlayIfPaused: false,
            loadIfIdle: false,
          ),
        );
      }
    }
  }

  void _saveProgress(int index, int totalSpreads) {
    if (totalSpreads <= 0) return;
    final progress = ((index + 1) / totalSpreads).clamp(0.0, 1.0);
    ref.read(readerRepositoryProvider).updateProgress(widget.book.id, progress);
    final spreads = _currentSpreads;
    final chapterIndex = (index >= 0 && index < spreads.length)
        ? spreads[index].rightPage.chapterIndex
        : null;
    _pendingProgress = progress;
    _pendingChapterIndex = chapterIndex;
    _hasDirtyProgress = true;
    _progressDebounce?.cancel();
    _progressDebounce =
        Timer(const Duration(seconds: 3), _flushEpubProgressSync);
  }

  String _buildPageUrl(SpineItem page) {
    final apiService = ref.read(apiServiceProvider);
    final baseUrl = apiService.baseUrl;
    final cleanBase = (baseUrl.isNotEmpty && baseUrl.endsWith('/'))
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final identifier = page.id.isNotEmpty ? page.id : page.chapterIndex;
    if (cleanBase.isNotEmpty) {
      return '$cleanBase/api/v1/books/${widget.book.id}/chapters/$identifier/html?fit=scale';
    }
    return '/api/v1/books/${widget.book.id}/chapters/$identifier/html?fit=scale';
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final spreads = _currentSpreads;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      if (_currentSpreadIndex > 0) {
        _goToSpread(
          _currentSpreadIndex - 1,
          spreads.length,
          syncAudio: _autoTurnPages,
          userInitiated: true,
        );
        return KeyEventResult.handled;
      }
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.space) {
      if (_currentSpreadIndex < spreads.length - 1) {
        _goToSpread(
          _currentSpreadIndex + 1,
          spreads.length,
          syncAudio: _autoTurnPages,
          userInitiated: true,
        );
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  List<FixedSpread> _currentSpreads = const [];

  @override
  Widget build(BuildContext context) {
    ref.listen<AudioPlayerState>(audioPlayerProvider, (prev, next) {
      _onAudioStateChanged(next, previousState: prev);
    });
    final audioState = ref.watch(audioPlayerProvider);
    final isThisBookPlaying =
        audioState.book?.id == widget.book.id && audioState.isPlaying;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;
        final screenHeight = constraints.maxHeight;

        final isWide = screenWidth >= 900 && screenWidth > screenHeight;
        final bool allowTwoPage;
        switch (_spreadMode) {
          case SpreadMode.auto:
            allowTwoPage = isWide;
            break;
          case SpreadMode.twoPage:
            allowTwoPage = true;
            break;
          case SpreadMode.singlePage:
            allowTwoPage = false;
            break;
        }

        final spreads = _getSpreads(allowTwoPage: allowTwoPage);
        _currentSpreads = spreads;

        if (_currentSpreadIndex >= spreads.length) {
          _currentSpreadIndex = max(0, spreads.length - 1);
        }

        final currentSpread = spreads.isNotEmpty ? spreads[_currentSpreadIndex] : null;
        final colors = ShelfdColors.of(context);
        final isCompactHeader = screenWidth < 640;
        final topBarHeight = (isCompactHeader && _hasReadalong) ? 96.0 : 60.0;
        final mediaPadding = MediaQuery.paddingOf(context);
        final topSafePadding = mediaPadding.top;
        final bottomSafePadding = mediaPadding.bottom;

        return Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Scaffold(
            backgroundColor: colors.background,
            body: Stack(
              children: [
                // Stage / Reading Viewport (true edge-to-edge full screen)
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, stageConstraints) {
                      final stageWidth = stageConstraints.maxWidth;
                      final stageHeight = stageConstraints.maxHeight;
                      if (currentSpread == null) {
                        return Center(
                          child: Text(
                            'No pages found',
                            style: AppTypography.bodySans(color: colors.mutedInk),
                          ),
                        );
                      }
                      return GestureDetector(
                        key: const Key('fixed-layout-stage-gesture'),
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) {
                          if (stageWidth > 0) {
                            _handleNormalizedTap(details.localPosition.dx / stageWidth);
                          } else {
                            _toggleControls();
                          }
                        },
                        onHorizontalDragStart: (_) {
                          _horizontalDragDelta = 0.0;
                        },
                        onHorizontalDragUpdate: (details) {
                          _horizontalDragDelta += details.primaryDelta ?? 0.0;
                        },
                        onHorizontalDragEnd: (details) {
                          final velocity = details.primaryVelocity ?? 0.0;
                          if (velocity < -200 || _horizontalDragDelta < -48) {
                            _goToNextSpread();
                          } else if (velocity > 200 || _horizontalDragDelta > 48) {
                            _goToPrevSpread();
                          }
                          _horizontalDragDelta = 0.0;
                        },
                        child: _buildSpreadStage(
                          context,
                          currentSpread,
                          stageWidth,
                          stageHeight,
                        ),
                      );
                    },
                  ),
                ),

                // Top Header Bar
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 200),
                  top: _controlsVisible ? 0 : -(topBarHeight + topSafePadding + 10),
                  left: 0,
                  right: 0,
                  child: _buildTopBar(
                    context,
                    currentSpread,
                    spreads.length,
                    isThisBookPlaying,
                    screenWidth,
                    topSafePadding: topSafePadding,
                  ),
                ),

                // Bottom Navigation Bar
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 200),
                  bottom: _controlsVisible ? 0 : -(64.0 + bottomSafePadding + 16),
                  left: 0,
                  right: 0,
                  child: _buildBottomBar(
                    context,
                    currentSpread,
                    spreads.length,
                    bottomSafePadding: bottomSafePadding,
                  ),
                ),
              ],
            ),
            endDrawer: _buildTocDrawer(context, spreads),
          ),
        );
      },
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    FixedSpread? spread,
    int totalSpreads,
    bool isThisBookPlaying,
    double availWidth, {
    double topSafePadding = 0.0,
  }) {
    final colors = ShelfdColors.of(context);
    final pipState = ref.watch(readalongPipProvider);
    final isPipOpen = pipState.isOpen && pipState.bookId == widget.book.id;
    final isCasting = ref.watch(audioPlayerProvider).isCasting;
    final isCompact = availWidth < 640;

    const compactConstraints = BoxConstraints(minWidth: 38, minHeight: 38);
    final btnPadding = isCompact ? const EdgeInsets.all(6) : null;
    final btnConstraints = isCompact ? compactConstraints : null;
    final btnIconSize = isCompact ? 21.0 : null;

    final backButton = IconButton(
      padding: btnPadding,
      constraints: btnConstraints,
      iconSize: btnIconSize,
      icon: Icon(Icons.arrow_back_rounded, color: colors.ink),
      tooltip: 'Back to Library',
      onPressed: () {
        if (widget.onClose != null) {
          widget.onClose!();
        } else if (context.canPop()) {
          context.pop();
        } else {
          context.go('/books/${widget.book.id}');
        }
      },
    );

    final titleColumn = Expanded(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.book.title,
            style: AppTypography.titleSerif(
              fontSize: isCompact ? 14 : 15,
              color: colors.ink,
            ),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
          if (spread != null)
            Text(
              '${spread.label} of ${widget.book.spine.length}',
              style: AppTypography.mono(
                fontSize: isCompact ? 11 : 12,
                color: colors.secondaryInk,
              ),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );

    final readalongControls = <Widget>[
      if (_hasReadalong) ...[
        IconButton(
          key: const Key('readalong-play-pause-button'),
          padding: btnPadding,
          constraints: btnConstraints,
          iconSize: btnIconSize,
          icon: Icon(
            isThisBookPlaying
                ? Icons.pause_circle_filled_rounded
                : Icons.play_circle_fill_rounded,
            color: colors.accentPrimary,
          ),
          tooltip: isThisBookPlaying ? 'Pause Read-Along' : 'Play Read-Along',
          onPressed: _toggleReadalongPlayback,
        ),
        IconButton(
          key: const Key('readalong-autoturn-toggle'),
          padding: btnPadding,
          constraints: btnConstraints,
          iconSize: btnIconSize,
          icon: Icon(
            _autoTurnPages ? Icons.sync_rounded : Icons.sync_disabled_rounded,
            color: _autoTurnPages ? colors.accentPrimary : colors.mutedInk,
          ),
          tooltip: _autoTurnPages ? 'Auto-Turn Pages: On' : 'Auto-Turn Pages: Off',
          onPressed: () {
            setState(() {
              _autoTurnPages = !_autoTurnPages;
            });
          },
        ),
        if (pipState.isSupported)
          IconButton(
            key: const Key('readalong-pip-button'),
            padding: btnPadding,
            constraints: btnConstraints,
            iconSize: btnIconSize,
            icon: Icon(
              isPipOpen
                  ? Icons.picture_in_picture_rounded
                  : Icons.picture_in_picture_alt_rounded,
              color: isPipOpen ? colors.accentPrimary : colors.ink,
            ),
            tooltip: isPipOpen ? 'Close Pop-out Read-Along' : 'Pop out Read-Along',
            onPressed: () {
              final manifest = _readalongManifest ??
                  ReadalongManifest(bookId: widget.book.id, hasReadalong: true);
              final currentPage = spread?.leftPage ?? spread?.rightPage;
              ref.read(readalongPipProvider.notifier).togglePopout(
                    book: widget.book,
                    manifest: manifest,
                    currentPage: currentPage,
                    currentChapterIndex: currentPage?.chapterIndex,
                    currentChapterTitle: spread?.label,
                  );
            },
          ),
        IconButton(
          key: const Key('readalong-cast-button'),
          padding: btnPadding,
          constraints: btnConstraints,
          iconSize: btnIconSize,
          icon: Icon(
            isCasting ? Icons.cast_connected : Icons.cast,
            color: isCasting ? colors.accentPrimary : colors.ink,
          ),
          tooltip: 'Cast audio',
          onPressed: () => showCastDeviceSheet(
            context,
            book: widget.book,
            hasReadalong: true,
          ),
        ),
        IconButton(
          key: const Key('switch_to_audiobook_button'),
          padding: btnPadding,
          constraints: btnConstraints,
          iconSize: btnIconSize,
          icon: Icon(Icons.headphones_rounded, color: colors.ink),
          tooltip: 'Switch to Audiobook Player',
          onPressed: () => _switchToAudiobook(context),
        ),
      ],
    ];

    final spreadModeButton = IconButton(
      padding: btnPadding,
      constraints: btnConstraints,
      iconSize: btnIconSize,
      icon: Icon(
        _spreadMode == SpreadMode.auto
            ? Icons.auto_stories_rounded
            : _spreadMode == SpreadMode.twoPage
                ? Icons.menu_book_rounded
                : Icons.crop_portrait_rounded,
        color: colors.ink,
      ),
      tooltip: _spreadMode == SpreadMode.auto
          ? 'Spread Mode: Auto (Responsive)'
          : _spreadMode == SpreadMode.twoPage
              ? 'Spread Mode: Two Pages (Facing)'
              : 'Spread Mode: Single Page',
      onPressed: () {
        setState(() {
          if (_spreadMode == SpreadMode.auto) {
            _spreadMode = SpreadMode.twoPage;
          } else if (_spreadMode == SpreadMode.twoPage) {
            _spreadMode = SpreadMode.singlePage;
          } else {
            _spreadMode = SpreadMode.auto;
          }
        });
      },
    );

    final bookmarkButton = IconButton(
      padding: btnPadding,
      constraints: btnConstraints,
      iconSize: btnIconSize,
      icon: Icon(Icons.bookmark_add_outlined, color: colors.ink),
      tooltip: 'Bookmark Page',
      onPressed: () {
        if (spread == null) return;
        final title = spread.label;
        final progress = (spread.spreadIndex + 1) / totalSpreads;
        ref.read(bookDetailProvider(widget.book.id).notifier).addBookmark(
              title: title,
              progress: progress,
              chapterId: spread.rightPage.id,
            );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Bookmarked "$title"'),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      },
    );

    final tocButton = Builder(
      builder: (ctx) => IconButton(
        padding: btnPadding,
        constraints: btnConstraints,
        iconSize: btnIconSize,
        icon: Icon(Icons.list_rounded, color: colors.ink),
        tooltip: 'Table of Contents',
        onPressed: () => Scaffold.of(ctx).openEndDrawer(),
      ),
    );

    if (isCompact && _hasReadalong) {
      return Container(
        height: 96 + topSafePadding,
        padding: EdgeInsets.fromLTRB(8, 4 + topSafePadding, 8, 4),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.95),
          border: Border(bottom: BorderSide(color: colors.subtleBorder)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  backButton,
                  const SizedBox(width: 6),
                  titleColumn,
                  bookmarkButton,
                  tocButton,
                ],
              ),
            ),
            SizedBox(
              height: 40,
              child: Row(
                children: [
                  ...readalongControls,
                  const Spacer(),
                  spreadModeButton,
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      height: 60 + topSafePadding,
      padding: EdgeInsets.fromLTRB(
        isCompact ? 8 : 16,
        topSafePadding,
        isCompact ? 8 : 16,
        0,
      ),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.95),
        border: Border(bottom: BorderSide(color: colors.subtleBorder)),
      ),
      child: Row(
        children: [
          backButton,
          SizedBox(width: isCompact ? 6 : 8),
          titleColumn,
          ...readalongControls,
          spreadModeButton,
          bookmarkButton,
          tocButton,
        ],
      ),
    );
  }

  Widget _buildBottomBar(
    BuildContext context,
    FixedSpread? spread,
    int totalSpreads, {
    double bottomSafePadding = 0.0,
  }) {
    final colors = ShelfdColors.of(context);
    final canPrev = _currentSpreadIndex > 0;
    final canNext = _currentSpreadIndex < totalSpreads - 1;

    return Container(
      height: 64 + bottomSafePadding,
      padding: EdgeInsets.fromLTRB(20, 0, 20, bottomSafePadding),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.95),
        border: Border(top: BorderSide(color: colors.subtleBorder)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: Icon(Icons.chevron_left_rounded, color: colors.ink),
            tooltip: 'Previous',
            onPressed: canPrev
                ? () => _goToSpread(
                      _currentSpreadIndex - 1,
                      totalSpreads,
                      syncAudio: true,
                      userInitiated: true,
                    )
                : null,
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: colors.accentPrimary,
                inactiveTrackColor: colors.border,
                thumbColor: colors.accentPrimary,
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              ),
              child: Slider(
                key: const Key('fixed-layout-page-slider'),
                value: _currentSpreadIndex.toDouble(),
                min: 0,
                max: max(0, totalSpreads - 1).toDouble(),
                divisions: totalSpreads > 1 ? totalSpreads - 1 : 1,
                onChangeStart: (_) {
                  _isScrubbingSlider = true;
                },
                onChanged: (val) {
                  final targetIdx = val.round().clamp(0, max(0, totalSpreads - 1)).toInt();
                  _goToSpread(
                    targetIdx,
                    totalSpreads,
                    syncAudio: !_isScrubbingSlider,
                    userInitiated: true,
                  );
                },
                onChangeEnd: (val) {
                  _isScrubbingSlider = false;
                  final targetIdx = val.round().clamp(0, max(0, totalSpreads - 1)).toInt();
                  _goToSpread(
                    targetIdx,
                    totalSpreads,
                    syncAudio: true,
                    userInitiated: true,
                  );
                },
              ),
            ),
          ),
          IconButton(
            icon: Icon(Icons.chevron_right_rounded, color: colors.ink),
            tooltip: 'Next',
            onPressed: canNext
                ? () => _goToSpread(
                      _currentSpreadIndex + 1,
                      totalSpreads,
                      syncAudio: true,
                      userInitiated: true,
                    )
                : null,
          ),
          const SizedBox(width: 8),
          Text(
            spread != null ? spread.label : '',
            style: AppTypography.mono(fontSize: 12, color: colors.secondaryInk),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  (double, double) _effectivePageDimensions(SpineItem page) {
    final pw = page.pageWidth;
    final ph = page.pageHeight;
    if (pw != null && pw > 0 && ph != null && ph > 0) {
      return (pw, ph);
    }
    final detected = _detectedPageSizes[_pageViewKey(page)];
    if (detected != null && detected.width > 0 && detected.height > 0) {
      return (detected.width, detected.height);
    }
    return (1000.0, 1000.0);
  }

  void _recordDetectedPageDimensions(SpineItem page, double width, double height) {
    if (!mounted || width <= 0 || height <= 0) return;
    if (page.pageWidth != null &&
        page.pageWidth! > 0 &&
        page.pageHeight != null &&
        page.pageHeight! > 0) {
      return;
    }
    final key = _pageViewKey(page);
    final prev = _detectedPageSizes[key];
    if (prev != null &&
        (prev.width - width).abs() <= 1.0 &&
        (prev.height - height).abs() <= 1.0) {
      return;
    }
    setState(() {
      _detectedPageSizes[key] = Size(width, height);
    });
  }

  (double, double) _frameRenderDimensions(double pw, double ph) {
    if (!requiresNativeMediaCookie) {
      return (pw, ph);
    }
    const maxNativeEdge = 1280.0;
    final longest = max(pw, ph);
    if (longest <= maxNativeEdge) {
      return (pw, ph);
    }
    final ratio = maxNativeEdge / longest;
    return (pw * ratio, ph * ratio);
  }

  Widget _buildSpreadStage(
    BuildContext context,
    FixedSpread spread,
    double availWidth,
    double availHeight,
  ) {
    if (!_cookieReady) {
      final colors = ShelfdColors.of(context);
      if (_cookieError != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _cookieError!,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodySans(color: colors.ink),
                ),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: _prepareNativeMediaCookie,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        );
      }
      return Center(
        child: CircularProgressIndicator(color: colors.accentPrimary),
      );
    }

    final isLandscape = availWidth > availHeight;
    final horizMargin = isLandscape ? 0.0 : (_controlsVisible && availWidth < 600 ? 16.0 : 0.0);
    final vertMargin = isLandscape ? 0.0 : (_controlsVisible && availHeight < 600 ? 16.0 : 0.0);
    final stageW = max(40.0, availWidth - horizMargin);
    final stageH = max(40.0, availHeight - vertMargin);

    if (spread.isSingle || spread.leftPage == null) {
      final page = spread.rightPage;
      final (pw, ph) = _effectivePageDimensions(page);

      final scale = min(stageW / pw, stageH / ph).clamp(0.05, 2.0);

      final displayW = pw * scale;
      final displayH = ph * scale;
      final (renderW, renderH) = _frameRenderDimensions(pw, ph);
      final viewKey = _pageViewKey(page);
      final url = _buildPageUrl(page);

      return Center(
        child: Container(
          width: displayW,
          height: displayH,
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: isLandscape
                ? null
                : const [
                    BoxShadow(
                      color: Colors.black87,
                      blurRadius: 24,
                      spreadRadius: 4,
                      offset: Offset(0, 8),
                    ),
                  ],
            borderRadius: isLandscape ? BorderRadius.zero : BorderRadius.circular(4),
          ),
          clipBehavior: Clip.antiAlias,
          child: FittedBox(
            fit: BoxFit.contain,
            child: buildHtmlFrame(
              viewKey: viewKey,
              url: url,
              width: renderW,
              height: renderH,
              onReadalongClick: (fid, [relX, candidateIds]) =>
                  _handleReadalongClick(
                fid,
                pageRelX: relX,
                isSinglePage: true,
                page: page,
                candidateFragmentIds: candidateIds,
              ),
              onToggleControls: _toggleControls,
              onPageTap: (relX) => _handlePageTap(
                relX,
                isSinglePage: true,
                isLeftPage: false,
              ),
              onSwipePage: _handleSwipeDelta,
              onPageDimensions: (w, h) => _recordDetectedPageDimensions(page, w, h),
            ),
          ),
        ),
      );
    } else {
      final leftPage = spread.leftPage!;
      final rightPage = spread.rightPage;

      final (leftW, leftH) = _effectivePageDimensions(leftPage);
      final (rightW, rightH) = _effectivePageDimensions(rightPage);

      final combinedW = leftW + rightW;
      final combinedH = max(leftH, rightH);

      final scale = min(stageW / combinedW, stageH / combinedH).clamp(0.05, 2.0);

      final leftDisplayW = leftW * scale;
      final leftDisplayH = leftH * scale;
      final rightDisplayW = rightW * scale;
      final rightDisplayH = rightH * scale;
      final (leftRenderW, leftRenderH) = _frameRenderDimensions(leftW, leftH);
      final (rightRenderW, rightRenderH) = _frameRenderDimensions(rightW, rightH);

      final leftViewKey = _pageViewKey(leftPage);
      final rightViewKey = _pageViewKey(rightPage);
      final leftUrl = _buildPageUrl(leftPage);
      final rightUrl = _buildPageUrl(rightPage);

      return Center(
        child: Container(
          decoration: BoxDecoration(
            boxShadow: isLandscape
                ? null
                : const [
                    BoxShadow(
                      color: Colors.black87,
                      blurRadius: 28,
                      spreadRadius: 6,
                      offset: Offset(0, 10),
                    ),
                  ],
            borderRadius: isLandscape ? BorderRadius.zero : BorderRadius.circular(4),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: leftDisplayW,
                height: leftDisplayH,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: isLandscape
                      ? BorderRadius.zero
                      : const BorderRadius.horizontal(left: Radius.circular(4)),
                ),
                clipBehavior: Clip.antiAlias,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: buildHtmlFrame(
                    viewKey: leftViewKey,
                    url: leftUrl,
                    width: leftRenderW,
                    height: leftRenderH,
                    onReadalongClick: (fid, [relX, candidateIds]) =>
                        _handleReadalongClick(
                      fid,
                      pageRelX: relX,
                      isSinglePage: false,
                      isLeftPage: true,
                      page: leftPage,
                      candidateFragmentIds: candidateIds,
                    ),
                    onToggleControls: _toggleControls,
                    onPageTap: (relX) => _handlePageTap(
                      relX,
                      isSinglePage: false,
                      isLeftPage: true,
                    ),
                    onSwipePage: _handleSwipeDelta,
                    onPageDimensions: (w, h) =>
                        _recordDetectedPageDimensions(leftPage, w, h),
                  ),
                ),
              ),
              Container(
                width: rightDisplayW,
                height: rightDisplayH,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: isLandscape
                      ? BorderRadius.zero
                      : const BorderRadius.horizontal(right: Radius.circular(4)),
                ),
                clipBehavior: Clip.antiAlias,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: buildHtmlFrame(
                    viewKey: rightViewKey,
                    url: rightUrl,
                    width: rightRenderW,
                    height: rightRenderH,
                    onReadalongClick: (fid, [relX, candidateIds]) =>
                        _handleReadalongClick(
                      fid,
                      pageRelX: relX,
                      isSinglePage: false,
                      isLeftPage: false,
                      page: rightPage,
                      candidateFragmentIds: candidateIds,
                    ),
                    onToggleControls: _toggleControls,
                    onPageTap: (relX) => _handlePageTap(
                      relX,
                      isSinglePage: false,
                      isLeftPage: false,
                    ),
                    onSwipePage: _handleSwipeDelta,
                    onPageDimensions: (w, h) =>
                        _recordDetectedPageDimensions(rightPage, w, h),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  Widget _buildTocDrawer(BuildContext context, List<FixedSpread> spreads) {
    final colors = ShelfdColors.of(context);
    final spine = widget.book.spine;
    final namedSpine = widget.book.namedSpine;
    final displayItems = namedSpine.isNotEmpty ? namedSpine : spine;

    return Drawer(
      backgroundColor: colors.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.all(AppTokens.space20),
              child: Text(
                namedSpine.isNotEmpty ? 'Table of Contents' : 'Pages',
                style: AppTypography.titleSerif(fontSize: 20, color: colors.ink),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.space16,
                0,
                AppTokens.space16,
                AppTokens.space12,
              ),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('previously_on_drawer_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.ink,
                    side: BorderSide(color: colors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    ),
                  ),
                  icon: const Icon(Icons.history_edu_rounded, size: 18),
                  label: const Text('Previously On'),
                  onPressed: () {
                    final currentSpread = spreads.isNotEmpty
                        ? spreads[_currentSpreadIndex.clamp(0, spreads.length - 1)]
                        : null;
                    final chapterIdx = currentSpread == null
                        ? 0
                        : max(
                            currentSpread.leftPage?.chapterIndex ?? 0,
                            currentSpread.rightPage.chapterIndex,
                          );
                    Navigator.of(context).pop();
                    showPreviouslyOnSheet(
                      context,
                      bookId: widget.book.id,
                      bookTitle: widget.book.title,
                      chapterIndex: chapterIdx,
                    );
                  },
                ),
              ),
            ),
            Divider(color: colors.subtleBorder, height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: displayItems.length,
                itemBuilder: (context, idx) {
                  final item = displayItems[idx];
                  final matchingSpreadIdx = spreads.indexWhere((s) => s.containsChapter(item.id));
                  final isCurrent = matchingSpreadIdx == _currentSpreadIndex;

                  return ListTile(
                    selected: isCurrent,
                    selectedTileColor: colors.container,
                    title: Text(
                      item.title.isNotEmpty ? item.title : 'Page ${item.chapterIndex}',
                      style: isCurrent
                          ? AppTypography.titleSerif(fontSize: 14, color: colors.accentPrimary)
                          : AppTypography.bodySans(fontSize: 14, color: colors.ink),
                    ),
                    subtitle: Text(
                      namedSpine.isNotEmpty
                          ? 'Page ${item.chapterIndex}'
                          : (item.isGatefold ? 'Gatefold Spread' : (item.pageSpread ?? 'Standard Page')),
                      style: AppTypography.mono(fontSize: 11, color: colors.mutedInk),
                    ),
                    trailing: isCurrent
                        ? Icon(Icons.check_rounded, size: 18, color: colors.accentPrimary)
                        : null,
                    onTap: () {
                      Navigator.of(context).pop();
                      if (matchingSpreadIdx >= 0) {
                        _goToSpread(
                          matchingSpreadIdx,
                          spreads.length,
                          syncAudio: true,
                          userInitiated: true,
                        );
                      }
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
