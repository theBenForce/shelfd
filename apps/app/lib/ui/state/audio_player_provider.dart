import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../../data/models/book.dart';
import '../../data/models/cast_models.dart';
import '../../data/repositories/audio_repository.dart';
import 'cast_provider.dart';
import 'media_session_bridge.dart';
import 'providers.dart';

export 'media_session_metadata.dart';

class AudioTrackSource {
  final String url;
  final double globalBegin;
  final double globalEnd;

  const AudioTrackSource({
    required this.url,
    required this.globalBegin,
    required this.globalEnd,
  });
}

abstract class AudioPlayerEngine {
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<AudioPlaybackStatus> get statusStream;

  Future<void> setUrl(
    String url, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  });
  Future<void> setPlaylist(
    List<AudioTrackSource> tracks, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);
  Future<void> dispose();
}

class JustAudioPlayerEngine implements AudioPlayerEngine {
  final AudioPlayer _player;
  final _statusController = StreamController<AudioPlaybackStatus>.broadcast();
  StreamSubscription? _playerStateSub;
  List<AudioTrackSource> _playlistTracks = const [];

  JustAudioPlayerEngine({AudioPlayer? player}) : _player = player ?? AudioPlayer() {
    _playerStateSub = _player.playerStateStream.listen((playerState) {
      final processingState = playerState.processingState;
      if (processingState == ProcessingState.loading ||
          processingState == ProcessingState.buffering) {
        _statusController.add(AudioPlaybackStatus.loading);
      } else if (processingState == ProcessingState.completed) {
        _statusController.add(AudioPlaybackStatus.completed);
      } else if (processingState == ProcessingState.ready) {
        _statusController.add(
          playerState.playing ? AudioPlaybackStatus.playing : AudioPlaybackStatus.paused,
        );
      } else if (processingState == ProcessingState.idle) {
        _statusController.add(AudioPlaybackStatus.idle);
      }
    });
  }

  (int, Duration) _resolveTrackPosition(Duration globalPosition) {
    if (_playlistTracks.isEmpty) return (0, globalPosition);
    final sec = globalPosition.inMilliseconds / 1000.0;
    for (int i = 0; i < _playlistTracks.length; i++) {
      final tr = _playlistTracks[i];
      if (sec < tr.globalEnd || i == _playlistTracks.length - 1) {
        final localMs = ((sec - tr.globalBegin) * 1000).round();
        return (i, Duration(milliseconds: localMs < 0 ? 0 : localMs));
      }
    }
    return (0, Duration.zero);
  }

  @override
  Stream<Duration> get positionStream => _player.positionStream.map((localPos) {
        if (_playlistTracks.isEmpty) return localPos;
        final idx = (_player.currentIndex ?? 0).clamp(0, _playlistTracks.length - 1);
        final offsetMs = (_playlistTracks[idx].globalBegin * 1000).round();
        return Duration(milliseconds: offsetMs) + localPos;
      });

  @override
  Stream<Duration?> get durationStream => _player.durationStream.map((trackDur) {
        if (_playlistTracks.isEmpty) return trackDur;
        final totalEnd = _playlistTracks.last.globalEnd;
        if (totalEnd > 0) {
          return Duration(milliseconds: (totalEnd * 1000).round());
        }
        return trackDur;
      });

  @override
  Stream<AudioPlaybackStatus> get statusStream => _statusController.stream;

