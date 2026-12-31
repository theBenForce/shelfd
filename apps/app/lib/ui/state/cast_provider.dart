import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/cast_models.dart';
import '../../data/services/api_service.dart';
import 'cast_audio_player_engine.dart';
import 'local_cast_transport.dart';
import 'providers.dart';

class CastState {
  final List<CastDevice> devices;
  final CastSessionSnapshot? session;
  final CastReceiverConfig? receiverConfig;
  final bool isDiscovering;
  final bool isBusy;
  final String? connectingDeviceId;
  final bool isSavingConfig;
  final String? errorMessage;

  const CastState({
    this.devices = const [],
    this.session,
    this.receiverConfig,
    this.isDiscovering = false,
    this.isBusy = false,
    this.connectingDeviceId,
    this.isSavingConfig = false,
    this.errorMessage,
  });

  bool get isConnected => session != null && session!.isActive;
  CastDevice? get activeDevice => isConnected ? session!.device : null;

  CastState copyWith({
    List<CastDevice>? devices,
    CastSessionSnapshot? session,
    bool clearSession = false,
    CastReceiverConfig? receiverConfig,
    bool? isDiscovering,
    bool? isBusy,
    String? connectingDeviceId,
    bool clearConnectingDevice = false,
    bool? isSavingConfig,
    String? errorMessage,
    bool clearError = false,
  }) {
    return CastState(
      devices: devices ?? this.devices,
      session: clearSession ? null : (session ?? this.session),
      receiverConfig: receiverConfig ?? this.receiverConfig,
      isDiscovering: isDiscovering ?? this.isDiscovering,
      isBusy: isBusy ?? this.isBusy,
      connectingDeviceId: clearConnectingDevice
          ? null
          : (connectingDeviceId ?? this.connectingDeviceId),
      isSavingConfig: isSavingConfig ?? this.isSavingConfig,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

final castAudioEngineProvider = Provider<CastAudioPlayerEngine>((ref) {
  final api = ref.read(apiServiceProvider);
  final engine = CastAudioPlayerEngine(api);
  ref.onDispose(() {
    unawaited(engine.dispose());
  });
  return engine;
});

final localCastTransportProvider = Provider<LocalCastTransport>((ref) {
  final transport = createLocalCastTransport(
    () => ref.read(apiServiceProvider),
    () => ref.read(audioRepositoryProvider),
  );
  ref.onDispose(() {
    unawaited(transport.dispose());
  });
  return transport;
});

class CastNotifier extends Notifier<CastState> {
  Timer? _reconcileTimer;
  StreamSubscription<CastSessionSnapshot>? _localSessionSub;
  bool _isDisposed = false;

  ApiService get _api => ref.read(apiServiceProvider);
  CastAudioPlayerEngine get _castEngine => ref.read(castAudioEngineProvider);
  LocalCastTransport get _localTransport => ref.read(localCastTransportProvider);

  @override
  CastState build() {
    _isDisposed = false;
    // Keep SSE connected even when mounted on fullscreen /listen or /read routes outside AppShell.
    ref.watch(queueProvider);

    _localSessionSub?.cancel();
    _localSessionSub =
        _localTransport.sessionStream.listen(_handleLocalSessionEvent);

    ref.onDispose(() {
      _isDisposed = true;
      _reconcileTimer?.cancel();
      _localSessionSub?.cancel();
    });

    unawaited(Future<void>.microtask(_bootstrap));
    _reconcileTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_isDisposed && state.isConnected) {
        unawaited(refreshSession());
      }
    });

    return const CastState();
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      refreshCastConfig(),
      refreshSession(),
      refreshDevices(refresh: false),
    ]);
  }

  Future<void> refreshCastConfig() async {
    if (_isDisposed) return;
    try {
      final cfg = await _api.getCastConfig();
      if (_isDisposed) return;
      state = state.copyWith(receiverConfig: cfg);
    } catch (_) {
      // Ignore transient config fetch errors; defaults fall back to CC1AD845.
    }
  }

  Future<bool> saveReceiverAppId(String appId) async {
    if (_isDisposed) return false;
    state = state.copyWith(isSavingConfig: true, clearError: true);
    try {
      final cfg = await _api.updateCastConfig(receiverAppId: appId.trim());
      if (_isDisposed) return false;
      state = state.copyWith(
        receiverConfig: cfg,
        isSavingConfig: false,
        clearError: true,
      );
      return true;
    } catch (e) {
      if (_isDisposed) return false;
      state = state.copyWith(
        isSavingConfig: false,
        errorMessage: 'Failed to save Cast receiver App ID: $e',
      );
      return false;
    }
  }

  Future<void> refreshDevices({bool refresh = true}) async {
    if (_isDisposed) return;
    state = state.copyWith(isDiscovering: true, clearError: true);

    Object? localError;
    Object? serverError;
    var localDevices = const <CastDevice>[];
    var serverDevices = const <CastDevice>[];

    final localFuture = _localTransport.isSupported
        ? _localTransport.discoverDevices().catchError((Object e) {
            localError = e;
            return const <CastDevice>[];
          })
        : Future<List<CastDevice>>.value(const <CastDevice>[]);

    final serverFuture =
        _api.getCastDevices(refresh: refresh).catchError((Object e) {
      serverError = e;
      return const <CastDevice>[];
    });

    final results = await Future.wait<List<CastDevice>>([
      localFuture,
      serverFuture,
    ]);
    if (_isDisposed) return;

    localDevices = results[0];
    serverDevices = results[1];
    final merged = _mergeDevices(
      localDevices: localDevices,
      serverDevices: serverDevices,
      preferLocal: _localTransport.isSupported,
    );

    String? errorMsg;
    if (merged.isEmpty) {
      if (!_localTransport.isSupported && serverError != null) {
        errorMsg = 'Failed to scan Cast devices: $serverError';
      } else if (_localTransport.isSupported &&
          localError != null &&
          serverError != null) {
        errorMsg = 'Failed to scan Cast devices: $localError';
      }
    }

    state = state.copyWith(
      devices: merged,
      isDiscovering: false,
      errorMessage: errorMsg,
      clearError: errorMsg == null,
    );
  }

  List<CastDevice> _mergeDevices({
    required List<CastDevice> localDevices,
    required List<CastDevice> serverDevices,
    required bool preferLocal,
  }) {
    final byId = <String, CastDevice>{};
    final idByHostPort = <String, String>{};

    void put(CastDevice dev) {
      final hostKey =
          dev.host.isNotEmpty ? '${dev.host.toLowerCase()}:${dev.port}' : '';
      final existingIdForHost =
          hostKey.isNotEmpty ? idByHostPort[hostKey] : null;
      if (existingIdForHost != null && existingIdForHost != dev.id) {
        byId.remove(existingIdForHost);
      }
      byId[dev.id] = dev;
      if (hostKey.isNotEmpty) {
        idByHostPort[hostKey] = dev.id;
      }
    }

    if (preferLocal) {
      for (final d in serverDevices) {
        put(d);
      }
      for (final d in localDevices) {
        put(d.copyWith(isLocal: true));
      }
    } else {
      for (final d in localDevices) {
        put(d.copyWith(isLocal: true));
      }
      for (final d in serverDevices) {
        put(d);
      }
    }

    final out = byId.values.toList()
      ..sort((a, b) {
        final cmp = a.name.compareTo(b.name);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    return out;
  }

  Future<void> refreshSession() async {
    if (_isDisposed) return;
    if (_localTransport.hasActiveSession) return;
    try {
      final snap = await _api.getCastSession();
      if (_isDisposed || _localTransport.hasActiveSession) return;
      if (snap != null && snap.isActive) {
        handleSessionEvent(snap);
      } else if (state.isConnected) {
        _castEngine.setControlBackend(null);
        state = state.copyWith(clearSession: true);
        await ref.read(audioPlayerProvider.notifier).handoffToLocal();
      }
    } catch (_) {
      // Ignore transient poll errors; SSE or next poll will reconcile.
    }
  }

  void handleDevicesEvent(List<CastDevice> devices) {
    if (_isDisposed) return;
    final currentLocal = state.devices.where((d) => d.isLocal).toList();
    final merged = _mergeDevices(
      localDevices: currentLocal,
      serverDevices: devices,
      preferLocal: _localTransport.isSupported,
    );
    state = state.copyWith(devices: merged, isDiscovering: false);
  }

  void _handleLocalSessionEvent(CastSessionSnapshot snapshot) {
    if (_isDisposed) return;
    if (!snapshot.isActive) {
      _castEngine.setControlBackend(null);
      final wasConnected = state.isConnected;
      state = state.copyWith(
        clearSession: true,
        errorMessage: snapshot.errorMessage,
      );
      if (wasConnected) {
        unawaited(ref.read(audioPlayerProvider.notifier).handoffToLocal());
      }
      return;
    }

    _castEngine.setControlBackend(_localTransport);
    state = state.copyWith(session: snapshot, clearError: true);
    _castEngine.applyServerSnapshot(snapshot);
    unawaited(ref.read(audioPlayerProvider.notifier).adoptCastSession(snapshot));
  }

  void handleSessionEvent(CastSessionSnapshot snapshot) {
    if (_isDisposed) return;
    if (_localTransport.hasActiveSession) return;

    if (!snapshot.isActive) {
      _castEngine.setControlBackend(null);
      final wasConnected = state.isConnected;
      state = state.copyWith(
        clearSession: true,
        errorMessage: snapshot.errorMessage,
      );
      if (wasConnected) {
        unawaited(ref.read(audioPlayerProvider.notifier).handoffToLocal());
      }
      return;
    }

    _castEngine.setControlBackend(null);
    state = state.copyWith(session: snapshot, clearError: true);
    _castEngine.applyServerSnapshot(snapshot);
    unawaited(ref.read(audioPlayerProvider.notifier).adoptCastSession(snapshot));
  }

  Future<void> connectToDevice(
    CastDevice device, {
    bool? captionsEnabled,
  }) async {
    if (_isDisposed) return;
    final playerState = ref.read(audioPlayerProvider);
    final book = playerState.book;
    if (book == null) return;

    final useLocal = device.isLocal && _localTransport.isSupported;
    final hasReadalong = book.hasReadalong ||
        playerState.playbackMode == AudioPlaybackMode.readalong;
    final customReceiverActive = device.hasVideo &&
        (state.receiverConfig?.customReceiverConfigured ?? false);
    final wantCaptions =
        captionsEnabled ?? (device.hasVideo && hasReadalong && !customReceiverActive);
    final startPos = playerState.isAtEnd
        ? 0.0
        : playerState.position.inMilliseconds / 1000.0;

    state = state.copyWith(
      isBusy: true,
      connectingDeviceId: device.id,
      clearError: true,
    );
    try {
      CastSessionSnapshot snap;
      if (useLocal) {
        _castEngine.setControlBackend(_localTransport);
        snap = await _localTransport.startSession(
          device: device,
          book: book,
          positionSeconds: startPos,
          speed: playerState.speed,
          captionsEnabled: wantCaptions,
          hasReadalong: hasReadalong,
          receiverAppId: state.receiverConfig?.effectiveAppId,
        );
      } else {
        if (_localTransport.hasActiveSession) {
          await _localTransport.stop();
        }
        _castEngine.setControlBackend(null);
        snap = await _api.startCastSession(
          deviceId: device.id,
          bookId: book.id,
          positionSeconds: startPos,
          speed: playerState.speed,
          captionsEnabled: wantCaptions,
        );
      }
      if (_isDisposed) return;
      state = state.copyWith(
        session: snap,
        isBusy: false,
        clearConnectingDevice: true,
      );
      _castEngine.applyServerSnapshot(snap, forceSnap: true);
      await ref
          .read(audioPlayerProvider.notifier)
          .handoffToCast(device, snapshot: snap);
    } catch (e) {
      if (!_localTransport.hasActiveSession) {
        _castEngine.setControlBackend(null);
      }
      if (_isDisposed) return;
      state = state.copyWith(
        isBusy: false,
        clearConnectingDevice: true,
        errorMessage: 'Failed to connect to ${device.name}: $e',
      );
    }
  }

  Future<void> disconnectToLocal() async {
    if (_isDisposed) return;
    state = state.copyWith(
      isBusy: true,
      clearConnectingDevice: true,
      clearError: true,
    );
    try {
      if (_localTransport.hasActiveSession) {
        await _localTransport.stop();
      } else {
        await _api.stopCastSession();
      }
    } catch (_) {
      // Always restore local engine even if receiver already dropped.
    }
    _castEngine.setControlBackend(null);
    if (_isDisposed) return;
    state = state.copyWith(
      clearSession: true,
      isBusy: false,
      clearConnectingDevice: true,
    );
    await ref.read(audioPlayerProvider.notifier).handoffToLocal();
  }

  Future<void> setCastVolume(double volume) async {
    if (_isDisposed || !state.isConnected) return;
    try {
      final clamped = volume.clamp(0.0, 1.0);
      final snap = _localTransport.hasActiveSession
          ? await _localTransport.control(action: 'volume', volume: clamped)
          : await _api.controlCastSession(action: 'volume', volume: clamped);
      if (_isDisposed || snap == null) return;
      state = state.copyWith(session: snap);
    } catch (_) {}
  }

  Future<void> setCaptionsEnabled(bool enabled) async {
    if (_isDisposed || !state.isConnected) return;
    try {
      final snap = _localTransport.hasActiveSession
          ? await _localTransport.control(
              action: 'captions',
              captionsEnabled: enabled,
            )
          : await _api.controlCastSession(
              action: 'captions',
              captionsEnabled: enabled,
            );
      if (_isDisposed || snap == null) return;
      state = state.copyWith(session: snap);
      _castEngine.applyServerSnapshot(snap);
    } catch (_) {}
  }
}

final castProvider = NotifierProvider<CastNotifier, CastState>(
  () => CastNotifier(),
);
