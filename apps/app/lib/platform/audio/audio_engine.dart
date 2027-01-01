import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../../domain/playback.dart';
import 'media_session_models.dart';

export 'media_session_models.dart';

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
  StreamSubscription<PlayerState>? _playerStateSub;
  List<AudioTrackSource> _playlistTracks = const [];

  JustAudioPlayerEngine({AudioPlayer? player})
      : _player = player ?? AudioPlayer() {
    _playerStateSub = _player.playerStateStream.listen((playerState) {
      final p = playerState.processingState;
      if (p == ProcessingState.loading || p == ProcessingState.buffering) {
        _statusController.add(AudioPlaybackStatus.loading);
      } else if (p == ProcessingState.completed) {
        _statusController.add(AudioPlaybackStatus.completed);
      } else if (p == ProcessingState.ready) {
        _statusController.add(
          playerState.playing
              ? AudioPlaybackStatus.playing
              : AudioPlaybackStatus.paused,
        );
      } else {
        _statusController.add(AudioPlaybackStatus.idle);
      }
    });
  }

  (int, Duration) _resolveTrackPosition(Duration globalPosition) {
    if (_playlistTracks.isEmpty) return (0, globalPosition);
    final sec = globalPosition.inMilliseconds / 1000.0;
    for (var i = 0; i < _playlistTracks.length; i++) {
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
        final idx =
            (_player.currentIndex ?? 0).clamp(0, _playlistTracks.length - 1);
        final offsetMs = (_playlistTracks[idx].globalBegin * 1000).round();
        return Duration(milliseconds: offsetMs) + localPos;
      });

  @override
  Stream<Duration?> get durationStream =>
      _player.durationStream.map((trackDur) {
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
        await _player.setUrl(
          url,
          headers: headers,
          initialPosition: initialPosition,
        );
      } on StateError {
        await _player.setUrl(
          url,
          headers: headers,
          initialPosition: initialPosition,
        );
      }
    } else {
      await _player.setUrl(
        url,
        headers: headers,
        initialPosition: initialPosition,
      );
    }
    if (initialPosition != null &&
        initialPosition > Duration.zero &&
        (_player.position - initialPosition).abs() >
            const Duration(seconds: 1)) {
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
    if (_playlistTracks.isEmpty) return _player.seek(position);
    final (index, localPos) = _resolveTrackPosition(position);
    return _player.seek(localPos, index: index);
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

/// Deterministic in-memory AudioPlayerEngine for headless tests.
class SimulatedAudioPlayerEngine implements AudioPlayerEngine {
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _statusController = StreamController<AudioPlaybackStatus>.broadcast();

  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 10);
  double speed = 1.0;
  double volume = 1.0;
  List<AudioTrackSource> lastPlaylist = const [];
  String? lastUrl;
  Map<String, String>? lastHeaders;
  AudioPlaybackStatus status = AudioPlaybackStatus.idle;
  bool _disposed = false;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<AudioPlaybackStatus> get statusStream => _statusController.stream;

  void emitPosition(Duration position) {
    _position = position;
    if (!_disposed) _positionController.add(position);
  }

  void emitDuration(Duration? duration) {
    _duration = duration;
    if (!_disposed) _durationController.add(duration);
  }

  void emitStatus(AudioPlaybackStatus next) {
    status = next;
    if (!_disposed) _statusController.add(next);
  }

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
    _position = initialPosition ?? Duration.zero;
    emitDuration(metadata?.duration ?? _duration);
    emitPosition(_position);
    emitStatus(AudioPlaybackStatus.paused);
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
    _position = initialPosition ?? Duration.zero;
    final totalEnd = tracks.isNotEmpty ? tracks.last.globalEnd : 0.0;
    if (totalEnd > 0) {
      emitDuration(Duration(milliseconds: (totalEnd * 1000).round()));
    } else if (metadata?.duration != null) {
      emitDuration(metadata!.duration);
    }
    emitPosition(_position);
    emitStatus(AudioPlaybackStatus.paused);
  }

  @override
  Future<void> play() async => emitStatus(AudioPlaybackStatus.playing);

  @override
  Future<void> pause() async => emitStatus(AudioPlaybackStatus.paused);

  @override
  Future<void> stop() async => emitStatus(AudioPlaybackStatus.idle);

  @override
  Future<void> seek(Duration position) async => emitPosition(position);

  @override
  Future<void> setSpeed(double speed) async => this.speed = speed;

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _positionController.close();
    await _durationController.close();
    await _statusController.close();
  }
}
