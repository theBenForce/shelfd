import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../domain/book.dart';
import '../../../../domain/playback.dart';
import '../../../../domain/reader.dart';
import '../../../../platform/html_frame/html_frame.dart';
import '../../../../state/playback_controller.dart';
import '../../../../state/reading_session.dart';
import '../../../design/primitives.dart';
import '../../../design/tokens.dart';

class FixedLayoutEpubReader extends ConsumerStatefulWidget {
  final ReadingSessionArgs sessionArgs;
  final ReadingSessionState session;
  final Book book;
  final SpreadMode spreadMode;
  final VoidCallback? onToggleControls;

  const FixedLayoutEpubReader({
    super.key,
    required this.sessionArgs,
    required this.session,
    required this.book,
    required this.spreadMode,
    this.onToggleControls,
  });

  @override
  ConsumerState<FixedLayoutEpubReader> createState() =>
      _FixedLayoutEpubReaderState();
}

class _FixedLayoutEpubReaderState extends ConsumerState<FixedLayoutEpubReader>
    with WidgetsBindingObserver {
  SpineItem? _anchorPage;
  ValueNotifier<Duration>? _clock;
  List<FixedSpread> _currentSpreads = const [];
  int _currentSpreadIndex = 0;
  DateTime? _guardUntil;
  Duration? _pendingSeekTarget;
  final Map<String, String> _lastSentHighlight = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncAnchorFromSession();
    _attachClockListener();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref
            .read(readingSessionProvider(widget.sessionArgs).notifier)
            .ensureMediaCookieOnResume(),
      );
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(
        ref
            .read(readingSessionProvider(widget.sessionArgs).notifier)
            .flushProgress(),
      );
    }
  }

  @override
  void didUpdateWidget(covariant FixedLayoutEpubReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.activeChapterIndex !=
        widget.session.activeChapterIndex) {
      _syncAnchorFromSession();
    }
    if (oldWidget.book.id != widget.book.id) {
      _lastSentHighlight.clear();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncReadalongHighlight();
    });
  }

  void _syncAnchorFromSession() {
    final spine = widget.book.spine;
    if (spine.isEmpty) {
      _anchorPage = null;
      return;
    }
    final idx = widget.session.activeChapterIndex;
    for (final item in spine) {
      if (item.chapterIndex == idx) {
        _anchorPage = item;
        return;
      }
    }
    if (idx >= 1 && idx <= spine.length) {
      _anchorPage = spine[idx - 1];
      return;
    }
    _anchorPage ??= spine.first;
  }

  void _attachClockListener() {
    final nextClock = ref.read(playbackClockProvider);
    if (_clock == nextClock) return;
    _clock?.removeListener(_onClockTick);
    _clock = nextClock;
    _clock!.addListener(_onClockTick);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.removeListener(_onClockTick);
    super.dispose();
  }

  String _viewKeyFor(SpineItem page) => '${widget.book.id}-${page.chapterIndex}';

  void _onClockTick() {
    if (!mounted) return;
    _syncReadalongHighlight();
  }

  ReadalongManifest? _effectiveManifest(PlaybackSessionState playback) =>
      widget.session.readalongManifest ?? playback.readalongManifest;

  void _syncReadalongHighlight() {
    final playback = ref.read(playbackControllerProvider);
    if (playback.book?.id != widget.book.id ||
        playback.mode != AudioPlaybackMode.readalong) {
      return;
    }
    final manifest = _effectiveManifest(playback);
    if (manifest == null || _currentSpreads.isEmpty) return;

    final clockPos = _clock?.value ?? Duration.zero;
    final now = DateTime.now();
    final inGuard = _guardUntil != null && now.isBefore(_guardUntil!);
    if (inGuard) {
      final seekTarget = _pendingSeekTarget;
      if (seekTarget == null) return;
      if (clockPos.inMilliseconds - seekTarget.inMilliseconds < -250) {
        // Ignore stale pre-seek ticks so the spread cannot snap backward.
        return;
      }
    } else if (_pendingSeekTarget != null) {
      _pendingSeekTarget = null;
      _guardUntil = null;
    }

    final seg = manifest.segmentAt(clockPos.inMilliseconds / 1000.0);
    final spine = widget.book.spine;
    final spread = _currentSpreads[_currentSpreadIndex];

    if (seg != null && playback.isPlaying && !inGuard) {
      final targetPage = findSpinePageForSegment(spine, seg);
      if (targetPage != null && !spread.containsSpineItem(targetPage)) {
        _anchorPage = targetPage;
        unawaited(
          ref
              .read(readingSessionProvider(widget.sessionArgs).notifier)
              .goToChapter(targetPage.chapterIndex, persistProgress: true),
        );
        return;
      }
    }

    final visiblePages = <SpineItem>[
      ?spread.leftPage,
      spread.rightPage,
    ];

    for (final page in visiblePages) {
      final viewKey = _viewKeyFor(page);
      final matchesPage =
          seg != null && segmentMatchesSpinePage(spine, seg, page);
      final fragment = matchesPage
          ? (seg.fragmentId.isNotEmpty ? seg.fragmentId : seg.parId)
          : '';
      final cacheVal = '$fragment|${playback.isPlaying}';
      if (_lastSentHighlight[viewKey] == cacheVal) continue;
      _lastSentHighlight[viewKey] = cacheVal;
      highlightHtmlFrame(
        targetViewKey: viewKey,
        bookId: widget.book.id,
        chapterHref: page.href ?? seg?.chapterHref,
        fragmentId: fragment,
        activeClass: manifest.activeClass,
        playbackActiveClass: manifest.playbackActiveClass,
        playing: playback.isPlaying,
      );
    }
  }

  void _navigateToSpread(int nextIndex) {
    if (_currentSpreads.isEmpty) return;
    final clamped = nextIndex.clamp(0, _currentSpreads.length - 1);
    if (clamped == _currentSpreadIndex) return;
    final targetSpread = _currentSpreads[clamped];
    final anchor = targetSpread.leftPage ?? targetSpread.rightPage;

    _anchorPage = anchor;
    _guardUntil = DateTime.now().add(const Duration(milliseconds: 800));
    _pendingSeekTarget = null;

    final sessionNotifier =
        ref.read(readingSessionProvider(widget.sessionArgs).notifier);
    unawaited(
      sessionNotifier.goToChapter(anchor.chapterIndex, persistProgress: true),
    );

    final playback = ref.read(playbackControllerProvider);
    if (playback.book?.id == widget.book.id &&
        playback.mode == AudioPlaybackMode.readalong) {
      final manifest = _effectiveManifest(playback);
      final firstSeg =
          firstSegmentForSpinePage(widget.book.spine, manifest, anchor);
      if (firstSeg != null) {
        final seekTarget = ReadalongManifest.segmentSeekDuration(firstSeg);
        _pendingSeekTarget = seekTarget;
        unawaited(
          ref.read(playbackControllerProvider.notifier).seek(seekTarget),
        );
      }
    }

    setState(() => _currentSpreadIndex = clamped);
  }

  void _handleReadalongClick(
    SpineItem page,
    String fragmentId, [
    double? relX,
    List<String>? candidateFragmentIds,
  ]) {
    final playback = ref.read(playbackControllerProvider);
    final manifest = _effectiveManifest(playback);
    if (manifest == null || manifest.segments.isEmpty) return;

    final candidates = <String>{
      if (fragmentId.trim().isNotEmpty) fragmentId.trim(),
      if (candidateFragmentIds != null)
        for (final id in candidateFragmentIds)
          if (id.trim().isNotEmpty) id.trim(),
    };
    if (candidates.isEmpty) return;

    ReadalongSegment? matched;
    for (final seg in manifest.segments) {
      if (!segmentMatchesSpinePage(widget.book.spine, seg, page)) continue;
      if (candidates.contains(seg.fragmentId) ||
          candidates.contains(seg.parId) ||
          candidates.contains(seg.overlayId)) {
        matched = seg;
        break;
      }
    }
    if (matched == null) return;

    final target = ReadalongManifest.segmentSeekDuration(matched);
    _pendingSeekTarget = target;
    _guardUntil = DateTime.now().add(const Duration(milliseconds: 800));
    final playbackNotifier = ref.read(playbackControllerProvider.notifier);
    if (playback.book?.id != widget.book.id) {
      unawaited(
        playbackNotifier.openOrSyncBook(
          widget.book,
          initialPosition: target.inMilliseconds / 1000.0,
          autoPlay: true,
          mode: AudioPlaybackMode.readalong,
        ),
      );
      return;
    }
    if (playback.mode != AudioPlaybackMode.readalong) {
      playbackNotifier.setPlaybackMode(AudioPlaybackMode.readalong);
    }
    unawaited(playbackNotifier.seek(target));
  }

  void _handlePageTap(double relX) {
    if (relX < 0.25) {
      _navigateToSpread(_currentSpreadIndex - 1);
    } else if (relX > 0.75) {
      _navigateToSpread(_currentSpreadIndex + 1);
    } else {
      widget.onToggleControls?.call();
    }
  }

  Widget _buildFrame({
    required String slotId,
    required SpineItem page,
    required double width,
    required double height,
    required String url,
  }) {
    final viewKey = _viewKeyFor(page);
    return HtmlPageFrame(
      key: ValueKey('frame-slot-$slotId'),
      slotId: slotId,
      viewKey: viewKey,
      url: url,
      width: width,
      height: height,
      authEpoch: widget.session.mediaCookieEpoch,
      onReadalongClick: (frag, [relX, candidates]) =>
          _handleReadalongClick(page, frag, relX, candidates),
      onToggleControls: widget.onToggleControls,
      onPageTap: _handlePageTap,
      onSwipePage: (delta) => _navigateToSpread(_currentSpreadIndex + delta),
      onAuthError: (code) => unawaited(
        ref
            .read(readingSessionProvider(widget.sessionArgs).notifier)
            .handleFrameAuthError(code),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final spine = widget.book.spine;
    if (spine.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.menu_book_outlined,
        title: 'No Pages Found',
        message: 'This fixed-layout book does not contain any readable pages.',
      );
    }

    final c = context.colors;
    final sessionNotifier =
        ref.read(readingSessionProvider(widget.sessionArgs).notifier);

    if (!widget.session.isMediaCookieReady) {
      if (widget.session.mediaCookieError != null) {
        return ColoredBox(
          color: c.background,
          child: ShelfdEmptyState(
            icon: Icons.lock_outline_rounded,
            title: 'Unable to Authorize Book Pages',
            message: widget.session.mediaCookieError!,
            action: ShelfdPrimaryButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              onPressed: () => unawaited(sessionNotifier.retryMediaCookie()),
            ),
          ),
        );
      }
      return ColoredBox(
        color: c.background,
        child: Center(
          child: CircularProgressIndicator(color: c.accentPrimary),
        ),
      );
    }

    return ColoredBox(
      color: c.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final allowTwoPage = switch (widget.spreadMode) {
            SpreadMode.singlePage => false,
            SpreadMode.twoPage => true,
            SpreadMode.auto =>
              constraints.maxWidth >= AppTokens.tabletBreakpoint &&
                  constraints.maxWidth > constraints.maxHeight,
          };
          final spreads =
              buildFixedSpreads(spine, allowTwoPage: allowTwoPage);
          final spreadIdx = findSpreadIndexForAnchor(
            spreads,
            _anchorPage,
            spine: spine,
            fallbackIdentifier: widget.session.activeChapterIndex,
          );
          _currentSpreads = spreads;
          _currentSpreadIndex = spreadIdx;
          final spread = spreads[spreadIdx];
          final canPrev = spreadIdx > 0;
          final canNext = spreadIdx + 1 < spreads.length;

          return Stack(
            fit: StackFit.expand,
            children: [
              if (spread.isSingle || spread.leftPage == null)
                _buildFrame(
                  slotId: 'right',
                  page: spread.rightPage,
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  url: sessionNotifier
                      .buildFixedPageUrl(spread.rightPage.chapterIndex),
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.max,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _buildFrame(
                        slotId: 'left',
                        page: spread.leftPage!,
                        width: constraints.maxWidth / 2,
                        height: constraints.maxHeight,
                        url: sessionNotifier
                            .buildFixedPageUrl(spread.leftPage!.chapterIndex),
                      ),
                    ),
                    Expanded(
                      child: _buildFrame(
                        slotId: 'right',
                        page: spread.rightPage,
                        width: constraints.maxWidth / 2,
                        height: constraints.maxHeight,
                        url: sessionNotifier
                            .buildFixedPageUrl(spread.rightPage.chapterIndex),
                      ),
                    ),
                  ],
                ),
              Positioned(
                left: AppTokens.space2,
                top: 0,
                bottom: 0,
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface.withValues(alpha: 0.78),
                      shape: BoxShape.circle,
                      border: Border.all(color: c.border),
                    ),
                    child: IconButton(
                      tooltip: 'Previous page',
                      onPressed:
                          canPrev ? () => _navigateToSpread(spreadIdx - 1) : null,
                      icon: Icon(
                        Icons.chevron_left_rounded,
                        color: canPrev ? c.ink : c.mutedInk,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: AppTokens.space2,
                top: 0,
                bottom: 0,
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface.withValues(alpha: 0.78),
                      shape: BoxShape.circle,
                      border: Border.all(color: c.border),
                    ),
                    child: IconButton(
                      tooltip: 'Next page',
                      onPressed:
                          canNext ? () => _navigateToSpread(spreadIdx + 1) : null,
                      icon: Icon(
                        Icons.chevron_right_rounded,
                        color: canNext ? c.ink : c.mutedInk,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
