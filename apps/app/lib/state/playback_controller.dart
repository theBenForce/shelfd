import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/http/media_auth.dart';
import '../domain/book.dart';
import '../domain/playback.dart';
import '../domain/reader.dart';
import '../platform/audio/audio_engine.dart';
import '../platform/audio/media_session.dart';
import 'session_controller.dart';

final audioPlayerEngineProvider = Provider<AudioPlayerEngine>((ref) {
  final engine = JustAudioPlayerEngine();
  ref.onDispose(() => unawaited(engine.dispose()));
  return engine;
});

final mediaSessionBridgeProvider = Provider<MediaSessionBridge>((ref) {
  final bridge = createMediaSessionBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

/// High-frequency (10 Hz) playback clock decoupled from [PlaybackSessionState]
/// so scrubber bars and read-along highlighting update without full tree rebuilds.
final playbackClockProvider = Provider<ValueNotifier<Duration>>((ref) {
  final notifier = ValueNotifier<Duration>(Duration.zero);
  ref.onDispose(notifier.dispose);
  return notifier;
});

class PlaybackSessionState {
  final Book? book;
  final String? fileId;
  final AudioPlaybackStatus status;
  final AudioPlaybackMode mode;
  final Duration position;
  final Duration duration;
  final double speed;
  final double volume;
  final List<AudioChapter> chapters;
  final List<ReadalongAudioTrack> audioTracks;
  final ReadalongManifest? readalongManifest;
  final SleepTimerSpec sleepTimer;
  final bool isCasting;
  final String? castDeviceName;
  final String? errorMessage;

  const PlaybackSessionState({
    this.book,
    this.fileId,
    this.status = AudioPlaybackStatus.idle,
    this.mode = AudioPlaybackMode.audiobook,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.speed = 1.0,
    this.volume = 1.0,
    this.chapters = const [],
    this.audioTracks = const [],
    this.readalongManifest,
    this.sleepTimer = const SleepTimerSpec(),
    this.isCasting = false,
    this.castDeviceName,
    this.errorMessage,
  });

  bool get hasBook => book != null;
  bool get isPlaying => status == AudioPlaybackStatus.playing;
  bool get isLoading => status == AudioPlaybackStatus.loading;
  bool get hasReadalong =>
      (book?.hasReadalong ?? false) || (readalongManifest?.hasReadalong ?? false);

  AudioChapter? activeChapterAt(Duration pos) {
    if (chapters.isEmpty) return null;
    final sec = pos.inMilliseconds / 1000.0;
    AudioChapter? match;
    for (final ch in chapters) {
      if (ch.startOffsetSec <= sec) {
        match = ch;
      } else {
        break;
      }
    }
    return match ?? chapters.first;
  }

  PlaybackSessionState copyWith({
    Book? book,
    bool clearBook = false,
    String? fileId,
    bool clearFileId = false,
    AudioPlaybackStatus? status,
    AudioPlaybackMode? mode,
    Duration? position,
    Duration? duration,
    double? speed,
    double? volume,
    List<AudioChapter>? chapters,
    List<ReadalongAudioTrack>? audioTracks,
    ReadalongManifest? readalongManifest,
    bool clearReadalongManifest = false,
    SleepTimerSpec? sleepTimer,
    bool? isCasting,
    String? castDeviceName,
    bool clearCastDeviceName = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PlaybackSessionState(
      book: clearBook ? null : (book ?? this.book),
      fileId: clearFileId ? null : (fileId ?? this.fileId),
      status: status ?? this.status,
      mode: mode ?? this.mode,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      speed: speed ?? this.speed,
      volume: volume ?? this.volume,
      chapters: chapters ?? this.chapters,
      audioTracks: audioTracks ?? this.audioTracks,
      readalongManifest: clearReadalongManifest
          ? null
          : (readalongManifest ?? this.readalongManifest),
      sleepTimer: sleepTimer ?? this.sleepTimer,
      isCasting: isCasting ?? this.isCasting,
      castDeviceName: clearCastDeviceName
          ? null
          : (castDeviceName ?? this.castDeviceName),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class PlaybackController extends Notifier<PlaybackSessionState> {
  static const List<double> speedPresets = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  AudioPlayerEngine? _localEngine;
  AudioPlayerEngine? _activeEngine;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  StreamSubscription<AudioPlaybackStatus>? _statusSub;
  Timer? _progressSaveTimer;
  Timer? _sleepTimer;
  int _lastReportedSecond = -1;
  int _loadSeq = 0;
  bool _disposed = false;
  int? _endOfChapterStartIndex;

  @override
  PlaybackSessionState build() {
    ref.watch(activeScopeKeyProvider);
    _localEngine = ref.watch(audioPlayerEngineProvider);
    _activeEngine = _localEngine;
    final bridge = ref.watch(mediaSessionBridgeProvider);
    _disposed = false;

    bridge.bindHandlers(
      MediaSessionActionHandlers(
        onPlay: () => unawaited(play()),
        onPause: () => unawaited(pause()),
        onStop: () => unawaited(stopAndClear()),
        onSeek: (pos) => unawaited(seek(pos)),
        onSkipForward: (sec) => unawaited(skipBy(Duration(seconds: sec))),
        onSkipBackward: (sec) => unawaited(skipBy(Duration(seconds: -sec))),
        onNextChapter: () => unawaited(skipChapter(1)),
        onPreviousChapter: () => unawaited(skipChapter(-1)),
      ),
    );

    _bindEngine(_activeEngine!);
    _progressSaveTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _onPeriodicProgressTick(),
    );

    ref.onDispose(() {
      _disposed = true;
      _sleepTimer?.cancel();
      _progressSaveTimer?.cancel();
      unawaited(_cancelEngineSubscriptions());
      bridge.clear();
    });

    return const PlaybackSessionState();
  }

  Future<void> _cancelEngineSubscriptions() async {
    await _posSub?.cancel();
    await _durSub?.cancel();
    await _statusSub?.cancel();
    _posSub = null;
    _durSub = null;
    _statusSub = null;
  }

  void _bindEngine(AudioPlayerEngine engine) {
    unawaited(_cancelEngineSubscriptions());
    final clock = ref.read(playbackClockProvider);

    _posSub = engine.positionStream.listen((pos) {
      if (_disposed) return;
      clock.value = pos;
      final sec = pos.inSeconds;
      if (sec != _lastReportedSecond) {
        _lastReportedSecond = sec;
        state = state.copyWith(position: pos);
        _syncMediaSessionState();
        _checkEndOfChapterSleep(pos);
      }
    });

    _durSub = engine.durationStream.listen((dur) {
      if (_disposed || dur == null || dur <= Duration.zero) return;
      if (dur != state.duration) {
        state = state.copyWith(duration: dur);
        _syncMediaSessionMetadata();
      }
    });

    _statusSub = engine.statusStream.listen((status) {
      if (_disposed) return;
      if (status != state.status) {
        state = state.copyWith(status: status);
        _syncMediaSessionState();
        if (status == AudioPlaybackStatus.completed) {
          unawaited(_saveProgress(isCompleted: true));
        }
      }
    });
  }

  void _onPeriodicProgressTick() {
    if (_disposed || state.book == null || state.isCasting) return;
    if (state.status == AudioPlaybackStatus.playing) {
      unawaited(_saveProgress(isCompleted: false));
    }
  }

  void _checkEndOfChapterSleep(Duration pos) {
    if (state.sleepTimer.option != SleepTimerOption.endOfChapter) return;
    if (state.chapters.isEmpty || _endOfChapterStartIndex == null) return;
    final current = state.activeChapterAt(pos);
    if (current != null && current.chapterIndex > _endOfChapterStartIndex!) {
      unawaited(_completeSleepTimer());
    }
  }

  Future<void> _completeSleepTimer() async {
    final restoreVol = state.sleepTimer.preFadeVolume;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _endOfChapterStartIndex = null;
    state = state.copyWith(
      sleepTimer: SleepTimerSpec(preFadeVolume: restoreVol),
      volume: restoreVol,
    );
    await pause();
    await _activeEngine?.setVolume(restoreVol);
  }

  void _syncMediaSessionMetadata() {
    final book = state.book;
    if (book == null) return;
    final http = ref.read(shelfdHttpClientProvider);
    ref.read(mediaSessionBridgeProvider).updateMetadata(
          AudioMediaMetadata.fromBook(
            book: book,
            mode: state.mode,
            duration: state.duration,
            baseUrl: http.baseUrl,
            token: http.token,
            activeChapter: state.activeChapterAt(
              ref.read(playbackClockProvider).value,
            ),
          ),
        );
  }

  void _syncMediaSessionState() {
    if (state.book == null) return;
    ref.read(mediaSessionBridgeProvider).updatePlaybackState(
          status: state.status,
          position: ref.read(playbackClockProvider).value,
          duration: state.duration,
          speed: state.speed,
        );
  }

  Future<void> loadBook(
    Book book, {
    double? initialPosition,
    bool autoPlay = true,
    String? fileId,
    AudioPlaybackMode? mode,
  }) =>
      openOrSyncBook(
        book,
        initialPosition: initialPosition,
        autoPlay: autoPlay,
        fileId: fileId,
        mode: mode,
      );

  Future<void> openOrSyncBook(
    Book book, {
    double? initialPosition,
    bool autoPlay = true,
    String? fileId,
    AudioPlaybackMode? mode,
  }) async {
    final sameBook = state.book?.id == book.id && state.fileId == fileId;
    if (sameBook && state.status != AudioPlaybackStatus.idle) {
      if (mode != null && mode != state.mode) {
        setPlaybackMode(mode);
      }
      if (initialPosition != null) {
        await seek(Duration(milliseconds: (initialPosition * 1000).round()));
      } else if (isPlaybackPositionAtEnd(
        ref.read(playbackClockProvider).value,
        state.duration,
      )) {
        await seek(Duration.zero);
      }
      if (autoPlay && state.status != AudioPlaybackStatus.playing) {
        await play();
      }
      return;
    }

    final seq = ++_loadSeq;
    final readerApi = ref.read(readerApiProvider);
    final http = ref.read(shelfdHttpClientProvider);
    final effectiveMode = mode ??
        ((book.hasReadalong && !book.isAudiobook)
            ? AudioPlaybackMode.readalong
            : AudioPlaybackMode.audiobook);

    final initialDur = Duration(
      milliseconds: ((book.durationSeconds ?? 0) * 1000).round(),
    );
    state = PlaybackSessionState(
      book: book,
      fileId: fileId,
      status: AudioPlaybackStatus.loading,
      mode: effectiveMode,
      duration: initialDur,
      speed: state.speed,
      volume: state.volume,
      isCasting: state.isCasting,
      castDeviceName: state.castDeviceName,
    );

    try {
      final results = await Future.wait([
        readerApi.getAudiobookChapters(book.id).catchError((_) => const <AudioChapter>[]),
        initialPosition == null
            ? readerApi.getAudiobookProgress(book.id).catchError((_) => null)
            : Future<AudiobookProgress?>.value(null),
        (book.hasReadalong || book.canReadAlong)
            ? readerApi.getBookReadalong(book.id).catchError((_) => null)
            : Future<ReadalongManifest?>.value(null),
      ]);
      if (_disposed || seq != _loadSeq) return;

      final chapters = results[0] as List<AudioChapter>;
      final saved = results[1] as AudiobookProgress?;
      final manifest = results[2] as ReadalongManifest?;

      final startSec = initialPosition ?? saved?.positionSeconds ?? 0.0;
      final savedSpeed = saved?.speed ?? state.speed;
      final tracks = manifest?.audioTracks ?? const <ReadalongAudioTrack>[];
      final totalDur = Duration(
        milliseconds: (((manifest?.durationSeconds ?? book.durationSeconds) ?? 0) * 1000).round(),
      );
      final clampedStart = (totalDur > Duration.zero &&
              isPlaybackPositionAtEnd(
                Duration(milliseconds: (startSec * 1000).round()),
                totalDur,
              ))
          ? Duration.zero
          : Duration(milliseconds: (startSec * 1000).round());

      state = state.copyWith(
        chapters: chapters,
        audioTracks: tracks,
        readalongManifest: manifest,
        speed: savedSpeed > 0 ? savedSpeed : 1.0,
        duration: totalDur > Duration.zero ? totalDur : state.duration,
        position: clampedStart,
      );
      ref.read(playbackClockProvider).value = clampedStart;

      await _loadIntoEngine(
        engine: _activeEngine!,
        book: book,
        fileId: fileId,
        audioTracks: tracks,
        startPosition: clampedStart,
        speed: state.speed,
        baseUrl: http.baseUrl,
        token: http.token,
      );
      if (_disposed || seq != _loadSeq) return;

      _syncMediaSessionMetadata();
      if (autoPlay) {
        await _activeEngine!.play();
      }
    } catch (e) {
      if (_disposed || seq != _loadSeq) return;
      state = state.copyWith(
        status: AudioPlaybackStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> _loadIntoEngine({
    required AudioPlayerEngine engine,
    required Book book,
    required String? fileId,
    required List<ReadalongAudioTrack> audioTracks,
    required Duration startPosition,
    required double speed,
    required String baseUrl,
    required String? token,
  }) async {
    final readerApi = ref.read(readerApiProvider);
    final metadata = AudioMediaMetadata.fromBook(
      book: book,
      mode: state.mode,
      duration: state.duration,
      baseUrl: baseUrl,
      token: token,
      activeChapter: state.activeChapterAt(startPosition),
    );
    if (audioTracks.length > 1) {
      final sources = [
        for (final tr in audioTracks)
          AudioTrackSource(
            url: readerApi.resolveMediaStreamUrl(tr.streamUrl),
            globalBegin: tr.globalBegin,
            globalEnd: tr.globalEnd,
          ),
      ];
      final headers = buildOriginScopedHeaders(
        serverBaseUrl: baseUrl,
        targetUrl: sources.first.url,
        token: token,
      );
      await engine.setPlaylist(
        sources,
        initialPosition: startPosition,
        metadata: metadata,
        headers: headers.isNotEmpty ? headers : null,
      );
    } else {
      final streamUrl = audioTracks.isNotEmpty
          ? readerApi.resolveMediaStreamUrl(audioTracks.first.streamUrl)
          : readerApi.buildAudioStreamUrl(book.id, fileId: fileId);
      final headers = buildOriginScopedHeaders(
        serverBaseUrl: baseUrl,
        targetUrl: streamUrl,
        token: token,
      );
      await engine.setUrl(
        streamUrl,
        initialPosition: startPosition,
        metadata: metadata,
        headers: headers.isNotEmpty ? headers : null,
      );
    }
    await engine.setSpeed(speed);
    await engine.setVolume(state.volume);
  }

  void setPlaybackMode(AudioPlaybackMode mode) {
    if (state.mode == mode) return;
    state = state.copyWith(mode: mode);
    _syncMediaSessionMetadata();
  }

  Future<void> play() async {
    if (state.book == null) return;
    if (isPlaybackPositionAtEnd(
      ref.read(playbackClockProvider).value,
      state.duration,
    )) {
      await seek(Duration.zero);
    }
    await _activeEngine?.play();
  }

  Future<void> pause() async {
    await _activeEngine?.pause();
    if (state.book != null) {
      await _saveProgress(isCompleted: false);
    }
  }

  Future<void> togglePlayPause() async {
    if (state.isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> seek(Duration position) async {
    final max = state.duration;
    final clamped = position < Duration.zero
        ? Duration.zero
        : (max > Duration.zero && position > max ? max : position);
    ref.read(playbackClockProvider).value = clamped;
    _lastReportedSecond = clamped.inSeconds;
    state = state.copyWith(position: clamped);
    await _activeEngine?.seek(clamped);
    _syncMediaSessionState();
    if (state.book != null) {
      unawaited(_saveProgress(isCompleted: false));
    }
  }

  Future<void> skipBy(Duration delta) async {
    final current = ref.read(playbackClockProvider).value;
    await seek(current + delta);
  }

  Future<void> skipChapter(int delta) async {
    if (state.chapters.isEmpty) return;
    final current = state.activeChapterAt(ref.read(playbackClockProvider).value);
    final idx = current != null ? state.chapters.indexOf(current) : 0;
    final nextIdx = (idx + delta).clamp(0, state.chapters.length - 1);
    final target = state.chapters[nextIdx];
    await seek(Duration(milliseconds: (target.startOffsetSec * 1000).round()));
  }

  Future<void> setSpeed(double speed) async {
    final clamped = speed.clamp(0.5, 3.0);
    state = state.copyWith(speed: clamped);
    await _activeEngine?.setSpeed(clamped);
    _syncMediaSessionState();
    if (state.book != null) {
      unawaited(_saveProgress(isCompleted: false));
    }
  }

  Future<void> cycleSpeed() async {
    final idx = speedPresets.indexWhere((s) => (s - state.speed).abs() < 0.05);
    final next = speedPresets[(idx + 1) % speedPresets.length];
    await setSpeed(next);
  }

  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    state = state.copyWith(volume: clamped);
    await _activeEngine?.setVolume(clamped);
  }

  void setSleepTimer(SleepTimerOption option) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    final restoreVol = state.sleepTimer.isActive
        ? state.sleepTimer.preFadeVolume
        : state.volume;

    if (option == SleepTimerOption.none) {
      _endOfChapterStartIndex = null;
      state = state.copyWith(
        sleepTimer: SleepTimerSpec(preFadeVolume: restoreVol),
        volume: restoreVol,
      );
      unawaited(_activeEngine?.setVolume(restoreVol));
      return;
    }

    if (option == SleepTimerOption.endOfChapter) {
      final active = state.activeChapterAt(ref.read(playbackClockProvider).value);
      _endOfChapterStartIndex = active?.chapterIndex ?? 0;
      state = state.copyWith(
        sleepTimer: SleepTimerSpec(
          option: option,
          preFadeVolume: restoreVol,
        ),
      );
      return;
    }

    _endOfChapterStartIndex = null;
    final dur = option.duration!;
    state = state.copyWith(
      sleepTimer: SleepTimerSpec(
        option: option,
        remaining: dur,
        preFadeVolume: restoreVol,
      ),
    );
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      final rem = state.sleepTimer.remaining;
      if (rem == null) return;
      final next = rem - const Duration(seconds: 1);
      if (next <= Duration.zero) {
        unawaited(_completeSleepTimer());
        return;
      }
      if (next <= const Duration(seconds: 10)) {
        final fadeRatio = next.inMilliseconds / 10000.0;
        final fadedVol = (state.sleepTimer.preFadeVolume * fadeRatio).clamp(0.0, 1.0);
        unawaited(_activeEngine?.setVolume(fadedVol));
      }
      state = state.copyWith(
        sleepTimer: state.sleepTimer.copyWith(remaining: next),
      );
    });
  }

  Future<void> attachCastEngine(
    AudioPlayerEngine castEngine, {
    required String deviceName,
    required Duration initialPosition,
    required double speed,
    required AudioPlaybackStatus initialStatus,
  }) async {
    await _localEngine?.pause();
    _activeEngine = castEngine;
    _bindEngine(castEngine);
    ref.read(playbackClockProvider).value = initialPosition;
    _lastReportedSecond = initialPosition.inSeconds;
    state = state.copyWith(
      isCasting: true,
      castDeviceName: deviceName,
      position: initialPosition,
      speed: speed,
      status: initialStatus,
    );
    _syncMediaSessionState();
  }

  /// Hands playback back to the local player in a paused state while preserving
  /// [PlaybackSessionState.fileId] and [PlaybackSessionState.audioTracks].
  Future<void> detachCastEngine({
    required Duration handoffPosition,
    required double speed,
  }) async {
    final local = _localEngine;
    if (local == null) return;
    _activeEngine = local;
    _bindEngine(local);
    ref.read(playbackClockProvider).value = handoffPosition;
    _lastReportedSecond = handoffPosition.inSeconds;

    final book = state.book;
    final preservedFileId = state.fileId;
    final preservedTracks = state.audioTracks;

    state = state.copyWith(
      isCasting: false,
      clearCastDeviceName: true,
      position: handoffPosition,
      speed: speed,
      status: AudioPlaybackStatus.paused,
    );

    if (book != null) {
      final http = ref.read(shelfdHttpClientProvider);
      await _loadIntoEngine(
        engine: local,
        book: book,
        fileId: preservedFileId,
        audioTracks: preservedTracks,
        startPosition: handoffPosition,
        speed: speed,
        baseUrl: http.baseUrl,
        token: http.token,
      );
      await local.pause();
      await _saveProgress(isCompleted: false);
    }
    _syncMediaSessionState();
  }

  Future<void> stopAndClear() async {
    _loadSeq++;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (state.book != null) {
      await _saveProgress(isCompleted: false);
    }
    await _activeEngine?.stop();
    ref.read(playbackClockProvider).value = Duration.zero;
    ref.read(mediaSessionBridgeProvider).clear();
    state = const PlaybackSessionState();
  }

  Future<void> _saveProgress({required bool isCompleted}) async {
    final book = state.book;
    if (book == null) return;
    final posSec = ref.read(playbackClockProvider).value.inMilliseconds / 1000.0;
    try {
      await ref.read(readerApiProvider).saveAudiobookProgress(
            book.id,
            positionSeconds: posSec,
            speed: state.speed,
            isCompleted: isCompleted,
          );
    } catch (_) {}
  }
}

final playbackControllerProvider =
    NotifierProvider<PlaybackController, PlaybackSessionState>(
  PlaybackController.new,
);
