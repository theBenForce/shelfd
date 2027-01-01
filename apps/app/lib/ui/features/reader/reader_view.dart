import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../data/models/book.dart';
import '../../../data/models/chapter.dart';
import '../../../data/models/highlight.dart';
import '../../../data/repositories/reader_repository.dart';
import '../../../platform/wake_lock.dart';
import '../../core/responsive.dart';
import '../../core/shared_layout.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../core/typography.dart';
import '../../state/providers.dart';
import '../audiobook/widgets/cast_device_sheet.dart';
import '../recap/previously_on_sheet.dart';
import 'fixed_layout_reader.dart';
import 'reader_markdown.dart';
import 'shared/kindle_selection_toolbar.dart';
import 'shared/reader_highlight_sheets.dart';

export 'shared/kindle_selection_toolbar.dart';

class ReaderView extends ConsumerStatefulWidget {
  final String bookId;
  final int? chapterIndex;
  final dynamic chapterIdentifier;
  final Chapter? initialChapter;

  const ReaderView({
    super.key,
    required this.bookId,
    this.chapterIndex,
    this.chapterIdentifier,
    this.initialChapter,
  });

  @override
  ConsumerState<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends ConsumerState<ReaderView>
    with WidgetsBindingObserver {
  Chapter? _currentChapter;
  List<SpineItem> _spine = const [];
  bool _isLoading = false;
  String? _error;
  dynamic _activeIdentifier;
  String? _selectedText;
  ReadalongManifest? _readalongManifest;
  ReadalongSegment? _activeSegment;
  bool _autoTurnPages = true;
  ScreenWakeLock? _wakeLock;
  bool _wakeLockActive = false;
  Timer? _progressDebounce;
  bool _hasDirtyProgress = false;
  double _pendingProgress = 0.0;
  int? _pendingChapterIndex;
  ReaderRepository? _readerRepo;
  int _seekSeq = 0;
  bool _seekInFlight = false;
  double? _pendingSeekTargetSec;
  DateTime? _pendingSeekExpiresAt;
  String? _cachedSpanChapterId;
  String? _cachedSpanContent;
  ReadalongManifest? _cachedSpanManifest;
  Map<int, List<ReadalongBlockSpanRange>> _cachedBlockReadalongSpans = const {};

  void _scheduleEpubProgressSync({
    required double progress,
    int? chapterIndex,
    bool immediate = false,
  }) {
    _pendingProgress = progress.clamp(0.0, 1.0);
    _pendingChapterIndex = chapterIndex ?? _currentChapter?.chapterIndex;
    _hasDirtyProgress = true;
    _progressDebounce?.cancel();
    if (immediate) {
      _flushEpubProgressSync();
    } else {
      _progressDebounce =
          Timer(const Duration(seconds: 3), _flushEpubProgressSync);
    }
  }

  void _flushEpubProgressSync() {
    if (!_hasDirtyProgress) return;
    _hasDirtyProgress = false;
    _progressDebounce?.cancel();
    final readerRepo = _readerRepo;
    if (readerRepo == null) return;
    unawaited(
      readerRepo
          .saveReadingProgress(
            widget.bookId,
            format: 'epub',
            chapterIndex: _pendingChapterIndex,
            progress: _pendingProgress,
          )
          .then<void>((_) {}, onError: (_) {}),
    );
  }

  void _syncWakeLock(AudioPlayerState audioState) {
    final shouldKeepAwake =
        audioState.book?.id == widget.bookId && audioState.isPlaying;
    if (_wakeLockActive == shouldKeepAwake) return;
    _wakeLockActive = shouldKeepAwake;
    unawaited(_wakeLock?.setEnabled(shouldKeepAwake));
  }

  int _getSpineIndex(List<SpineItem> spine) {
    if (spine.isEmpty) return -1;
    return spine.indexWhere((s) =>
        s.id == _currentChapter?.id ||
        (s.id.isNotEmpty && s.id == _activeIdentifier?.toString()) ||
        (s.chapterIndex > 0 && s.chapterIndex == _currentChapter?.chapterIndex));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wakeLock = ref.read(screenWakeLockProvider);
    _readerRepo = ref.read(readerRepositoryProvider);
    if (widget.initialChapter != null) {
      _currentChapter = widget.initialChapter;
      _activeIdentifier = widget.initialChapter!.id;
    } else {
      _activeIdentifier = widget.chapterIdentifier ?? widget.chapterIndex ?? 1;
    }
    Future.microtask(() => _initBookAndChapter());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _flushEpubProgressSync();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushEpubProgressSync();
    _progressDebounce?.cancel();
    if (_wakeLockActive) {
      _wakeLockActive = false;
      unawaited(_wakeLock?.setEnabled(false));
    }
    super.dispose();
  }

  Future<void> _initBookAndChapter() async {
    final initialAudio = ref.read(audioPlayerProvider);
    if (initialAudio.book?.id == widget.bookId && initialAudio.status != AudioPlaybackStatus.idle) {
      ref.read(audioPlayerProvider.notifier).setPlaybackMode(AudioPlaybackMode.readalong);
    }

    // Refresh book detail for latest highlights and annotations (cross-device sync)
    ref.read(bookDetailProvider(widget.bookId).notifier).loadBook();

    final bookRepo = ref.read(bookRepositoryProvider);
    try {
      final book = await bookRepo.getBookDetail(widget.bookId);
      if (mounted) {
        if (ref.read(audioPlayerProvider).book?.id == widget.bookId) {
          ref.read(audioPlayerProvider.notifier).syncBookMetadata(book);
        }
        if (book.spine.isNotEmpty) {
          setState(() {
            _spine = book.spine;
          });
        }
      }
    } catch (_) {}

    try {
      final manifest = await bookRepo.getBookReadalong(widget.bookId);
      if (mounted && (manifest.hasReadalong || manifest.segments.isNotEmpty)) {
        setState(() {
          _readalongManifest = manifest;
        });
      }
    } catch (_) {}

    if (!mounted) return;
    if (_currentChapter == null) {
      final bookDetail = ref.read(bookDetailProvider(widget.bookId)).book;
      final availableSpine = _spine.isNotEmpty ? _spine : (bookDetail?.spine ?? const []);
      dynamic target = _activeIdentifier ?? (availableSpine.isNotEmpty ? availableSpine.first.id : 1);

      final audioState = ref.read(audioPlayerProvider);
      final hasExplicitChapter = widget.initialChapter != null ||
          widget.chapterIdentifier != null ||
          widget.chapterIndex != null;
      if (!hasExplicitChapter &&
          audioState.book?.id == widget.bookId &&
          audioState.status != AudioPlaybackStatus.idle &&
          !audioState.isAtEnd) {
        final posSec = audioState.position.inMilliseconds / 1000.0;
        final seg = _readalongManifest?.segmentAt(posSec);
        if (seg != null) {
          _activeSegment = seg;
          if (seg.chapterIndex > 0) {
            target = _resolveSpineTarget(seg.chapterIndex, availableSpine);
          }
        } else if (audioState.activeChapter != null) {
          final chIdx = audioState.activeChapter!.chapterIndex + 1;
          target = _resolveSpineTarget(chIdx, availableSpine);
        }
      }

      _loadChapter(target);
    }
  }

  dynamic _resolveSpineTarget(int chapterIndex, List<SpineItem> availableSpine) {
    final spineMatch = availableSpine.where((s) => s.chapterIndex == chapterIndex);
    if (spineMatch.isNotEmpty && spineMatch.first.id.isNotEmpty) {
      return spineMatch.first.id;
    }
    if (chapterIndex - 1 >= 0 &&
        chapterIndex - 1 < availableSpine.length &&
        availableSpine[chapterIndex - 1].id.isNotEmpty) {
      return availableSpine[chapterIndex - 1].id;
    }
    return chapterIndex;
  }

  void _jumpToStartChapter(List<SpineItem> effectiveSpine) {
    final firstSeg = _readalongManifest?.segmentAt(0.0);
    final dynamic target;
    if (firstSeg != null && firstSeg.chapterIndex > 0) {
      if (_currentChapter?.chapterIndex == firstSeg.chapterIndex) return;
      target = _resolveSpineTarget(firstSeg.chapterIndex, effectiveSpine);
    } else if (effectiveSpine.isNotEmpty) {
      final first = effectiveSpine.first;
      if (_currentChapter != null &&
          ((first.id.isNotEmpty && _currentChapter!.id == first.id) ||
              (first.chapterIndex > 0 &&
                  _currentChapter!.chapterIndex == first.chapterIndex))) {
        return;
      }
      target = first.id.isNotEmpty ? first.id : 1;
    } else {
      if (_currentChapter?.chapterIndex == 1) return;
      target = 1;
    }
    _loadChapter(target);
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

  Map<int, List<ReadalongBlockSpanRange>> _getCachedReadalongSpans(
    List<ReaderBlock> blocks,
  ) {
    final chapter = _currentChapter;
    final manifest = _readalongManifest;
    if (chapter == null || manifest == null || manifest.segments.isEmpty) {
      return const {};
    }
    if (_cachedSpanChapterId == chapter.id &&
        _cachedSpanContent == chapter.content &&
        identical(_cachedSpanManifest, manifest)) {
      return _cachedBlockReadalongSpans;
    }

    final chapterSegments = chapter.chapterIndex > 0
        ? manifest.segments
            .where((s) => s.chapterIndex == chapter.chapterIndex)
            .toList()
        : manifest.segments;
    final mapped = mapReadalongSegmentsToBlocks(blocks, chapterSegments);
    _cachedSpanChapterId = chapter.id;
    _cachedSpanContent = chapter.content;
    _cachedSpanManifest = manifest;
    _cachedBlockReadalongSpans = mapped;
    return mapped;
  }

  Future<void> _seekAudioToPosition({
    required Duration targetPosition,
    ReadalongSegment? targetSegment,
    Book? book,
    required bool autoPlayIfPaused,
    required bool loadIfIdle,
  }) async {
    final audioState = ref.read(audioPlayerProvider);
    final notifier = ref.read(audioPlayerProvider.notifier);
    final isLoaded = audioState.book?.id == widget.bookId &&
        audioState.status != AudioPlaybackStatus.idle &&
        audioState.status != AudioPlaybackStatus.error;
    if (!isLoaded && !loadIfIdle) {
      return;
    }

    notifier.setPlaybackMode(AudioPlaybackMode.readalong);
    if (book != null) {
      notifier.syncBookMetadata(book);
    }
    if (mounted) {
      setState(() {
        _activeSegment = targetSegment;
      });
    }

    final seq = ++_seekSeq;
    _seekInFlight = true;
    _pendingSeekTargetSec = targetPosition.inMilliseconds / 1000.0;
    _pendingSeekExpiresAt = DateTime.now().add(const Duration(milliseconds: 800));

    try {
      if (!isLoaded) {
        final targetBook = book ??
            Book(
              id: widget.bookId,
              title: _currentChapter?.title ?? 'Book',
              hasReadalong: true,
              spine: _spine,
            );
        await notifier.loadBook(
          targetBook,
          initialPosition: targetPosition.inMilliseconds / 1000.0,
          autoPlay: autoPlayIfPaused,
          audioTracks: _readalongManifest?.audioTracks,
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
        final effectiveSpine =
            _spine.isNotEmpty ? _spine : (book?.spine ?? const []);
        _onAudioStateChanged(ref.read(audioPlayerProvider), effectiveSpine);
      }
    }
  }

  Future<void> _handleReadalongSegmentTap(
    ReadalongSegment seg,
    Book? book,
  ) async {
    await _seekAudioToPosition(
      targetPosition: _segmentStartDuration(seg),
      targetSegment: seg,
      book: book,
      autoPlayIfPaused: true,
      loadIfIdle: true,
    );
  }

  void _onAudioStateChanged(
    AudioPlayerState audioState,
    List<SpineItem> effectiveSpine, {
    AudioPlayerState? previousState,
  }) {
    _syncWakeLock(audioState);
    if (_seekInFlight) return;
    if (audioState.book?.id != widget.bookId) return;
    final manifest = _readalongManifest;
    if (manifest == null || manifest.segments.isEmpty) return;

    final posSec = audioState.position.inMilliseconds / 1000.0;
    if (_pendingSeekTargetSec != null) {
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

    if (seg?.parId != _activeSegment?.parId ||
        seg?.fragmentId != _activeSegment?.fragmentId ||
        seg?.text != _activeSegment?.text ||
        seg?.chapterIndex != _activeSegment?.chapterIndex) {
      if (mounted) {
        setState(() {
          _activeSegment = seg;
        });
      }
    }

    if (_autoTurnPages &&
        audioState.isPlaying &&
        seg != null &&
        seg.chapterIndex > 0 &&
        !_isLoading &&
        _currentChapter != null &&
        _currentChapter!.chapterIndex != seg.chapterIndex) {
      final target = _resolveSpineTarget(seg.chapterIndex, effectiveSpine);
      _loadChapter(target);
    } else if (_autoTurnPages &&
        audioState.isPlaying &&
        seg == null &&
        audioState.position <= const Duration(milliseconds: 500) &&
        !_isLoading &&
        _currentChapter != null &&
        _currentChapter!.chapterIndex > 1 &&
        (previousState == null ||
            previousState.book?.id != widget.bookId ||
            !previousState.isPlaying ||
            previousState.isAtEnd)) {
      _jumpToStartChapter(effectiveSpine);
    }
  }

  void _switchToAudiobook(BuildContext context) {
    ref.read(audioPlayerProvider.notifier).setPlaybackMode(AudioPlaybackMode.audiobook);
    final target = '/books/${widget.bookId}/listen';
    if (context.canPop()) {
      context.pushReplacement(target);
    } else {
      context.go(target);
    }
  }

  Future<void> _toggleReadalongPlayback(Book? book) async {
    final audioState = ref.read(audioPlayerProvider);
    final notifier = ref.read(audioPlayerProvider.notifier);
    notifier.setPlaybackMode(AudioPlaybackMode.readalong);
    if (book != null) {
      notifier.syncBookMetadata(book);
    }
    final targetBook = book ?? Book(id: widget.bookId, title: _currentChapter?.title ?? 'Book', hasReadalong: true);
    final effectiveSpine = _spine.isNotEmpty ? _spine : (book?.spine ?? const []);
    if (audioState.book?.id != widget.bookId ||
        audioState.status == AudioPlaybackStatus.idle ||
        audioState.status == AudioPlaybackStatus.error) {
      double? startPos;
      if (_currentChapter != null && _currentChapter!.chapterIndex > 0) {
        final firstSeg = _readalongManifest?.firstSegmentForChapter(_currentChapter!.chapterIndex);
        if (firstSeg != null && firstSeg.globalBegin > 0) {
          startPos = firstSeg.globalBegin;
        }
      }
      final isLastChapter = effectiveSpine.isNotEmpty &&
          _getSpineIndex(effectiveSpine) == effectiveSpine.length - 1;
      if (startPos != null && isLastChapter) {
        final durSec = _readalongManifest?.durationSeconds ?? book?.durationSeconds;
        if (durSec != null &&
            durSec > 0 &&
            AudioPlayerState.isPositionAtEnd(
              Duration(milliseconds: (startPos * 1000).round()),
              Duration(milliseconds: (durSec * 1000).round()),
            )) {
          startPos = null;
        }
      }
      await notifier.loadBook(
        targetBook,
        initialPosition: startPos,
        autoPlay: true,
        audioTracks: _readalongManifest?.audioTracks,
      );
    } else {
      final wasAtEnd = !audioState.isPlaying && audioState.isAtEnd;
      if (wasAtEnd) {
        _jumpToStartChapter(effectiveSpine);
      }
      await notifier.togglePlayPause();
    }
  }

  void _createHighlight({
    required String selectedText,
    required KindleHighlightColor color,
    required List<ReaderBlock> blocks,
    String? note,
  }) {
    final range = findHighlightRange(
      blocks: blocks,
      fullContent: _currentChapter?.content ?? '',
      selectedText: selectedText,
    );

    ref.read(bookDetailProvider(widget.bookId).notifier).addHighlight(
          selectedText: selectedText.trim(),
          color: color.name,
          note: note,
          chapterId: _currentChapter?.id,
          startOffset: range?.startOffset,
          endOffset: range?.endOffset,
          startParagraph: range?.startParagraph,
          endParagraph: range?.endParagraph,
          location: range != null ? 'p.${range.startParagraph}:${range.startOffset}' : null,
        );

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(note != null && note.isNotEmpty ? 'Note & highlight saved' : 'Highlight saved'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showAddNoteSheet({
    required String selectedText,
    required List<ReaderBlock> blocks,
    String? initialNote,
    KindleHighlightColor? initialColor,
    String? existingHighlightId,
  }) {
    final readerTheme = AppTheme.buildTheme(ref.read(readerSettingsProvider).themeMode);
    final colors = readerTheme.extension<ShelfdColors>() ?? ShelfdColors.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg)),
      ),
      builder: (ctx) => Theme(
        data: readerTheme,
        child: ReaderAddNoteSheet(
          selectedText: selectedText,
          initialNote: initialNote,
          initialColor: initialColor,
          onSave: (color, note) {
            Navigator.of(ctx).pop();
            if (existingHighlightId != null) {
              ref.read(bookDetailProvider(widget.bookId).notifier).removeHighlight(existingHighlightId);
            }
            _createHighlight(
              selectedText: selectedText,
              color: color,
              blocks: blocks,
              note: note,
            );
          },
        ),
      ),
    );
  }

  void _showExistingHighlightSheet(Highlight highlight) {
    final readerTheme = AppTheme.buildTheme(ref.read(readerSettingsProvider).themeMode);
    final colors = readerTheme.extension<ShelfdColors>() ?? ShelfdColors.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg)),
      ),
      builder: (ctx) => Theme(
        data: readerTheme,
        child: ReaderExistingHighlightSheet(
          highlight: highlight,
          onDelete: () {
            Navigator.of(ctx).pop();
            ref.read(bookDetailProvider(widget.bookId).notifier).removeHighlight(highlight.id);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Highlight deleted'),
                duration: Duration(seconds: 2),
                behavior: SnackBarBehavior.floating,
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _loadChapter(dynamic identifier, {bool syncAudio = false}) async {
    _flushEpubProgressSync();
    setState(() {
      _isLoading = true;
      _error = null;
      _activeIdentifier = identifier;
    });

    final readerRepo = ref.read(readerRepositoryProvider);
    try {
      final ch = await readerRepo.loadChapter(widget.bookId, identifier);
      if (mounted) {
        setState(() {
          _currentChapter = ch;
          _activeIdentifier = ch.id.isNotEmpty ? ch.id : identifier;
          _isLoading = false;
        });
        final spine = _spine.isNotEmpty
            ? _spine
            : (ref.read(bookDetailProvider(widget.bookId)).book?.spine ?? const []);
        final idx = _getSpineIndex(spine);
        final progress = spine.isNotEmpty && idx >= 0
            ? (idx + 1) / spine.length
            : (ch.chapterIndex > 0 ? 0.05 : 0.0);
        _scheduleEpubProgressSync(
          progress: progress,
          chapterIndex: ch.chapterIndex,
        );
        if (syncAudio && ch.chapterIndex > 0) {
          final firstSeg =
              _readalongManifest?.firstSegmentForChapter(ch.chapterIndex);
          if (firstSeg != null) {
            unawaited(
              _seekAudioToPosition(
                targetPosition: _segmentStartDuration(firstSeg),
                targetSegment: firstSeg,
                book: ref.read(bookDetailProvider(widget.bookId)).book,
                autoPlayIfPaused: false,
                loadIfIdle: false,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  void _showTypographySheet() {
    final readerTheme = AppTheme.buildTheme(ref.read(readerSettingsProvider).themeMode);
    final colors = readerTheme.extension<ShelfdColors>() ?? ShelfdColors.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg)),
      ),
      builder: (ctx) => const _TypographySheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<BookDetailState>(bookDetailProvider(widget.bookId), (prev, next) {
      final loadedBook = next.book;
      if (loadedBook != null &&
          ref.read(audioPlayerProvider).book?.id == widget.bookId) {
        ref.read(audioPlayerProvider.notifier).syncBookMetadata(loadedBook);
      }
    });
    final bookDetailState = ref.watch(bookDetailProvider(widget.bookId));
    final book = bookDetailState.book;

    if (book != null && book.isFixedLayout) {
      return FixedLayoutReader(
        book: book,
        initialChapterIdentifier: widget.chapterIdentifier ?? widget.chapterIndex,
        initialReadalongManifest: _readalongManifest,
      );
    }

    final effectiveSpine = _spine.isNotEmpty ? _spine : (book?.spine ?? const []);
    ref.listen<AudioPlayerState>(audioPlayerProvider, (prev, next) {
      _onAudioStateChanged(next, effectiveSpine, previousState: prev);
    });
    final audioState = ref.watch(audioPlayerProvider);
    final pipState = ref.watch(readalongPipProvider);
    final isPipOpen = pipState.isOpen && pipState.bookId == widget.bookId;
    final isThisBookPlaying =
        audioState.book?.id == widget.bookId && audioState.isPlaying;
    final hasReadalong = (book?.canReadAlong ?? false) ||
        (_readalongManifest?.hasReadalong ?? false) ||
        (_readalongManifest?.segments.isNotEmpty ?? false);

    final settings = ref.watch(readerSettingsProvider);
    final theme = AppTheme.buildTheme(settings.themeMode);
    final colors = theme.extension<ShelfdColors>() ?? ShelfdColors.of(context);
    final spineIdx = _getSpineIndex(effectiveSpine);

    final chapterHighlights = (bookDetailState.book?.highlights ?? const []).where((h) {
      if (_currentChapter == null) return false;
      if (h.chapterId != null && h.chapterId!.isNotEmpty) {
        return h.chapterId == _currentChapter!.id;
      }
      return false;
    }).toList();

    final blocks = parseReaderBlocks(_currentChapter?.content ?? '');
    final readalongSpansByBlock = hasReadalong
        ? _getCachedReadalongSpans(blocks)
        : const <int, List<ReadalongBlockSpanRange>>{};

    final canPrev = effectiveSpine.isNotEmpty
        ? spineIdx > 0
        : (_currentChapter != null ? _currentChapter!.chapterIndex > 1 : false);
    final canNext = effectiveSpine.isNotEmpty
        ? (spineIdx >= 0 && spineIdx < effectiveSpine.length - 1)
        : true;

    VoidCallback? onPrev;
    if (canPrev) {
      onPrev = () {
        if (effectiveSpine.isNotEmpty && spineIdx > 0) {
          _loadChapter(effectiveSpine[spineIdx - 1].id, syncAudio: true);
        } else if (_currentChapter != null && _currentChapter!.chapterIndex > 1) {
          _loadChapter(_currentChapter!.chapterIndex - 1, syncAudio: true);
        }
      };
    }

    VoidCallback? onNext;
    if (canNext) {
      onNext = () {
        if (effectiveSpine.isNotEmpty && spineIdx >= 0 && spineIdx < effectiveSpine.length - 1) {
          _loadChapter(effectiveSpine[spineIdx + 1].id, syncAudio: true);
        } else if (_currentChapter != null) {
          _loadChapter(_currentChapter!.chapterIndex + 1, syncAudio: true);
        }
      };
    }

    String? resolvedTitle;
    if (_currentChapter?.title != null) {
      final t = _currentChapter!.title.trim();
      final isSyntheticId = t.isEmpty ||
          RegExp(r'^Chapter\s+([0-9A-HJKMNP-TV-Z]{26}|[0-9a-fA-F-]{36})$', caseSensitive: false).hasMatch(t) ||
          RegExp(r'^([0-9A-HJKMNP-TV-Z]{26}|[0-9a-fA-F-]{36})$', caseSensitive: false).hasMatch(t);
      if (!isSyntheticId) {
        resolvedTitle = t;
      }
    }

    final spineTitle = effectiveSpine.isNotEmpty && spineIdx >= 0 ? effectiveSpine[spineIdx].title : null;
    final displayTitle = resolvedTitle ??
        spineTitle ??
        (_currentChapter != null && _currentChapter!.chapterIndex > 0
            ? 'Chapter ${_currentChapter!.chapterIndex}'
            : 'Reader');

    return Theme(
      data: theme,
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(
          backgroundColor: colors.background,
          foregroundColor: colors.ink,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () {
              if (context.canPop()) {
                context.pop();
              } else {
                context.go('/reader/${widget.bookId}');
              }
            },
          ),
          title: Text(
            displayTitle,
            style: AppTypography.titleSerif(
              fontSize: 16,
              color: colors.ink,
            ),
          ),
          actions: [
            if (hasReadalong) ...[
              IconButton(
                key: const Key('readalong-play-pause-button'),
                icon: Icon(
                  isThisBookPlaying
                      ? Icons.pause_circle_filled_rounded
                      : Icons.play_circle_fill_rounded,
                  color: colors.accentPrimary,
                ),
                tooltip: isThisBookPlaying ? 'Pause Read-Along' : 'Play Read-Along',
                onPressed: () => _toggleReadalongPlayback(book),
              ),
              IconButton(
                key: const Key('readalong-autoturn-toggle'),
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
                  icon: Icon(
                    isPipOpen
                        ? Icons.picture_in_picture_rounded
                        : Icons.picture_in_picture_alt_rounded,
                    color: isPipOpen ? colors.accentPrimary : colors.ink,
                  ),
                  tooltip: isPipOpen ? 'Close Pop-out Read-Along' : 'Pop out Read-Along',
                  onPressed: () {
                    final targetBook = book ??
                        Book(
                          id: widget.bookId,
                          title: displayTitle,
                          hasReadalong: true,
                          spine: effectiveSpine,
                        );
                    final manifest = _readalongManifest ??
                        ReadalongManifest(bookId: widget.bookId, hasReadalong: true);
                    ref.read(readalongPipProvider.notifier).togglePopout(
                          book: targetBook,
                          manifest: manifest,
                          currentChapterIndex: _currentChapter?.chapterIndex,
                          currentChapterTitle: displayTitle,
                        );
                  },
                ),
              IconButton(
                key: const Key('readalong-cast-button'),
                icon: Icon(
                  audioState.isCasting ? Icons.cast_connected : Icons.cast,
                  color: audioState.isCasting ? colors.accentPrimary : colors.ink,
                ),
                tooltip: 'Cast audio',
                onPressed: () {
                  final targetBook = book ??
                      Book(
                        id: widget.bookId,
                        title: displayTitle,
                        hasReadalong: true,
                        spine: effectiveSpine,
                      );
                  showCastDeviceSheet(
                    context,
                    book: targetBook,
                    hasReadalong: true,
                  );
                },
              ),
              IconButton(
                key: const Key('switch_to_audiobook_button'),
                icon: const Icon(Icons.headphones_rounded),
                tooltip: 'Switch to Audiobook Player',
                onPressed: () => _switchToAudiobook(context),
              ),
            ],
            IconButton(
              icon: const Icon(Icons.bookmark_add_outlined),
              tooltip: 'Bookmark Location',
              onPressed: () {
                final title = displayTitle;
                final spineProgress = effectiveSpine.isNotEmpty && spineIdx >= 0
                    ? (spineIdx + 1) / effectiveSpine.length
                    : 0.0;
                ref.read(bookDetailProvider(widget.bookId).notifier).addBookmark(
                      title: title,
                      progress: spineProgress,
                      chapterId: _currentChapter?.id,
                    );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Bookmarked "$title"'),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
            ),
            IconButton(
              icon: const Icon(Icons.text_fields_rounded),
              tooltip: 'Typography Settings',
              onPressed: _showTypographySheet,
            ),
            Builder(
              builder: (innerContext) => IconButton(
                icon: const Icon(Icons.list_rounded),
                tooltip: 'Table of Contents',
                onPressed: () => Scaffold.of(innerContext).openEndDrawer(),
              ),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Container(color: colors.subtleBorder, height: 1),
          ),
        ),
        endDrawer: Drawer(
          backgroundColor: colors.surface,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(AppTokens.space20),
                  child: Text(
                    'Table of Contents',
                    style: AppTypography.titleSerif(
                      fontSize: 20,
                      color: colors.ink,
                    ),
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
                        final chapterIdx =
                            _currentChapter?.chapterIndex ?? widget.chapterIndex ?? 1;
                        final title = book?.title ?? displayTitle;
                        Navigator.of(context).pop();
                        showPreviouslyOnSheet(
                          context,
                          bookId: widget.bookId,
                          bookTitle: title,
                          chapterIndex: chapterIdx,
                        );
                      },
                    ),
                  ),
                ),
                Divider(color: colors.subtleBorder, height: 1),
                Expanded(
                  child: effectiveSpine.isNotEmpty
                      ? ListView.builder(
                          itemCount: effectiveSpine.length,
                          itemBuilder: (context, idx) {
                            final item = effectiveSpine[idx];
                            final isSelected = idx == spineIdx;
                            return ListTile(
                              selected: isSelected,
                              selectedTileColor: colors.container,
                              title: Text(
                                item.title,
                                style: isSelected
                                    ? AppTypography.titleSerif(
                                        fontSize: 15,
                                        color: colors.accentPrimary,
                                      )
                                    : AppTypography.bodySans(
                                        fontSize: 14,
                                        color: colors.ink,
                                      ),
                              ),
                              onTap: () {
                                Navigator.of(context).pop();
                                _loadChapter(item.id, syncAudio: true);
                              },
                            );
                          },
                        )
                      : ListView.builder(
                          itemCount: 20,
                          itemBuilder: (context, idx) {
                            final chapterNum = idx + 1;
                            final isSelected = chapterNum == (_currentChapter?.chapterIndex ?? 1);
                            return ListTile(
                              selected: isSelected,
                              selectedTileColor: colors.container,
                              title: Text(
                                'Chapter $chapterNum',
                                style: isSelected
                                    ? AppTypography.titleSerif(
                                        fontSize: 15,
                                        color: colors.accentPrimary,
                                      )
                                    : AppTypography.bodySans(
                                        fontSize: 14,
                                        color: colors.ink,
                                      ),
                              ),
                              onTap: () {
                                Navigator.of(context).pop();
                                _loadChapter(chapterNum, syncAudio: true);
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
        bottomNavigationBar: Container(
          decoration: BoxDecoration(
            color: colors.background,
            border: Border(top: BorderSide(color: colors.subtleBorder)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: AppTokens.space20, vertical: 8),
          child: SafeArea(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: Icon(Icons.chevron_left_rounded, color: onPrev != null ? colors.ink : colors.mutedInk),
                  onPressed: onPrev,
                ),
                Expanded(
                  child: Text(
                    '$displayTitle • 8 mins left',
                    textAlign: TextAlign.center,
                    style: AppTypography.bodySans(
                      fontSize: 12,
                      color: colors.mutedInk,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.chevron_right_rounded, color: onNext != null ? colors.ink : colors.mutedInk),
                  onPressed: onNext,
                ),
              ],
            ),
          ),
        ),
        body: _isLoading
            ? Center(child: CircularProgressIndicator(color: colors.accentPrimary))
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppTokens.space24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.error_outline, size: 36, color: colors.errorText),
                          const SizedBox(height: AppTokens.space12),
                          Text('Failed to load chapter', style: AppTypography.titleSerif(fontSize: 18, color: colors.ink)),
                          const SizedBox(height: AppTokens.space8),
                          Text(_error!, textAlign: TextAlign.center, style: AppTypography.bodySans(fontSize: 13, color: colors.secondaryInk)),
                          const SizedBox(height: AppTokens.space16),
                          ElevatedButton(
                            onPressed: () => _loadChapter(_activeIdentifier ?? 1),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: AppTokens.maxReadingWidth),
                      child: SelectionArea(
                        onSelectionChanged: (content) {
                          _selectedText = content?.plainText;
                        },
                        contextMenuBuilder: (context, selectableRegionState) {
                          final text = _selectedText;
                          if (text == null || text.trim().isEmpty) {
                            return const SizedBox.shrink();
                          }

                          // Check if selection matches or overlaps an existing highlight in this chapter
                          final trimmed = text.trim();
                          Highlight? matchedHighlight;
                          for (final hl in chapterHighlights) {
                            final hlText = hl.selectedText.trim();
                            if (hlText.isNotEmpty && (hlText.contains(trimmed) || trimmed.contains(hlText))) {
                              matchedHighlight = hl;
                              break;
                            }
                          }

                          final targetHl = matchedHighlight;

                          return KindleSelectionToolbar(
                            anchors: selectableRegionState.contextMenuAnchors,
                            selectedColor: targetHl?.highlightColor,
                            onColorSelected: (color) {
                              selectableRegionState.hideToolbar();
                              if (targetHl != null) {
                                // Update color of existing highlight
                                ref.read(bookDetailProvider(widget.bookId).notifier).removeHighlight(targetHl.id);
                                _createHighlight(
                                  selectedText: targetHl.selectedText,
                                  color: color,
                                  blocks: blocks,
                                  note: targetHl.note,
                                );
                              } else {
                                _createHighlight(
                                  selectedText: text,
                                  color: color,
                                  blocks: blocks,
                                );
                              }
                            },
                            onAddNote: () {
                              selectableRegionState.hideToolbar();
                              if (targetHl != null) {
                                _showAddNoteSheet(
                                  selectedText: targetHl.selectedText,
                                  blocks: blocks,
                                  initialNote: targetHl.note,
                                  initialColor: targetHl.highlightColor,
                                  existingHighlightId: targetHl.id,
                                );
                              } else {
                                _showAddNoteSheet(
                                  selectedText: text,
                                  blocks: blocks,
                                );
                              }
                            },
                            onCopy: () {
                              Clipboard.setData(ClipboardData(text: targetHl?.selectedText ?? text));
                              selectableRegionState.hideToolbar();
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Copied to clipboard'),
                                  duration: Duration(seconds: 1),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                            },
                            onDelete: targetHl != null
                                ? () {
                                    selectableRegionState.hideToolbar();
                                    ref.read(bookDetailProvider(widget.bookId).notifier).removeHighlight(targetHl.id);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('Highlight deleted'),
                                        duration: Duration(seconds: 2),
                                        behavior: SnackBarBehavior.floating,
                                      ),
                                    );
                                  }
                                : null,
                          );
                        },
                        child: ListView.builder(
                          padding: EdgeInsets.symmetric(
                            horizontal: Responsive.horizontalPadding(context),
                            vertical: AppTokens.space24,
                          ),
                          itemCount: blocks.length,
                          itemBuilder: (context, idx) {
                            return buildReaderBlockWidget(
                              block: blocks[idx],
                              settings: settings,
                              theme: theme,
                              highlights: chapterHighlights,
                              onHighlightTap: _showExistingHighlightSheet,
                              activeReadalongText: (_activeSegment != null &&
                                      (_currentChapter == null ||
                                          _currentChapter!.chapterIndex <= 0 ||
                                          _activeSegment!.chapterIndex <= 0 ||
                                          _activeSegment!.chapterIndex == _currentChapter!.chapterIndex))
                                  ? _activeSegment!.text
                                  : null,
                              readalongSpans: readalongSpansByBlock[idx] ?? const [],
                              onReadalongSegmentTap: hasReadalong
                                  ? (seg) => _handleReadalongSegmentTap(seg, book)
                                  : null,
                              hasActiveSelection: () => _selectedText?.trim().isNotEmpty ?? false,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
      ),
    );
  }
}

class _TypographySheet extends ConsumerWidget {
  const _TypographySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(readerSettingsProvider);
    final notifier = ref.read(readerSettingsProvider.notifier);
    final theme = AppTheme.buildTheme(settings.themeMode);
    final colors = theme.extension<ShelfdColors>() ?? ShelfdColors.of(context);

    final themePills = const [
      FilterPillItem(id: 'bone', label: 'Bone'),
      FilterPillItem(id: 'sepia', label: 'Sepia'),
      FilterPillItem(id: 'dark', label: 'Dark OLED'),
    ];

    final fontPills = const [
      FilterPillItem(id: 'serif', label: 'Serif'),
      FilterPillItem(id: 'sans', label: 'Sans'),
    ];

    return Theme(
      data: theme,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Reading Typography', style: AppTypography.titleSerif(fontSize: 18, color: colors.ink)),
              const SizedBox(height: AppTokens.space20),

              // Theme Selector (DRY FilterPillsRow)
              Text('Theme Palette', style: AppTypography.labelCaps(color: colors.mutedInk)),
              const SizedBox(height: AppTokens.space8),
              FilterPillsRow(
                items: themePills,
                selectedId: settings.themeMode.name,
                onSelected: (id) {
                  final mode = ReadingThemeMode.values.firstWhere((m) => m.name == id);
                  notifier.setThemeMode(mode);
                },
              ),
              const SizedBox(height: AppTokens.space20),

              // Font Family Selector
              Text('Font Style', style: AppTypography.labelCaps(color: colors.mutedInk)),
              const SizedBox(height: AppTokens.space8),
              FilterPillsRow(
                items: fontPills,
                selectedId: settings.isSerif ? 'serif' : 'sans',
                onSelected: (id) => notifier.setFontFamily(id == 'serif'),
              ),
              const SizedBox(height: AppTokens.space20),

              // Font Size Slider
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Font Size', style: AppTypography.labelCaps(color: colors.mutedInk)),
                  Text('${settings.fontSize.round()} pt', style: AppTypography.mono(fontSize: 13, color: colors.secondaryInk)),
                ],
              ),
              Row(
                children: [
                  Text('A', style: AppTypography.titleSerif(fontSize: 13, fontWeight: FontWeight.bold, color: colors.secondaryInk)),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: colors.accentPrimary,
                        inactiveTrackColor: colors.containerHigh,
                        thumbColor: colors.accentPrimary,
                      ),
                      child: Slider(
                        value: settings.fontSize,
                        min: 14.0,
                        max: 26.0,
                        divisions: 6,
                        onChanged: (val) => notifier.setFontSize(val),
                      ),
                    ),
                  ),
                  Text('A', style: AppTypography.titleSerif(fontSize: 20, fontWeight: FontWeight.bold, color: colors.secondaryInk)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}


