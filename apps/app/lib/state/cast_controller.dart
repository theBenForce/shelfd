import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/auth_session.dart';
import '../domain/cast.dart';
import '../domain/playback.dart';
import '../domain/reader.dart';
import '../platform/audio/audio_engine.dart';
import '../platform/cast/local_cast_transport.dart';
import 'activity_controller.dart';
import 'playback_controller.dart';
import 'session_controller.dart';

class ShelfdCastMediaBackend implements CastMediaBackend {
  final Ref _ref;

  const ShelfdCastMediaBackend(this._ref);

  @override
  String get baseUrl => _ref.read(shelfdHttpClientProvider).baseUrl;

  @override
  Future<MediaToken> mintBookMediaToken(
    String bookId, {
    int ttlSeconds = 3600,
  }) =>
      _ref.read(authApiProvider).mintBookMediaToken(
            bookId,
            ttlSeconds: ttlSeconds,
          );

  @override
  Future<ReadalongManifest?> getBookReadalong(String bookId) =>
      _ref.read(readerApiProvider).getBookReadalong(bookId);

  @override
  String resolveMediaStreamUrl(String streamUrl) =>
      _ref.read(readerApiProvider).resolveMediaStreamUrl(streamUrl);

  @override
  Future<void> saveAudiobookProgress(
    String bookId, {
    required double positionSeconds,
    required double speed,
    required bool isCompleted,
  }) =>
      _ref.read(readerApiProvider).saveAudiobookProgress(
            bookId,
            positionSeconds: positionSeconds,
            speed: speed,
            isCompleted: isCompleted,
          );
}

final castMediaBackendProvider = Provider<CastMediaBackend>((ref) {
  ref.watch(shelfdHttpClientProvider);
  return ShelfdCastMediaBackend(ref);
});

final localCastTransportProvider = Provider<LocalCastTransport>((ref) {
  final transport = createLocalCastTransport(
    () => ref.read(castMediaBackendProvider),
  );
  ref.onDispose(() => unawaited(transport.dispose()));
  return transport;
});

/// Remote [AudioPlayerEngine] adapter backed by a [CastControlBackend] with
/// 100ms [Stopwatch] interpolation so read-along highlighting stays smooth.
class CastAudioPlayerEngine implements AudioPlayerEngine {
  final CastControlBackend _backend;
  final _posController = StreamController<Duration>.broadcast();
  final _durController = StreamController<Duration?>.broadcast();
  final _statusController = StreamController<AudioPlaybackStatus>.broadcast();
  final Stopwatch _clock = Stopwatch();

  Timer? _tickTimer;
  Duration _basePos = Duration.zero;
  Duration _duration = Duration.zero;
  double _speed = 1.0;
  AudioPlaybackStatus _status = AudioPlaybackStatus.idle;
  bool _disposed = false;

  CastAudioPlayerEngine(this._backend, {CastSessionSnapshot? initial}) {
    if (initial != null) applySnapshot(initial);
    _tickTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_disposed && _status == AudioPlaybackStatus.playing) {
        _posController.add(currentPosition);
      }
    });
  }

  Duration get currentPosition {
    if (_status != AudioPlaybackStatus.playing) return _basePos;
    final elapsedMs = (_clock.elapsedMilliseconds * _speed).round();
    final next = _basePos + Duration(milliseconds: elapsedMs);
    return (_duration > Duration.zero && next > _duration) ? _duration : next;
  }

  void applySnapshot(CastSessionSnapshot snap) {
    if (_disposed) return;
    _basePos = Duration(milliseconds: (snap.positionSeconds * 1000).round());
    _speed = snap.speed > 0 ? snap.speed : 1.0;
    _status = snap.toAudioPlaybackStatus();
    if (snap.durationSeconds > 0) {
      _duration = Duration(milliseconds: (snap.durationSeconds * 1000).round());
      _durController.add(_duration);
    }
    _clock.reset();
    if (_status == AudioPlaybackStatus.playing) {
      _clock.start();
    } else {
      _clock.stop();
    }
    _posController.add(_basePos);
    _statusController.add(_status);
  }

  @override
  Stream<Duration> get positionStream => _posController.stream;
  @override
  Stream<Duration?> get durationStream => _durController.stream;
  @override
  Stream<AudioPlaybackStatus> get statusStream => _statusController.stream;

  @override
  Future<void> setUrl(
    String url, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {}

  @override
  Future<void> setPlaylist(
    List<AudioTrackSource> tracks, {
    Duration? initialPosition,
    AudioMediaMetadata? metadata,
    Map<String, String>? headers,
  }) async {}

  @override
  Future<void> play() async {
    final snap = await _backend.control(action: 'play');
    if (snap != null) applySnapshot(snap);
  }

  @override
  Future<void> pause() async {
    final snap = await _backend.control(action: 'pause');
    if (snap != null) applySnapshot(snap);
  }

  @override
  Future<void> stop() async {
    _clock.stop();
    await _backend.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    final sec = position.inMilliseconds / 1000.0;
    final snap = await _backend.control(action: 'seek', positionSeconds: sec);
    if (snap != null) applySnapshot(snap);
  }

  @override
  Future<void> setSpeed(double speed) async {
    final snap = await _backend.control(action: 'speed', speed: speed);
    if (snap != null) applySnapshot(snap);
  }

  @override
  Future<void> setVolume(double volume) async {
    final snap = await _backend.control(action: 'volume', volume: volume);
    if (snap != null) applySnapshot(snap);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _tickTimer?.cancel();
    _clock.stop();
    await _posController.close();
    await _durController.close();
    await _statusController.close();
  }
}