  @override
  Future<void> setUrl(
    String url, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {
    _playlistTracks = const [];
    if (!kIsWeb && metadata != null) {
      try {
        await _player.setAudioSource(
          AudioSource.uri(
            Uri.parse(url),
            headers: headers,
            tag: MediaItem(
              id: metadata.id,
              title: metadata.title,
              artist: metadata.artist,
              album: metadata.album,
              artUri: metadata.artworkUri,
              artHeaders: metadata.artworkHeaders,
              duration: metadata.duration,
            ),
          ),
          initialPosition: initialPosition,
        );
      } on AssertionError {
        await _player.setUrl(url, headers: headers, initialPosition: initialPosition);
      } on StateError {
        await _player.setUrl(url, headers: headers, initialPosition: initialPosition);
      }
    } else {
      await _player.setUrl(url, headers: headers, initialPosition: initialPosition);
    }
    if (initialPosition != null &&
        initialPosition > Duration.zero &&
        (_player.position - initialPosition).abs() > const Duration(seconds: 1)) {
      await _player.seek(initialPosition);
    }
  }

  @override
  Future<void> setPlaylist(
    List<AudioTrackSource> tracks, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {
    if (tracks.isEmpty) return;
    if (tracks.length == 1) {
      await setUrl(
        tracks.first.url,
        initialPosition: initialPosition,
        metadata: metadata,
        headers: headers,
      );
      return;
    }

    _playlistTracks = List<AudioTrackSource>.unmodifiable(tracks);
    final (initialIndex, localPos) =
        _resolveTrackPosition(initialPosition ?? Duration.zero);

    ConcatenatingAudioSource buildSource({required bool includeTag}) {
      return ConcatenatingAudioSource(
        children: List<AudioSource>.generate(tracks.length, (i) {
          final tr = tracks[i];
          final trackDurMs = ((tr.globalEnd - tr.globalBegin) * 1000).round();
          return AudioSource.uri(
            Uri.parse(tr.url),
            headers: headers,
            tag: includeTag && metadata != null
                ? MediaItem(
                    id: '${metadata.id}_$i',
                    title: metadata.title,
                    artist: metadata.artist,
                    album: metadata.album,
                    artUri: metadata.artworkUri,
                    artHeaders: metadata.artworkHeaders,
                    duration: trackDurMs > 0
                        ? Duration(milliseconds: trackDurMs)
                        : metadata.duration,
                  )
                : null,
          );
        }),
      );
    }

    if (!kIsWeb && metadata != null) {
      try {
        await _player.setAudioSource(
          buildSource(includeTag: true),
          initialIndex: initialIndex,
          initialPosition: localPos,
        );
      } on AssertionError {
        await _player.setAudioSource(
          buildSource(includeTag: false),
          initialIndex: initialIndex,
          initialPosition: localPos,
        );
      } on StateError {
        await _player.setAudioSource(
          buildSource(includeTag: false),
          initialIndex: initialIndex,
          initialPosition: localPos,
        );
      }
    } else {
      await _player.setAudioSource(
        buildSource(includeTag: false),
        initialIndex: initialIndex,
        initialPosition: localPos,
      );
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) {
    if (_playlistTracks.isNotEmpty) {
      final (idx, localOffset) = _resolveTrackPosition(position);
      return _player.seek(localOffset, index: idx);
    }
    return _player.seek(position);
  }

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> dispose() async {
    await _playerStateSub?.cancel();
    await _statusController.close();
    await _player.dispose();
  }
}

class SimulatedAudioPlayerEngine implements AudioPlayerEngine {
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _statusController = StreamController<AudioPlaybackStatus>.broadcast();
  Duration _currentPosition = Duration.zero;
  Duration _currentDuration = const Duration(hours: 1);
  AudioPlaybackStatus _currentStatus = AudioPlaybackStatus.idle;
  double _currentSpeed = 1.0;
  double _currentVolume = 1.0;
  String? lastUrl;
  List<AudioTrackSource> lastPlaylist = const [];
  Map<String, String>? lastHeaders;
  AudioMediaMetadata? lastMetadata;
  Timer? _ticker;

  SimulatedAudioPlayerEngine({Duration? initialDuration}) {
    if (initialDuration != null) {
      _currentDuration = initialDuration;
    }
  }

  Duration get currentPosition => _currentPosition;
  double get currentVolume => _currentVolume;
  double get currentSpeed => _currentSpeed;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<AudioPlaybackStatus> get statusStream => _statusController.stream;

  @override
  Future<void> setUrl(
    String url, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {
    lastUrl = url;
    lastPlaylist = const [];
    lastHeaders = headers;
    lastMetadata = metadata;
    _currentPosition = initialPosition ?? Duration.zero;
    _currentStatus = AudioPlaybackStatus.ready;
    _statusController.add(_currentStatus);
    _positionController.add(_currentPosition);
    _durationController.add(_currentDuration);
  }

  @override
  Future<void> setPlaylist(
    List<AudioTrackSource> tracks, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {
    lastPlaylist = List<AudioTrackSource>.unmodifiable(tracks);
    lastUrl = tracks.isNotEmpty ? tracks.first.url : null;
    lastHeaders = headers;
    lastMetadata = metadata;
    if (tracks.isNotEmpty && tracks.last.globalEnd > 0) {
      _currentDuration =
          Duration(milliseconds: (tracks.last.globalEnd * 1000).round());
    }
    _currentPosition = initialPosition ?? Duration.zero;
    _currentStatus = AudioPlaybackStatus.ready;
    _statusController.add(_currentStatus);
    _positionController.add(_currentPosition);
    _durationController.add(_currentDuration);
  }

  @override
  Future<void> play() async {
    _currentStatus = AudioPlaybackStatus.playing;
    _statusController.add(_currentStatus);
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_currentStatus == AudioPlaybackStatus.playing) {
        _currentPosition += Duration(milliseconds: (100 * _currentSpeed).round());
        if (_currentPosition >= _currentDuration) {
          _currentPosition = _currentDuration;
          _currentStatus = AudioPlaybackStatus.completed;
          _statusController.add(_currentStatus);
          _ticker?.cancel();
        }
        _positionController.add(_currentPosition);
      }
    });
  }

  @override
  Future<void> pause() async {
    _currentStatus = AudioPlaybackStatus.paused;
    _statusController.add(_currentStatus);
    _ticker?.cancel();
  }

  @override
  Future<void> stop() async {
    _currentStatus = AudioPlaybackStatus.idle;
    _statusController.add(_currentStatus);
    _ticker?.cancel();
  }

  @override
  Future<void> seek(Duration position) async {
    _currentPosition = position < Duration.zero
        ? Duration.zero
        : (position > _currentDuration ? _currentDuration : position);
    if (_currentStatus == AudioPlaybackStatus.completed &&
        _currentPosition < _currentDuration) {
      _currentStatus = AudioPlaybackStatus.paused;
      _statusController.add(_currentStatus);
    }
    _positionController.add(_currentPosition);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _currentSpeed = speed;
  }

  @override
  Future<void> setVolume(double volume) async {
    _currentVolume = volume.clamp(0.0, 1.0);
  }

  @override
  Future<void> dispose() async {
    _ticker?.cancel();
    await _positionController.close();
    await _durationController.close();
    await _statusController.close();
  }
}

final audioPlayerEngineProvider = Provider<AudioPlayerEngine>((ref) {
  final engine = JustAudioPlayerEngine();
  ref.onDispose(() => engine.dispose());
  return engine;
});

final mediaSessionBridgeProvider = Provider<MediaSessionBridge>((ref) {
  final bridge = createMediaSessionBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

class AudioPlayerNotifier extends Notifier<AudioPlayerState> {
  Timer? _syncTimer;
  Timer? _sleepTimerTicker;
  StreamSubscription? _posSub;
  StreamSubscription? _durSub;
  StreamSubscription? _statusSub;
  bool _isSettingUpTrack = false;
  bool _isDisposed = false;
  AudioMediaMetadata? _lastMediaMetadata;
  DateTime? _lastMediaPositionSyncAt;
  AudioPlayerEngine? _overrideEngine;

  AudioPlayerEngine get _localEngine => ref.read(audioPlayerEngineProvider);
  AudioPlayerEngine get _engine => _overrideEngine ?? _localEngine;
  AudioRepository get _repository => ref.read(audioRepositoryProvider);
  MediaSessionBridge get _mediaSession => ref.read(mediaSessionBridgeProvider);

  @override
  AudioPlayerState build() {
    _isDisposed = false;
    _lastMediaMetadata = null;
    _lastMediaPositionSyncAt = null;
    _bindMediaSessionHandlers();
    ref.onDispose(() {
      _isDisposed = true;
      _syncTimer?.cancel();
      _sleepTimerTicker?.cancel();
      _posSub?.cancel();
      _durSub?.cancel();
      _statusSub?.cancel();
    });
    return const AudioPlayerState();
  }

  void _bindMediaSessionHandlers() {
    _mediaSession.bindHandlers(
      MediaSessionActionHandlers(
        onPlay: () {
          unawaited(play());
        },
        onPause: () {
          unawaited(pause());
        },
        onStop: () {
          unawaited(stop());
        },
        onSeek: (position) {
          unawaited(seek(position));
        },
        onSkipForward: (seconds) {
          unawaited(skipForward(seconds));
        },
        onSkipBackward: (seconds) {
          unawaited(skipBackward(seconds));
        },
        onNextChapter: () {
          unawaited(nextChapter());
        },
        onPreviousChapter: () {
          unawaited(previousChapter());
        },
      ),
    );
  }

  Future<Map<String, String>?> _resolveStreamAuthHeaders(
    String bookId,
    String targetUrl,
  ) async {
    if (kIsWeb) return null;
    final apiService = ref.read(apiServiceProvider);
    final cleanToken = apiService.token?.trim();
    if (cleanToken == null ||
        cleanToken.isEmpty ||
        !apiService.isSameOriginAsServer(targetUrl)) {
      return null;
    }
    String bearer = cleanToken;
    try {
      final mediaToken = await apiService.mintBookMediaToken(bookId);
      if (mediaToken.token.trim().isNotEmpty) {
        bearer = mediaToken.token.trim();
      }
    } catch (_) {}
    return <String, String>{
      'Authorization': 'Bearer $bearer',
    };
  }

  AudioMediaMetadata? _buildMediaMetadata(AudioPlayerState targetState) {
    final apiService = ref.read(apiServiceProvider);
    return AudioMediaMetadata.fromAudioState(
      targetState,
      baseUrl: apiService.baseUrl,
      token: apiService.token,
      fallbackOrigin: kIsWeb ? Uri.base.origin : null,
    );
  }

  void _syncMediaSession({bool forcePosition = false}) {
    if (_isDisposed) return;
    if (state.book == null || state.status == AudioPlaybackStatus.idle) return;

    final metadata = _buildMediaMetadata(state);
    var shouldPushPlaybackState = forcePosition;
    if (metadata != null && metadata != _lastMediaMetadata) {
      _lastMediaMetadata = metadata;
      _mediaSession.updateMetadata(metadata);
      shouldPushPlaybackState = true;
    }

    final now = DateTime.now();
    if (shouldPushPlaybackState ||
        _lastMediaPositionSyncAt == null ||
        now.difference(_lastMediaPositionSyncAt!) >= const Duration(seconds: 1)) {
      _lastMediaPositionSyncAt = now;
      _mediaSession.updatePlaybackState(
        status: state.status,
        position: state.position,
        duration: state.duration,
        speed: state.speed,
      );
    }
  }

  void setPlaybackMode(AudioPlaybackMode mode) {
    if (state.playbackMode != mode) {
      state = state.copyWith(playbackMode: mode);
      _syncMediaSession(forcePosition: true);
    }
  }

  void syncBookMetadata(Book book) {
    if (state.book?.id != book.id) return;
    final chapters = state.chapters.isNotEmpty ? state.chapters : book.audioChapters;
    final activeChapter = _resolveChapter(state.position, chapters);
    final duration = state.duration > Duration.zero
        ? state.duration
        : (book.durationSeconds != null && book.durationSeconds! > 0
            ? Duration(milliseconds: (book.durationSeconds! * 1000).round())
            : state.duration);
    state = state.copyWith(
      book: book,
      chapters: chapters,
      activeChapter: activeChapter,
      duration: duration,
    );
    _syncMediaSession(forcePosition: true);
  }

  void _initSubscriptions() {
    _posSub?.cancel();
    _durSub?.cancel();
    _statusSub?.cancel();

    _posSub = _engine.positionStream.listen((pos) {
      if (_isSettingUpTrack || _isDisposed) return;
      if (state.status == AudioPlaybackStatus.playing ||
          state.status == AudioPlaybackStatus.ready ||
          state.status == AudioPlaybackStatus.paused) {
        final newActive = _resolveChapter(pos, state.chapters);
        final chapterChanged = newActive != state.activeChapter;
        state = state.copyWith(position: pos, activeChapter: newActive);
        _syncMediaSession(forcePosition: chapterChanged);
      }
    });

    _durSub = _engine.durationStream.listen((dur) {
      if (_isDisposed) return;
      if (dur != null && dur > Duration.zero) {
        state = state.copyWith(duration: dur);
        _syncMediaSession(forcePosition: true);
      }
    });

    _statusSub = _engine.statusStream.listen((status) {
      if (_isSettingUpTrack || _isDisposed) return;
      if (status == AudioPlaybackStatus.completed) {
        _onPlaybackCompleted();
      } else {
        state = state.copyWith(status: status);
        _syncMediaSession(forcePosition: true);
      }
    });
  }

  AudioChapter? _resolveChapter(Duration pos, List<AudioChapter> chapters) {
    if (chapters.isEmpty) return null;
    final posSec = pos.inMilliseconds / 1000.0;
    for (int i = 0; i < chapters.length; i++) {
      final ch = chapters[i];
      final start = ch.startOffsetSec;
      final end = start + ch.durationSec;
      if (posSec >= start && (posSec < end || i == chapters.length - 1)) {
        return ch;
      }
    }
    return chapters.first;
  }

  Future<void> loadBook(
    Book book, {
    String? fileId,
    double? initialPosition,
    bool autoPlay = false,
    List<ReadalongAudioTrack>? audioTracks,
  }) async {
    final isSameLoadedBook = fileId == null &&
        state.book?.id == book.id &&
        state.status != AudioPlaybackStatus.idle &&
        state.status != AudioPlaybackStatus.error;

    if (isSameLoadedBook) {
      var chapters = state.chapters;
      if (chapters.isEmpty) {
        chapters = book.audioChapters.isNotEmpty
            ? book.audioChapters
            : await _repository.getChapters(book.id);
      }
      var duration = state.duration;
      if (duration <= Duration.zero) {
        duration = book.durationSeconds != null && book.durationSeconds! > 0
            ? Duration(milliseconds: (book.durationSeconds! * 1000).round())
            : (chapters.isNotEmpty
                ? Duration(
                    milliseconds:
                        ((chapters.last.startOffsetSec + chapters.last.durationSec) * 1000).round(),
                  )
                : Duration.zero);
      }
      var targetPosition = state.position;
      var nextStatus = state.status;
      var nextCompleted = state.isCompleted;
      if (initialPosition != null) {
        targetPosition = Duration(milliseconds: (initialPosition * 1000).round());
        await _engine.seek(targetPosition);
        nextCompleted = false;
        if (nextStatus == AudioPlaybackStatus.completed) {
          nextStatus = AudioPlaybackStatus.ready;
        }
      }
      final activeChapter = _resolveChapter(targetPosition, chapters);
      state = state.copyWith(
        book: book,
        chapters: chapters,
        duration: duration,
        position: targetPosition,
        activeChapter: activeChapter,
        status: nextStatus,
        isCompleted: nextCompleted,
      );
      _syncMediaSession(forcePosition: true);
      if (autoPlay && !state.isPlaying) {
        await play(restartIfAtEnd: initialPosition == null);
      }
      return;
    }

    try {
      if (state.book != null && state.book!.id != book.id) {
        _syncTimer?.cancel();
        await _syncProgressToServer();
      }

      _isSettingUpTrack = true;
      _bindMediaSessionHandlers();
      state = state.copyWith(
        book: book,
        status: AudioPlaybackStatus.loading,
        clearError: true,
      );

      _initSubscriptions();

      List<AudioChapter> chapters = book.audioChapters;
      if (chapters.isEmpty) {
        chapters = await _repository.getChapters(book.id);
      }

      final progress = await _repository.getProgress(book.id);
      final trackEndSec = (audioTracks != null && audioTracks.isNotEmpty)
          ? audioTracks.last.globalEnd
          : 0.0;
      final Duration initialDuration = book.durationSeconds != null && book.durationSeconds! > 0
          ? Duration(milliseconds: (book.durationSeconds! * 1000).round())
          : (trackEndSec > 0
              ? Duration(milliseconds: (trackEndSec * 1000).round())
              : (chapters.isNotEmpty
                  ? Duration(
                      milliseconds: ((chapters.last.startOffsetSec + chapters.last.durationSec) * 1000).round(),
                    )
                  : Duration.zero));

      final savedPos = Duration(milliseconds: (progress.positionSeconds * 1000).round());
      final savedAtEnd = progress.isCompleted ||
          AudioPlayerState.isPositionAtEnd(savedPos, initialDuration);
      final restartedFromEnd = initialPosition == null && autoPlay && savedAtEnd;
      final double targetPosSec = initialPosition ??
          (restartedFromEnd ? 0.0 : progress.positionSeconds);

      final streamUrl = fileId != null
          ? _repository.getFileStreamUrl(book.id, fileId)
          : _repository.getStreamUrl(book.id);
      final startPos = Duration(milliseconds: (targetPosSec * 1000).round());
      final initialActiveChapter = _resolveChapter(startPos, chapters);
      final initialMetadata = _buildMediaMetadata(
        state.copyWith(
          book: book,
          position: startPos,
          duration: initialDuration,
          chapters: chapters,
          activeChapter: initialActiveChapter,
        ),
      );
      final streamHeaders = await _resolveStreamAuthHeaders(book.id, streamUrl);

      if (fileId == null && audioTracks != null && audioTracks.length > 1) {
        final apiService = ref.read(apiServiceProvider);
        final resolvedTracks = audioTracks
            .map(
              (tr) => AudioTrackSource(
                url: apiService.resolveMediaStreamUrl(tr.streamUrl),
                globalBegin: tr.globalBegin,
                globalEnd: tr.globalEnd,
              ),
            )
            .toList(growable: false);
        await _engine.setPlaylist(
          resolvedTracks,
          initialPosition: startPos,
          metadata: initialMetadata,
          headers: streamHeaders,
        );
      } else {
        await _engine.setUrl(
          streamUrl,
          initialPosition: startPos,
          metadata: initialMetadata,
          headers: streamHeaders,
        );
      }
      if (progress.speed != 1.0) {
        await _engine.setSpeed(progress.speed);
      }

      final activeChapter = _resolveChapter(startPos, chapters);
      final resolvedDuration = state.duration > Duration.zero && state.book?.id == book.id
          ? state.duration
          : initialDuration;
      final isCompletedAtLoad = initialPosition == null &&
          !restartedFromEnd &&
          (progress.isCompleted ||
              AudioPlayerState.isPositionAtEnd(startPos, resolvedDuration));

      state = state.copyWith(
        book: book,
        status: isCompletedAtLoad
            ? AudioPlaybackStatus.completed
            : AudioPlaybackStatus.ready,
        position: startPos,
        duration: resolvedDuration,
        speed: progress.speed,
        chapters: chapters,
        activeChapter: activeChapter,
        isCompleted: isCompletedAtLoad,
      );
      _isSettingUpTrack = false;
      _syncMediaSession(forcePosition: true);

      if (restartedFromEnd) {
        unawaited(_syncProgressToServer());
      }

      if (autoPlay) {
        await play(restartIfAtEnd: initialPosition == null);
      }
    } catch (e) {
      _isSettingUpTrack = false;
      state = state.copyWith(
        status: AudioPlaybackStatus.error,
        errorMessage: 'Failed to load audiobook: $e',
      );
      _syncMediaSession(forcePosition: true);
    }
  }

  Future<void> play({bool restartIfAtEnd = true}) async {
    if (state.book == null) return;
    try {
      final shouldRestart = restartIfAtEnd && state.isAtEnd;
      if (shouldRestart) {
        await _engine.seek(Duration.zero);
        final startChapter = _resolveChapter(Duration.zero, state.chapters);
        state = state.copyWith(
          position: Duration.zero,
          activeChapter: startChapter,
          isCompleted: false,
          status: AudioPlaybackStatus.playing,
        );
        _syncMediaSession(forcePosition: true);
        unawaited(_syncProgressToServer());
      } else {
        state = state.copyWith(
          status: AudioPlaybackStatus.playing,
          isCompleted: false,
        );
        _syncMediaSession(forcePosition: true);
      }
      _startPeriodicSync();
      await _engine.play();
    } catch (e) {
      _syncTimer?.cancel();
      state = state.copyWith(
        status: AudioPlaybackStatus.error,
        errorMessage: 'Failed to start playback: $e',
      );
      _syncMediaSession(forcePosition: true);
    }
  }

  Future<void> pause() async {
    if (state.book == null) return;
    try {
      await _engine.pause();
      state = state.copyWith(status: AudioPlaybackStatus.paused);
      _syncMediaSession(forcePosition: true);
      _syncTimer?.cancel();
      await _syncProgressToServer();
    } catch (e) {
      state = state.copyWith(
        status: AudioPlaybackStatus.error,
        errorMessage: 'Failed to pause playback: $e',
      );
      _syncMediaSession(forcePosition: true);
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
    if (state.book == null) return;
    final clamped = position < Duration.zero
        ? Duration.zero
        : (state.duration > Duration.zero && position > state.duration
            ? state.duration
            : position);

    await _engine.seek(clamped);
    final newActive = _resolveChapter(clamped, state.chapters);
    final atEnd = state.duration > Duration.zero && clamped >= state.duration;
    state = state.copyWith(
      position: clamped,
      activeChapter: newActive,
      isCompleted: atEnd ? state.isCompleted : false,
      status: (!atEnd && state.status == AudioPlaybackStatus.completed)
          ? AudioPlaybackStatus.paused
          : state.status,
    );
    _syncMediaSession(forcePosition: true);
    await _syncProgressToServer();
  }

  Future<void> skipForward([int seconds = 30]) async {
    await seek(state.position + Duration(seconds: seconds));
  }

  Future<void> skipBackward([int seconds = 15]) async {
    await seek(state.position - Duration(seconds: seconds));
  }

  Future<void> setSpeed(double speed) async {
    if (state.book == null) return;
    await _engine.setSpeed(speed);
    state = state.copyWith(speed: speed);
    _syncMediaSession(forcePosition: true);
    await _syncProgressToServer();
  }

  Future<void> setVolume(double volume) async {
    await _engine.setVolume(volume);
    state = state.copyWith(volume: volume);
  }

  Future<void> seekToChapter(int index) async {
    if (index < 0 || index >= state.chapters.length) return;
    final ch = state.chapters[index];
    final target = Duration(milliseconds: (ch.startOffsetSec * 1000).round());
    await seek(target);
  }

  Future<void> nextChapter() async {
    final idx = state.currentChapterIndex;
    if (idx >= 0 && idx + 1 < state.chapters.length) {
      await seekToChapter(idx + 1);
    }
  }

  Future<void> previousChapter() async {
    final idx = state.currentChapterIndex;
    if (idx > 0) {
      if (state.chapterPosition > const Duration(seconds: 3)) {
        await seekToChapter(idx);
      } else {
        await seekToChapter(idx - 1);
      }
    } else if (idx == 0) {
      await seekToChapter(0);
    }
  }

  void setSleepTimer(SleepTimerOption option) {
    _sleepTimerTicker?.cancel();
    if (option == SleepTimerOption.none) {
      _engine.setVolume(1.0);
      state = state.copyWith(
        sleepTimerOption: SleepTimerOption.none,
        clearSleepTimer: true,
        volume: 1.0,
      );
      return;
    }

    Duration totalDuration;
    if (option == SleepTimerOption.endOfChapter) {
      final remaining = state.chapterDuration - state.chapterPosition;
      totalDuration = remaining > Duration.zero ? remaining : const Duration(minutes: 5);
    } else {
      totalDuration = option.duration ?? const Duration(minutes: 15);
    }

    state = state.copyWith(
      sleepTimerOption: option,
      sleepTimerRemaining: totalDuration,
      volume: 1.0,
    );
    _engine.setVolume(1.0);

    _sleepTimerTicker = Timer.periodic(const Duration(seconds: 1), (timer) async {
      final remaining = state.sleepTimerRemaining;
      if (remaining == null || remaining <= const Duration(seconds: 1)) {
        timer.cancel();
        await pause();
        _engine.setVolume(1.0);
        state = state.copyWith(
          sleepTimerOption: SleepTimerOption.none,
          clearSleepTimer: true,
          volume: 1.0,
        );
      } else {
        final nextRemaining = remaining - const Duration(seconds: 1);
        double volume = 1.0;
        if (nextRemaining.inSeconds <= 30) {
          volume = (nextRemaining.inSeconds / 30.0).clamp(0.0, 1.0);
          await _engine.setVolume(volume);
        }
        state = state.copyWith(
          sleepTimerRemaining: nextRemaining,
          volume: volume,
        );
      }
    });
  }

  void setSleepTimerDuration(Duration? duration) {
    if (duration == null) {
      setSleepTimer(SleepTimerOption.none);
    } else if (duration.inMinutes == 5) {
      setSleepTimer(SleepTimerOption.min5);
    } else if (duration.inMinutes == 10) {
      setSleepTimer(SleepTimerOption.min10);
    } else if (duration.inMinutes == 15) {
      setSleepTimer(SleepTimerOption.min15);
    } else if (duration.inMinutes == 30) {
      setSleepTimer(SleepTimerOption.min30);
    } else if (duration.inMinutes == 45) {
      setSleepTimer(SleepTimerOption.min45);
    } else if (duration.inMinutes == 60) {
      setSleepTimer(SleepTimerOption.min60);
    } else {
      setSleepTimer(SleepTimerOption.endOfChapter);
    }
  }

  void cancelSleepTimer() {
    setSleepTimer(SleepTimerOption.none);
  }

  Future<void> prepareForCast(Book book, {bool hasReadalong = false}) async {
    if (_isDisposed) return;
    final effectiveReadalong = hasReadalong || book.hasReadalong;

    if (state.book?.id == book.id) {
      state = state.copyWith(
        book: book,
        playbackMode: effectiveReadalong
            ? AudioPlaybackMode.readalong
            : state.playbackMode,
        status: state.status == AudioPlaybackStatus.error
            ? AudioPlaybackStatus.ready
            : state.status,
        clearError: true,
      );
      return;
    }

    if (state.book != null) {
      _syncTimer?.cancel();
      await _syncProgressToServer();
    }
    if (_overrideEngine == null) {
      try {
        await _localEngine.pause();
      } catch (_) {}
    }

    List<AudioChapter> chapters = book.audioChapters;
    if (chapters.isEmpty) {
      try {
        chapters = await _repository.getChapters(book.id);
      } catch (_) {}
    }

    var savedPosSec = 0.0;
    var savedSpeed = 1.0;
    var savedCompleted = false;
    try {
      final progress = await _repository.getProgress(book.id);
      savedPosSec = progress.positionSeconds;
      savedSpeed = progress.speed > 0 ? progress.speed : 1.0;
      savedCompleted = progress.isCompleted;
    } catch (_) {}

    if (_isDisposed) return;

    final initialDuration = book.durationSeconds != null && book.durationSeconds! > 0
        ? Duration(milliseconds: (book.durationSeconds! * 1000).round())
        : (chapters.isNotEmpty
            ? Duration(
                milliseconds: ((chapters.last.startOffsetSec +
                            chapters.last.durationSec) *
                        1000)
                    .round(),
              )
            : Duration.zero);
    final startPos = Duration(milliseconds: (savedPosSec * 1000).round());
    final activeChapter = _resolveChapter(startPos, chapters);
    final isCompletedAtLoad = savedCompleted ||
        AudioPlayerState.isPositionAtEnd(startPos, initialDuration);

    state = state.copyWith(
      book: book,
      status: isCompletedAtLoad
          ? AudioPlaybackStatus.completed
          : AudioPlaybackStatus.ready,
      position: startPos,
      duration: initialDuration,
      speed: savedSpeed,
      chapters: chapters,
      activeChapter: activeChapter,
      isCompleted: isCompletedAtLoad,
      playbackMode: effectiveReadalong
          ? AudioPlaybackMode.readalong
          : state.playbackMode,
      clearError: true,
    );
  }

  Future<void> handoffToCast(
    CastDevice device, {
    CastSessionSnapshot? snapshot,
  }) async {
    if (_isDisposed) return;
    _syncTimer?.cancel();
    if (_overrideEngine == null) {
      try {
        await _localEngine.pause();
      } catch (_) {}
    }
    _overrideEngine = ref.read(castAudioEngineProvider);
    _initSubscriptions();

    final pos = snapshot != null
        ? Duration(milliseconds: (snapshot.positionSeconds * 1000).round())
        : state.position;
    final dur = snapshot != null && snapshot.durationSeconds > 0
        ? Duration(milliseconds: (snapshot.durationSeconds * 1000).round())
        : state.duration;
    final spd = snapshot != null && snapshot.speed > 0
        ? snapshot.speed
        : state.speed;
    final st = snapshot?.toAudioPlaybackStatus() ?? AudioPlaybackStatus.loading;
    final activeCh = _resolveChapter(pos, state.chapters);

    state = state.copyWith(
      activeCastDevice: device,
      status: st,
      position: pos,
      duration: dur,
      speed: spd,
      activeChapter: activeCh,
      clearError: true,
    );
    _syncMediaSession(forcePosition: true);
  }

  Future<void> adoptCastSession(CastSessionSnapshot snapshot) async {
    if (_isDisposed || !snapshot.isActive) return;

    if (state.book?.id != snapshot.bookId) {
      try {
        final book = await ref.read(bookRepositoryProvider).getBookDetail(snapshot.bookId);
        if (_isDisposed) return;
        final chapters = await _repository.getChapters(book.id);
        if (_isDisposed) return;
        final pos =
            Duration(milliseconds: (snapshot.positionSeconds * 1000).round());
        final dur = snapshot.durationSeconds > 0
            ? Duration(milliseconds: (snapshot.durationSeconds * 1000).round())
            : (book.durationSeconds != null
                ? Duration(milliseconds: (book.durationSeconds! * 1000).round())
                : Duration.zero);
        state = state.copyWith(
          book: book,
          chapters: chapters,
          activeChapter: _resolveChapter(pos, chapters),
          position: pos,
          duration: dur,
          speed: snapshot.speed > 0 ? snapshot.speed : 1.0,
          playbackMode: book.hasReadalong
              ? AudioPlaybackMode.readalong
              : AudioPlaybackMode.audiobook,
        );
      } catch (_) {
        return;
      }
    }

    if (_overrideEngine == null || state.activeCastDevice?.id != snapshot.device.id) {
      await handoffToCast(snapshot.device, snapshot: snapshot);
    }
  }

  Future<void> handoffToLocal() async {
    if (_isDisposed) return;
    if (_overrideEngine == null && !state.isCasting) return;

    final preservedPosition = state.position;
    final preservedSpeed = state.speed;
    final preservedBook = state.book;

    _overrideEngine = null;
    _initSubscriptions();

    state = state.copyWith(
      clearActiveCastDevice: true,
      status: preservedBook != null
          ? AudioPlaybackStatus.paused
          : AudioPlaybackStatus.idle,
      position: preservedPosition,
      speed: preservedSpeed,
    );

    if (preservedBook != null) {
      try {
        final url = _repository.getStreamUrl(preservedBook.id);
        final streamHeaders = await _resolveStreamAuthHeaders(
          preservedBook.id,
          url,
        );
        await _localEngine.setUrl(
          url,
          initialPosition: preservedPosition,
          metadata: _buildMediaMetadata(state),
          headers: streamHeaders,
        );
        await _localEngine.setSpeed(preservedSpeed);
        _startPeriodicSync();
      } catch (_) {
        state = state.copyWith(status: AudioPlaybackStatus.idle);
      }
    }
    _syncMediaSession(forcePosition: true);
  }

  Future<void> stop() async {
    _syncTimer?.cancel();
    _sleepTimerTicker?.cancel();
    await _engine.stop();
    _overrideEngine = null;
    _lastMediaMetadata = null;
    _lastMediaPositionSyncAt = null;
    _mediaSession.clear();
    state = const AudioPlayerState();
  }

  void _startPeriodicSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (state.isPlaying && !state.isCasting) {
        _syncProgressToServer();
      }
    });
  }

  Future<void> _syncProgressToServer() async {
    if (state.isCasting) return;
    final book = state.book;
    if (book == null) return;
    final posSec = state.position.inMilliseconds / 1000.0;
    await _repository.saveProgress(
      book.id,
      positionSeconds: posSec,
      speed: state.speed,
      isCompleted: state.isCompleted,
    );
  }

  Future<void> _onPlaybackCompleted() async {
    _syncTimer?.cancel();
    _sleepTimerTicker?.cancel();
    state = state.copyWith(
      status: AudioPlaybackStatus.completed,
      isCompleted: true,
      position: state.duration,
    );
    _syncMediaSession(forcePosition: true);
    final book = state.book;
    if (book != null) {
      await _repository.saveProgress(
        book.id,
        positionSeconds: state.duration.inMilliseconds / 1000.0,
        speed: state.speed,
        isCompleted: true,
      );
    }
  }
}

final audioPlayerProvider = NotifierProvider<AudioPlayerNotifier, AudioPlayerState>(
  () => AudioPlayerNotifier(),
);
