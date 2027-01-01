import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/playback.dart';
import '../platform/audio/pip_bridge.dart';
import 'playback_controller.dart';
import 'session_controller.dart';

final pipBridgeProvider = Provider<ReadalongPipBridge>((ref) {
  final bridge = createReadalongPipBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

class PipState {
  final bool isSupported;
  final bool isOpen;
  final String? bookId;

  const PipState({
    this.isSupported = false,
    this.isOpen = false,
    this.bookId,
  });
}

class PipController extends Notifier<PipState> {
  void Function()? _clockListener;
  Object? _attachedClock;

  @override
  PipState build() {
    final bridge = ref.watch(pipBridgeProvider);
    ref.watch(activeScopeKeyProvider);

    ref.onDispose(() {
      _detachClockListener();
      bridge.close();
    });

    return PipState(isSupported: bridge.isSupported);
  }

  void _detachClockListener() {
    final listener = _clockListener;
    final clock = _attachedClock;
    if (listener != null && clock != null) {
      (clock as dynamic).removeListener(listener);
    }
    _clockListener = null;
    _attachedClock = null;
  }

  ReadalongPipSnapshot? _buildSnapshot() {
    final playback = ref.read(playbackControllerProvider);
    final book = playback.book;
    if (book == null) return null;
    final pos = ref.read(playbackClockProvider).value;
    final manifest = playback.readalongManifest;
    final seg = manifest?.segmentAt(pos.inMilliseconds / 1000.0);
    final activeIdx =
        (manifest != null && seg != null) ? manifest.segments.indexOf(seg) : -1;
    final baseUrl = ref.read(shelfdHttpClientProvider).baseUrl;
    final chapterId = (seg?.chapterIndex ?? 1).toString();
    final pageUrl = book.isFixedLayout
        ? buildFixedLayoutPageUrl(
            baseUrl: baseUrl,
            bookId: book.id,
            chapterIdentifier: chapterId,
          )
        : null;

    return ReadalongPipSnapshot(
      bookId: book.id,
      bookTitle: book.title,
      authorDisplay: book.authorDisplay,
      coverUrl: book.coverUrl,
      chapterTitle: playback.activeChapterAt(pos)?.title ?? '',
      isFixedLayout: book.isFixedLayout,
      pageUrl: pageUrl,
      chapterHref: seg?.chapterHref ?? '',
      fragmentId: seg?.fragmentId ?? '',
      activeClass: manifest?.activeClass ?? '-epub-media-overlay-active',
      playbackActiveClass:
          manifest?.playbackActiveClass ?? '-epub-media-overlay-playing',
      activeSegmentIndex: activeIdx,
      segments: [
        if (manifest != null)
          for (final s in manifest.segments)
            ReadalongPipSegment(
              text: s.text,
              globalBegin: s.globalBegin,
              fragmentId: s.fragmentId,
              chapterIndex: s.chapterIndex,
            ),
      ],
      isPlaying: playback.status == AudioPlaybackStatus.playing,
      position: pos,
      duration: playback.duration,
      speed: playback.speed,
    );
  }

  Future<bool> open() async {
    final bridge = ref.read(pipBridgeProvider);
    if (!bridge.isSupported) return false;
    final initial = _buildSnapshot();
    if (initial == null) return false;

    final playbackNotifier = ref.read(playbackControllerProvider.notifier);
    final opened = await bridge.open(
      initial,
      ReadalongPipCallbacks(
        onTogglePlayPause: () => playbackNotifier.togglePlayPause(),
        onSkipBackward: () => playbackNotifier.skipBy(const Duration(seconds: -15)),
        onSkipForward: () => playbackNotifier.skipBy(const Duration(seconds: 30)),
        onSeek: (pos) => playbackNotifier.seek(pos),
        onCycleSpeed: () => playbackNotifier.cycleSpeed(),
        onClosed: () {
          _detachClockListener();
          state = PipState(isSupported: bridge.isSupported, isOpen: false);
        },
      ),
    );
    if (opened) {
      _detachClockListener();
      final clock = ref.read(playbackClockProvider);
      _attachedClock = clock;
      _clockListener = () {
        if (!bridge.isOpen) return;
        final snap = _buildSnapshot();
        if (snap != null) bridge.update(snap);
      };
      clock.addListener(_clockListener!);
      state = PipState(
        isSupported: bridge.isSupported,
        isOpen: true,
        bookId: initial.bookId,
      );
    }
    return opened;
  }

  void close() {
    _detachClockListener();
    final bridge = ref.read(pipBridgeProvider);
    bridge.close();
    state = PipState(isSupported: bridge.isSupported, isOpen: false);
  }
}

final pipControllerProvider =
    NotifierProvider<PipController, PipState>(PipController.new);