class _ServerCastControlBackend implements CastControlBackend {
  final Ref _ref;

  const _ServerCastControlBackend(this._ref);

  @override
  Future<CastSessionSnapshot?> control({
    required String action,
    double? positionSeconds,
    double? speed,
    double? volume,
    bool? muted,
    bool? captionsEnabled,
  }) =>
      _ref.read(castApiProvider).controlSession(
            action: action,
            positionSeconds: positionSeconds,
            speed: speed,
            volume: volume,
            muted: muted,
            captionsEnabled: captionsEnabled,
          );

  @override
  Future<void> stop() => _ref.read(castApiProvider).stopSession();
}

class CastState {
  final List<CastDevice> devices;
  final CastSessionSnapshot? session;
  final CastReceiverConfig? receiverConfig;
  final bool isDiscovering;
  final bool isConnecting;
  final String? errorMessage;

  const CastState({
    this.devices = const [],
    this.session,
    this.receiverConfig,
    this.isDiscovering = false,
    this.isConnecting = false,
    this.errorMessage,
  });

  bool get isConnected => session != null && session!.isActive;

  CastState copyWith({
    List<CastDevice>? devices,
    CastSessionSnapshot? session,
    bool clearSession = false,
    CastReceiverConfig? receiverConfig,
    bool? isDiscovering,
    bool? isConnecting,
    String? errorMessage,
    bool clearError = false,
  }) {
    return CastState(
      devices: devices ?? this.devices,
      session: clearSession ? null : (session ?? this.session),
      receiverConfig: receiverConfig ?? this.receiverConfig,
      isDiscovering: isDiscovering ?? this.isDiscovering,
      isConnecting: isConnecting ?? this.isConnecting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class CastController extends Notifier<CastState> {
  StreamSubscription<CastSessionSnapshot>? _localSub;
  Timer? _reconcileTimer;
  CastAudioPlayerEngine? _castEngine;
  CastControlBackend? _activeBackend;
  bool _disposed = false;

  @override
  CastState build() {
    ref.watch(activeScopeKeyProvider);
    final local = ref.watch(localCastTransportProvider);
    final enablePoll = ref.watch(enableLiveSseProvider);
    _disposed = false;

    _localSub = local.sessionStream.listen((snap) {
      if (_disposed) return;
      _applySnapshot(snap);
    });

    if (enablePoll) {
      _reconcileTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!_disposed && state.isConnected) {
          unawaited(refreshSession());
        }
      });
    }

    ref.onDispose(() {
      _disposed = true;
      _reconcileTimer?.cancel();
      unawaited(_localSub?.cancel());
      unawaited(_castEngine?.dispose());
      _castEngine = null;
    });

    return const CastState();
  }

  void _applySnapshot(CastSessionSnapshot snap) {
    final prevAppId = state.session?.appId ?? '';
    final merged = (snap.appId.isEmpty && prevAppId.isNotEmpty)
        ? CastSessionSnapshot(
            sessionId: snap.sessionId,
            userId: snap.userId,
            appId: prevAppId,
            device: snap.device,
            bookId: snap.bookId,
            fileId: snap.fileId,
            phase: snap.phase,
            positionSeconds: snap.positionSeconds,
            durationSeconds: snap.durationSeconds,
            speed: snap.speed,
            volume: snap.volume,
            muted: snap.muted,
            captionsEnabled: snap.captionsEnabled,
            errorMessage: snap.errorMessage,
            updatedAt: snap.updatedAt,
          )
        : snap;
    state = state.copyWith(session: merged);
    _castEngine?.applySnapshot(merged);
  }

  Future<void> refreshCastConfig() async {
    try {
      final cfg = await ref.read(castApiProvider).getConfig();
      if (_disposed) return;
      state = state.copyWith(receiverConfig: cfg);
    } catch (_) {}
  }

  Future<void> updateReceiverAppId(String appId) async {
    final cfg = await ref.read(castApiProvider).updateConfig(appId);
    if (_disposed) return;
    state = state.copyWith(receiverConfig: cfg);
  }

  Future<void> refreshDevices({bool refresh = false}) async {
    state = state.copyWith(isDiscovering: true, clearError: true);
    try {
      final local = ref.read(localCastTransportProvider);
      final api = ref.read(castApiProvider);
      final results = await Future.wait([
        local.isSupported
            ? local.discoverDevices().catchError((_) => const <CastDevice>[])
            : Future<List<CastDevice>>.value(const []),
        api.listDevices(refresh: refresh).catchError((_) => const <CastDevice>[]),
      ]);
      if (_disposed) return;
      final byId = <String, CastDevice>{};
      for (final d in results[1]) {
        byId[d.id] = d;
      }
      for (final d in results[0]) {
        byId[d.id] = d;
      }
      state = state.copyWith(
        devices: byId.values.toList(),
        isDiscovering: false,
      );
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(isDiscovering: false, errorMessage: e.toString());
    }
  }

  Future<void> refreshSession() async {
    final local = ref.read(localCastTransportProvider);
    // Keep active LAN Cast session intact even when the server reports none.
    if (local.hasActiveSession) {
      final localSnap = local.currentSession;
      if (localSnap != null && !_disposed) _applySnapshot(localSnap);
      return;
    }
    try {
      final remote = await ref.read(castApiProvider).getSession();
      if (_disposed) return;
      if (remote == null && !local.hasActiveSession) {
        state = state.copyWith(clearSession: true);
      } else if (remote != null) {
        _applySnapshot(remote);
      }
    } catch (_) {}
  }

  Future<void> connectToDevice(CastDevice device) async {
    final playback = ref.read(playbackControllerProvider);
    final book = playback.book;
    if (book == null) {
      state = state.copyWith(errorMessage: 'Open an audiobook before casting.');
      return;
    }

    state = state.copyWith(isConnecting: true, clearError: true);
    try {
      final posSec =
          ref.read(playbackClockProvider).value.inMilliseconds / 1000.0;
      final hasReadalong =
          playback.mode == AudioPlaybackMode.readalong || book.hasReadalong;
      final local = ref.read(localCastTransportProvider);
      final CastControlBackend backend;
      final CastSessionSnapshot snap;

      if (device.isLocal && local.isSupported) {
        backend = local;
        final appId = device.hasVideo
            ? (state.receiverConfig?.effectiveAppId ?? 'CC1AD845')
            : 'CC1AD845';
        snap = await local.startSession(
          device: device,
          book: book,
          fileId: playback.fileId,
          positionSeconds: posSec,
          speed: playback.speed,
          captionsEnabled: false,
          hasReadalong: hasReadalong,
          receiverAppId: appId,
        );
      } else {
        backend = _ServerCastControlBackend(ref);
        snap = await ref.read(castApiProvider).startSession(
              deviceId: device.id,
              bookId: book.id,
              fileId: playback.fileId,
              positionSeconds: posSec,
              speed: playback.speed,
              captionsEnabled: false,
            );
      }
      if (_disposed) return;

      await _castEngine?.dispose();
      _activeBackend = backend;
      final engine = CastAudioPlayerEngine(backend, initial: snap);
      _castEngine = engine;
      state = state.copyWith(session: snap, isConnecting: false);

      await ref.read(playbackControllerProvider.notifier).attachCastEngine(
            engine,
            deviceName: device.name,
            initialPosition:
                Duration(milliseconds: (snap.positionSeconds * 1000).round()),
            speed: snap.speed,
            initialStatus: snap.toAudioPlaybackStatus(),
          );
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(isConnecting: false, errorMessage: e.toString());
    }
  }

  Future<void> setCastVolume(double volume) async {
    final backend = _activeBackend;
    if (backend == null) return;
    final snap = await backend.control(
      action: 'volume',
      volume: volume.clamp(0.0, 1.0),
    );
    if (snap != null && !_disposed) _applySnapshot(snap);
  }

  Future<void> setMuted(bool muted) async {
    final backend = _activeBackend;
    if (backend == null) return;
    final snap = await backend.control(action: 'mute', muted: muted);
    if (snap != null && !_disposed) _applySnapshot(snap);
  }

  Future<void> setCaptionsEnabled(bool enabled) async {
    final backend = _activeBackend;
    if (backend == null) return;
    final snap = await backend.control(
      action: 'captions',
      captionsEnabled: enabled,
    );
    if (snap != null && !_disposed) _applySnapshot(snap);
  }

  Future<void> disconnectToLocal() async {
    final currentPos =
        _castEngine?.currentPosition ?? ref.read(playbackClockProvider).value;
    final speed =
        state.session?.speed ?? ref.read(playbackControllerProvider).speed;
    final backend = _activeBackend;
    _activeBackend = null;
    try {
      await backend?.stop();
    } catch (_) {}
    await _castEngine?.dispose();
    _castEngine = null;
    if (!_disposed) state = state.copyWith(clearSession: true);
    await ref.read(playbackControllerProvider.notifier).detachCastEngine(
          handoffPosition: currentPos,
          speed: speed,
        );
  }
}

final castControllerProvider =
    NotifierProvider<CastController, CastState>(CastController.new);
