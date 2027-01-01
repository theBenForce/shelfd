import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/models/book.dart';
import '../../data/models/cast_models.dart';
import '../../data/repositories/audio_repository.dart';
import '../../data/services/api_service.dart';
import '../../data/services/cast_mdns_codec.dart';
import '../../data/services/cast_wire_codec.dart';
import 'local_cast_transport_base.dart';

const String _defaultMediaReceiverAppId = 'CC1AD845';
const String _nsConnection = 'urn:x-cast:com.google.cast.tp.connection';
const String _nsHeartbeat = 'urn:x-cast:com.google.cast.tp.heartbeat';
const String _nsReceiver = 'urn:x-cast:com.google.cast.receiver';
const String _nsMedia = 'urn:x-cast:com.google.cast.media';
const String _platformReceiverId = 'receiver-0';
const String _defaultSenderId = 'sender-0';
const String _androidDiscoveryChannelName = 'com.justwriteapps.shelfd/cast_discovery';
const int _twelveHoursSeconds = 43200;

Map<String, dynamic> _buildConnectPayload() => <String, dynamic>{
      'type': 'CONNECT',
      'origin': const <String, dynamic>{},
      'userAgent': 'Shelfd/1.0',
      'senderInfo': const <String, dynamic>{
        'sdkType': 2,
        'version': '15.605.1.3',
        'browserVersion': '44.0.2403.30',
        'platform': 4,
        'systemVersion': 'Linux',
        'connectionType': 1,
      },
    };

Map<String, dynamic> _buildClosePayload() => const <String, dynamic>{
      'type': 'CLOSE',
      'origin': <String, dynamic>{},
    };

typedef LocalDeviceDiscoverer = Future<List<CastDevice>> Function(Duration timeout);

class _QueueTrackOffset {
  final int itemId;
  final String audioSrc;
  final double globalBegin;
  final double globalEnd;

  const _QueueTrackOffset({
    required this.itemId,
    required this.audioSrc,
    required this.globalBegin,
    required this.globalEnd,
  });
}

class CastReceiverStatus {
  final String sessionId;
  final String transportId;
  final String appId;
  final double volume;
  final bool muted;
  final List<String> namespaces;

  const CastReceiverStatus({
    this.sessionId = '',
    this.transportId = '',
    this.appId = '',
    this.volume = 0.0,
    this.muted = false,
    this.namespaces = const [],
  });

  bool supportsNamespace(String ns) => namespaces.contains(ns);
}

class CastMediaStatus {
  final int mediaSessionId;
  final String playerState;
  final String idleReason;
  final double currentTime;
  final double duration;
  final double playbackRate;
  final int currentItemId;
  final int loadingItemId;
  final String extendedPlayerState;
  final List<int> activeTrackIds;

  const CastMediaStatus({
    this.mediaSessionId = 0,
    this.playerState = '',
    this.idleReason = '',
    this.currentTime = 0.0,
    this.duration = 0.0,
    this.playbackRate = 1.0,
    this.currentItemId = 0,
    this.loadingItemId = 0,
    this.extendedPlayerState = '',
    this.activeTrackIds = const [],
  });

  bool get isLoading =>
      playerState.toUpperCase() == 'LOADING' ||
      extendedPlayerState.toUpperCase() == 'LOADING' ||
      (playerState.toUpperCase() == 'IDLE' && loadingItemId > 0);
}

class DartCastV2Client {
  final String host;
  final int port;
  final String senderId;
  final void Function(CastReceiverStatus)? onReceiverStatus;
  final void Function(CastMediaStatus)? onMediaStatus;
  final void Function(Object? error)? onDisconnect;

  final SecureSocket _socket;
  final CastFrameChunkReader _frameReader = CastFrameChunkReader();
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};

  StreamSubscription<Uint8List>? _socketSub;
  Timer? _heartbeatTimer;
  DateTime _lastPongAt = DateTime.now();
  int _reqSeq = 0;
  int _mediaSessionId = 0;
  String _launchedAppId = '';
  String _transportId = '';
  String _sessionId = '';
  String? _launchErrorReason;
  final Set<String> _openChannels = <String>{};
  List<String> _appNamespaces = const [];
  bool _sawMediaMessage = false;
  Completer<void>? _receiverStatusSignal;
  Completer<Map<String, dynamic>>? _pendingLoadStatus;
  int _pendingLoadPrevSessionId = 0;
  bool _closed = false;

  DartCastV2Client._({
    required this.host,
    required this.port,
    required this.senderId,
    required this._socket,
    this.onReceiverStatus,
    this.onMediaStatus,
    this.onDisconnect,
  }) {
    _socketSub = _socket.listen(
      _onData,
      onError: (Object error) => _handleRemoteClose(error),
      onDone: () => _handleRemoteClose(null),
      cancelOnError: false,
    );
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_closed) return;
      if (DateTime.now().difference(_lastPongAt) > const Duration(seconds: 15)) {
        _handleRemoteClose(TimeoutException('Cast heartbeat timeout'));
        return;
      }
      _sendJsonSafe(_platformReceiverId, _nsHeartbeat, {'type': 'PING'});
    });
  }

  static Future<DartCastV2Client> connect(
    String host,
    int port, {
    String senderId = _defaultSenderId,
    Duration connectTimeout = const Duration(seconds: 6),
    void Function(CastReceiverStatus)? onReceiverStatus,
    void Function(CastMediaStatus)? onMediaStatus,
    void Function(Object? error)? onDisconnect,
  }) async {
    final resolvedPort = port > 0 ? port : 8009;
    final socket = await SecureSocket.connect(
      host,
      resolvedPort,
      timeout: connectTimeout,
      // Chromecast receivers present device-signed peer certs on LAN port 8009.
      onBadCertificate: (_) => true,
    );
    final client = DartCastV2Client._(
      host: host,
      port: resolvedPort,
      senderId: senderId,
      socket: socket,
      onReceiverStatus: onReceiverStatus,
      onMediaStatus: onMediaStatus,
      onDisconnect: onDisconnect,
    );
    try {
      await client._ensureChannelConnected(_platformReceiverId);
      return client;
    } catch (e) {
      await client.close();
      rethrow;
    }
  }

  Future<void> _ensureChannelConnected(String dest) async {
    if (!_openChannels.add(dest)) {
      return;
    }
    try {
      await _sendJson(dest, _nsConnection, _buildConnectPayload());
    } catch (_) {
      _openChannels.remove(dest);
      rethrow;
    }
  }

  Future<void> _waitForReceiverStatus() {
    final existing = _receiverStatusSignal;
    if (existing != null && !existing.isCompleted) {
      return existing.future;
    }
    final completer = Completer<void>();
    _receiverStatusSignal = completer;
    return completer.future;
  }

  void _notifyReceiverStatus() {
    final signal = _receiverStatusSignal;
    _receiverStatusSignal = null;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
  }

  Future<CastReceiverStatus> launch(
    String appId, {
    Duration readyTimeout = const Duration(seconds: 35),
    Duration probeTimeout = const Duration(milliseconds: 1200),
    Duration retryDelay = const Duration(milliseconds: 250),
  }) async {
    final targetApp = appId.isNotEmpty ? appId : _defaultMediaReceiverAppId;
    _launchedAppId = targetApp;
    _transportId = '';
    _sessionId = '';
    _launchErrorReason = null;
    _appNamespaces = const [];
    _sawMediaMessage = false;
    final deadline = DateTime.now().add(readyTimeout);

    bool isReceiverMediaReady(CastReceiverStatus s) {
      if (s.transportId.isEmpty) return false;
      if (s.supportsNamespace(_nsMedia) || _appNamespaces.contains(_nsMedia)) {
        return true;
      }
      // Fallback for non-standard receivers that omit namespaces in RECEIVER_STATUS.
      return s.namespaces.isEmpty &&
          _appNamespaces.isEmpty &&
          deadline.difference(DateTime.now()) <= const Duration(seconds: 4);
    }

    final launchAckTimeout = readyTimeout < const Duration(milliseconds: 2500)
        ? readyTimeout
        : const Duration(milliseconds: 2500);
    var rs = const CastReceiverStatus();
    try {
      final resp = await _request(
        _platformReceiverId,
        _nsReceiver,
        {
          'type': 'LAUNCH',
          'appId': targetApp,
        },
        timeout: launchAckTimeout,
      );
      rs = _parseReceiverStatus(resp, targetAppId: targetApp);
    } on TimeoutException {
      // Fall through to GET_STATUS / RECEIVER_STATUS readiness loop until deadline.
    }

    // Wait until the target appId appears in RECEIVER_STATUS with a transportId
    // and advertises urn:x-cast:com.google.cast.media before opening the virtual channel.
    while (!isReceiverMediaReady(rs)) {
      if (_closed) {
        throw StateError('Cast connection closed');
      }
      if (_launchErrorReason != null) {
        final reason = _launchErrorReason!;
        throw StateError(
          reason.isNotEmpty
              ? 'Cast receiver error: LAUNCH_ERROR ($reason)'
              : 'Cast receiver error: LAUNCH_ERROR',
        );
      }
      if (_transportId.isNotEmpty) {
        rs = CastReceiverStatus(
          sessionId: _sessionId,
          transportId: _transportId,
          appId: targetApp,
          volume: rs.volume,
          muted: rs.muted,
          namespaces: _appNamespaces.isNotEmpty ? _appNamespaces : rs.namespaces,
        );
        if (isReceiverMediaReady(rs)) {
          break;
        }
      }
      final statusRemaining = deadline.difference(DateTime.now());
      if (statusRemaining <= Duration.zero) {
        if (rs.transportId.isNotEmpty) {
          break;
        }
        throw StateError('Cast receiver launched without transportId');
      }
      final reqTimeout =
          statusRemaining < probeTimeout ? statusRemaining : probeTimeout;
      try {
        final statusResp = await _request(
          _platformReceiverId,
          _nsReceiver,
          {'type': 'GET_STATUS'},
          timeout: reqTimeout,
        );
        final polled = _parseReceiverStatus(statusResp, targetAppId: targetApp);
        if (polled.transportId.isNotEmpty) {
          rs = polled;
          if (isReceiverMediaReady(rs)) {
            break;
          }
        }
      } on TimeoutException {
        // Keep waiting until deadline.
      }
      if (_closed) {
        throw StateError('Cast connection closed');
      }
      if (_launchErrorReason != null) {
        final reason = _launchErrorReason!;
        throw StateError(
          reason.isNotEmpty
              ? 'Cast receiver error: LAUNCH_ERROR ($reason)'
              : 'Cast receiver error: LAUNCH_ERROR',
        );
      }
      if (_transportId.isNotEmpty) {
        rs = CastReceiverStatus(
          sessionId: _sessionId,
          transportId: _transportId,
          appId: targetApp,
          volume: rs.volume,
          muted: rs.muted,
          namespaces: _appNamespaces.isNotEmpty ? _appNamespaces : rs.namespaces,
        );
        if (isReceiverMediaReady(rs)) {
          break;
        }
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        if (rs.transportId.isNotEmpty) {
          break;
        }
        throw StateError('Cast receiver launched without transportId');
      }
      final waitDur = remaining < retryDelay ? remaining : retryDelay;
      await Future.any<void>([
        Future<void>.delayed(waitDur),
        _waitForReceiverStatus(),
      ]);
    }

    if (rs.transportId.isEmpty) {
      throw StateError('Cast receiver launched without transportId');
    }
    _transportId = rs.transportId;
    _sessionId = rs.sessionId;

    // Open the virtual connection once (reopening only if the receiver sent CLOSE)
    // and wait until the media namespace responds to GET_STATUS (or emits MEDIA_STATUS).
    while (true) {
      if (_closed) {
        throw StateError('Cast connection closed');
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException(
          'Timed out waiting for Cast receiver $targetApp media channel',
          readyTimeout,
        );
      }
      await _ensureChannelConnected(_transportId);
      if (_sawMediaMessage) {
        return rs;
      }
      final attemptTimeout = remaining < probeTimeout ? remaining : probeTimeout;
      try {
        await _request(
          _transportId,
          _nsMedia,
          {'type': 'GET_STATUS', 'options': 3},
          timeout: attemptTimeout,
        );
        return rs;
      } on TimeoutException {
        if (_sawMediaMessage) {
          return rs;
        }
        final afterRemaining = deadline.difference(DateTime.now());
        if (afterRemaining <= Duration.zero) {
          throw TimeoutException(
            'Timed out waiting for Cast receiver $targetApp media channel',
            readyTimeout,
          );
        }
        final waitDur = afterRemaining < retryDelay ? afterRemaining : retryDelay;
        await Future.any<void>([
          Future<void>.delayed(waitDur),
          _waitForReceiverStatus(),
        ]);
      }
    }
  }

  Future<CastMediaStatus> _loadRequest(Map<String, dynamic> payload) async {
    if (_transportId.isEmpty) {
      throw StateError('No active receiver transport');
    }
    _pendingLoadPrevSessionId = _mediaSessionId;
    final loadStatusCompleter = Completer<Map<String, dynamic>>();
    _pendingLoadStatus = loadStatusCompleter;
    try {
      final reqFuture = _request(_transportId, _nsMedia, payload);
      unawaited(reqFuture.then<void>((_) {}, onError: (_) {}));
      final resp = await Future.any<Map<String, dynamic>>([
        reqFuture,
        loadStatusCompleter.future,
      ]);
      final ms = _parseMediaStatus(resp);
      if (ms.mediaSessionId > 0) {
        _mediaSessionId = ms.mediaSessionId;
      }
      return ms;
    } finally {
      if (identical(_pendingLoadStatus, loadStatusCompleter)) {
        _pendingLoadStatus = null;
      }
    }
  }

  Future<CastMediaStatus> load(
    Map<String, dynamic> media, {
    double currentTime = 0.0,
    double? playbackRate,
    List<int> activeTrackIds = const [],
    Map<String, dynamic>? customData,
  }) async {
    final payload = <String, dynamic>{
      'type': 'LOAD',
      'autoplay': true,
      'currentTime': currentTime < 0 ? 0.0 : currentTime,
      'media': media,
      if (playbackRate != null && playbackRate >= 0.5 && playbackRate <= 2.0)
        'playbackRate': playbackRate,
      if (customData != null && customData.isNotEmpty) 'customData': customData,
      if (activeTrackIds.isNotEmpty) 'activeTrackIds': activeTrackIds,
    };
    return _loadRequest(payload);
  }

  Future<(CastMediaStatus, List<int>)> queueLoadAssigned(
    List<Map<String, dynamic>> items, {
    required int startIndex,
  }) async {
    final fullPayload = <String, dynamic>{
      'type': 'QUEUE_LOAD',
      'items': items,
      'startIndex': startIndex,
      'repeatMode': 'REPEAT_OFF',
    };
    if (utf8.encode(jsonEncode(fullPayload)).length <= 42 * 1024) {
      final ms = await _loadRequest(fullPayload);
      final assignedStart = ms.currentItemId > 0
          ? ms.currentItemId
          : (ms.loadingItemId > 0 ? ms.loadingItemId : startIndex + 1);
      final baseId = assignedStart - startIndex;
      return (ms, List<int>.generate(items.length, (i) => baseId + i));
    }

    // Large multi-track read-along books exceed CastV2's 64KB outgoing frame limit;
    // load the window containing startIndex first, then append/prepend chunks via QUEUE_INSERT.
    const maxChunkItems = 20;
    const maxChunkBytes = 36 * 1024;
    final chunks = <(int, int)>[];
    var cursor = 0;
    while (cursor < items.length) {
      var end = cursor;
      while (end < items.length && (end - cursor) < maxChunkItems) {
        final candidate = items.sublist(cursor, end + 1);
        final encodedLen = utf8
            .encode(
              jsonEncode(<String, dynamic>{
                'type': 'QUEUE_INSERT',
                'mediaSessionId': 999999,
                'insertBefore': 999999,
                'items': candidate,
              }),
            )
            .length;
        if (end > cursor && encodedLen > maxChunkBytes) {
          break;
        }
        end++;
      }
      chunks.add((cursor, end));
      cursor = end;
    }

    var startChunkIdx = chunks.indexWhere(
      (c) => startIndex >= c.$1 && startIndex < c.$2,
    );
    if (startChunkIdx < 0) startChunkIdx = 0;
    final (winStart, winEnd) = chunks[startChunkIdx];
    final localStart = startIndex - winStart;

    final loadPayload = <String, dynamic>{
      'type': 'QUEUE_LOAD',
      'items': items.sublist(winStart, winEnd),
      'startIndex': localStart,
      'repeatMode': 'REPEAT_OFF',
    };
    final ms = await _loadRequest(loadPayload);
    final assignedStart = ms.currentItemId > 0
        ? ms.currentItemId
        : (ms.loadingItemId > 0 ? ms.loadingItemId : localStart + 1);
    final baseId = assignedStart - localStart;

    final assignedIds = List<int>.filled(items.length, 0);
    for (var i = winStart; i < winEnd; i++) {
      assignedIds[i] = baseId + (i - winStart);
    }
    var nextId = baseId + (winEnd - winStart);

    if (_mediaSessionId <= 0) {
      try {
        await getMediaStatus();
      } catch (_) {}
    }

    Future<void> insertChunk(
      List<Map<String, dynamic>> chunk, {
      int? insertBefore,
    }) async {
      final cmd = <String, dynamic>{
        'type': 'QUEUE_INSERT',
        'mediaSessionId': _mediaSessionId,
        'items': chunk,
        'insertBefore': ?insertBefore,
      };
      try {
        await _request(_transportId, _nsMedia, cmd);
      } on StateError catch (e) {
        final msg = e.message;
        if (msg.contains('INVALID_MEDIA_SESSION_ID') ||
            msg.contains('INVALID_PLAYER_STATE')) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          try {
            await getMediaStatus();
          } catch (_) {}
          cmd['mediaSessionId'] = _mediaSessionId;
          await _request(_transportId, _nsMedia, cmd);
        } else {
          rethrow;
        }
      }
    }

    for (var cIdx = startChunkIdx + 1; cIdx < chunks.length; cIdx++) {
      final (cStart, cEnd) = chunks[cIdx];
      await insertChunk(items.sublist(cStart, cEnd));
      for (var i = cStart; i < cEnd; i++) {
        assignedIds[i] = nextId++;
      }
    }
    for (var cIdx = 0; cIdx < startChunkIdx; cIdx++) {
      final (cStart, cEnd) = chunks[cIdx];
      await insertChunk(items.sublist(cStart, cEnd), insertBefore: baseId);
      for (var i = cStart; i < cEnd; i++) {
        assignedIds[i] = nextId++;
      }
    }

    return (ms, assignedIds);
  }

  Future<CastMediaStatus> queueLoad(
    List<Map<String, dynamic>> items, {
    required int startIndex,
  }) async {
    final (ms, _) = await queueLoadAssigned(items, startIndex: startIndex);
    return ms;
  }

  Future<CastMediaStatus> play() => _mediaCommand({'type': 'PLAY'});

  Future<CastMediaStatus> pause() => _mediaCommand({'type': 'PAUSE'});

  Future<CastMediaStatus> seek(double positionSeconds) => _mediaCommand({
        'type': 'SEEK',
        'currentTime': positionSeconds < 0 ? 0.0 : positionSeconds,
      });

  Future<CastMediaStatus> queueJump(int itemId, double trackTime) async {
    final clampedTime = trackTime < 0 ? 0.0 : trackTime;
    final ms = await _mediaCommand({
      'type': 'QUEUE_UPDATE',
      'currentItemId': itemId,
      'currentTime': clampedTime,
    });
    if (!ms.isLoading &&
        ms.currentItemId == itemId &&
        clampedTime > 0 &&
        (ms.currentTime - clampedTime).abs() > 0.25) {
      return seek(clampedTime);
    }
    return ms;
  }

  Future<CastMediaStatus> setPlaybackRate(double rate) => _mediaCommand({
        'type': 'SET_PLAYBACK_RATE',
        'playbackRate': rate,
      });

  Future<CastMediaStatus> editTracksInfo(List<int> activeTrackIds) => _mediaCommand({
        'type': 'EDIT_TRACKS_INFO',
        'activeTrackIds': activeTrackIds,
      });

  Future<CastMediaStatus> getMediaStatus() async {
    if (_transportId.isEmpty) {
      throw StateError('No active receiver transport');
    }
    final resp = await _request(
      _transportId,
      _nsMedia,
      {'type': 'GET_STATUS', 'options': 3},
    );
    final ms = _parseMediaStatus(resp);
    if (ms.mediaSessionId > 0) {
      _mediaSessionId = ms.mediaSessionId;
    }
    return ms;
  }

  Future<CastReceiverStatus> setVolume({double? level, bool? muted}) async {
    final vol = <String, dynamic>{};
    if (level != null) {
      vol['level'] = level.clamp(0.0, 1.0);
    }
    if (muted != null) {
      vol['muted'] = muted;
    }
    final resp = await _request(_platformReceiverId, _nsReceiver, {
      'type': 'SET_VOLUME',
      'volume': vol,
    });
    return _parseReceiverStatus(resp);
  }

  Future<void> stop() async {
    if (_transportId.isNotEmpty && _mediaSessionId > 0) {
      try {
        await _mediaCommand({'type': 'STOP'});
      } catch (_) {}
    }
    if (_sessionId.isNotEmpty) {
      try {
        await _request(_platformReceiverId, _nsReceiver, {
          'type': 'STOP',
          'sessionId': _sessionId,
        });
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    if (_transportId.isNotEmpty && _openChannels.remove(_transportId)) {
      _sendJsonSafe(_transportId, _nsConnection, _buildClosePayload());
    }
    if (_openChannels.remove(_platformReceiverId)) {
      _sendJsonSafe(_platformReceiverId, _nsConnection, _buildClosePayload());
    }
    final sub = _socketSub;
    _socketSub = null;
    await sub?.cancel();
    try {
      await _socket.close();
    } catch (_) {
      _socket.destroy();
    }
    _failAllPending(StateError('Cast connection closed'));
    _notifyReceiverStatus();
  }

  void _handleRemoteClose(Object? error) {
    if (_closed) return;
    _closed = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    final sub = _socketSub;
    _socketSub = null;
    unawaited(sub?.cancel());
    _socket.destroy();
    _failAllPending(error ?? StateError('Cast connection closed'));
    _notifyReceiverStatus();
    onDisconnect?.call(error);
  }

  void _failAllPending(Object error) {
    final pending = Map<int, Completer<Map<String, dynamic>>>.from(_pending);
    _pending.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
    final pendingLoad = _pendingLoadStatus;
    _pendingLoadStatus = null;
    if (pendingLoad != null && !pendingLoad.isCompleted) {
      pendingLoad.completeError(error);
    }
  }

  Future<CastMediaStatus> _mediaCommand(Map<String, dynamic> payload) async {
    if (_transportId.isEmpty || _mediaSessionId <= 0) {
      throw StateError('No active media session');
    }
    final cmd = Map<String, dynamic>.from(payload)
      ..['mediaSessionId'] = _mediaSessionId;
    final resp = await _request(_transportId, _nsMedia, cmd);
    final ms = _parseMediaStatus(resp);
    if (ms.mediaSessionId > 0) {
      _mediaSessionId = ms.mediaSessionId;
    }
    return ms;
  }

  Future<Map<String, dynamic>> _request(
    String dest,
    String namespace,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (_closed) {
      throw StateError('Cast connection closed');
    }
    final reqId = ++_reqSeq;
    final body = Map<String, dynamic>.from(payload)..['requestId'] = reqId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[reqId] = completer;

    try {
      await _sendJson(dest, namespace, body);
      final resp = await completer.future.timeout(timeout);
      final type = resp['type']?.toString();
      if (type == 'LOAD_FAILED' ||
          type == 'INVALID_REQUEST' ||
          type == 'INVALID_PLAYER_STATE' ||
          type == 'LAUNCH_ERROR') {
        final reason = resp['reason']?.toString();
        if (reason != null && reason.isNotEmpty) {
          throw StateError('Cast receiver error: $type ($reason)');
        }
        throw StateError('Cast receiver error: $type');
      }
      return resp;
    } finally {
      _pending.remove(reqId);
    }
  }

  Future<void> _sendJson(
    String dest,
    String namespace,
    Map<String, dynamic> payload,
  ) async {
    if (_closed) {
      throw StateError('Cast connection closed');
    }
    final frame = encodeCastFrame(
      CastWireMessage(
        sourceId: senderId,
        destinationId: dest,
        namespace: namespace,
        payloadType: castPayloadTypeString,
        payloadUtf8: jsonEncode(payload),
      ),
    );
    _socket.add(frame);
    await _socket.flush();
  }

  void _sendJsonSafe(
    String dest,
    String namespace,
    Map<String, dynamic> payload,
  ) {
    if (_closed) return;
    try {
      final frame = encodeCastFrame(
        CastWireMessage(
          sourceId: senderId,
          destinationId: dest,
          namespace: namespace,
          payloadType: castPayloadTypeString,
          payloadUtf8: jsonEncode(payload),
        ),
      );
      _socket.add(frame);
    } catch (_) {}
  }

  void _onData(Uint8List chunk) {
    List<CastWireMessage> messages;
    try {
      messages = _frameReader.addChunk(chunk);
    } catch (e) {
      _handleRemoteClose(e);
      return;
    }

    for (final msg in messages) {
      if (msg.payloadType != castPayloadTypeString || msg.payloadUtf8.isEmpty) {
        continue;
      }
      Map<String, dynamic> body;
      try {
        final decoded = jsonDecode(msg.payloadUtf8);
        if (decoded is! Map) continue;
        body = Map<String, dynamic>.from(decoded);
      } catch (_) {
        continue;
      }

      final msgType = body['type']?.toString() ?? '';
      switch (msg.namespace) {
        case _nsHeartbeat:
          if (msgType == 'PING') {
            _sendJsonSafe(msg.sourceId, _nsHeartbeat, {'type': 'PONG'});
          } else if (msgType == 'PONG') {
            _lastPongAt = DateTime.now();
          }
          continue;
        case _nsConnection:
          if (msgType == 'CLOSE') {
            _openChannels.remove(msg.sourceId);
            if (msg.sourceId == _transportId) {
              _notifyReceiverStatus();
            }
          }
          continue;
        case _nsReceiver:
          if (msgType == 'RECEIVER_STATUS') {
            final rs = _parseReceiverStatus(body, targetAppId: _launchedAppId);
            if (_launchedAppId.isNotEmpty && rs.transportId.isNotEmpty) {
              if (_transportId.isNotEmpty && _transportId != rs.transportId) {
                _openChannels.remove(_transportId);
              }
              _transportId = rs.transportId;
              _sessionId = rs.sessionId;
              _appNamespaces = rs.namespaces;
            }
            _notifyReceiverStatus();
            onReceiverStatus?.call(rs);
          } else if (msgType == 'LAUNCH_ERROR') {
            _launchErrorReason = body['reason']?.toString() ?? '';
            _notifyReceiverStatus();
          } else if (msgType == 'LAUNCH_STATUS') {
            final status = (body['status']?.toString() ?? '').trim();
            final upper = status.toUpperCase();
            if (upper == 'USER_NOT_ALLOWED' ||
                upper == 'NOT_ALLOWED' ||
                upper == 'CANCELLED' ||
                upper == 'CANCELED' ||
                upper == 'LAUNCH_ERROR' ||
                upper == 'ERROR') {
              _launchErrorReason = status;
              _notifyReceiverStatus();
              body = <String, dynamic>{
                ...body,
                'type': 'LAUNCH_ERROR',
                'reason': status,
              };
            }
          }
          break;
        case _nsMedia:
          if (_transportId.isEmpty || msg.sourceId == _transportId) {
            _sawMediaMessage = true;
            _notifyReceiverStatus();
          }
          if (msgType == 'MEDIA_STATUS') {
            final ms = _parseMediaStatus(body);
            if (ms.mediaSessionId > 0) {
              _mediaSessionId = ms.mediaSessionId;
            }
            final pendingLoad = _pendingLoadStatus;
            if (pendingLoad != null && !pendingLoad.isCompleted) {
              final isNewSession = ms.mediaSessionId > 0 &&
                  (_pendingLoadPrevSessionId <= 0 ||
                      ms.mediaSessionId != _pendingLoadPrevSessionId);
              final isActiveOrLoading = ms.isLoading ||
                  ms.playerState == 'PLAYING' ||
                  ms.playerState == 'BUFFERING' ||
                  ms.playerState == 'PAUSED';
              if (isNewSession && isActiveOrLoading) {
                pendingLoad.complete(body);
                _pendingLoadStatus = null;
              }
            }
            onMediaStatus?.call(ms);
          }
          break;
      }

      final rawRid = body['requestId'];
      final rawLaunchRid = body['launchRequestId'];
      final corrId = (rawRid is num && rawRid > 0)
          ? rawRid.toInt()
          : ((rawLaunchRid is num && rawLaunchRid > 0)
              ? rawLaunchRid.toInt()
              : 0);
      if (corrId > 0) {
        final completer = _pending.remove(corrId);
        if (completer != null && !completer.isCompleted) {
          completer.complete(body);
        }
      }
    }
  }
}

CastReceiverStatus _parseReceiverStatus(
  Map<String, dynamic> body, {
  String targetAppId = '',
}) {
  final rawStatus = body['status'];
  if (rawStatus is! Map) return const CastReceiverStatus();
  final status = Map<String, dynamic>.from(rawStatus);

  var volume = 0.0;
  var muted = false;
  final rawVol = status['volume'];
  if (rawVol is Map) {
    final volMap = Map<String, dynamic>.from(rawVol);
    if (volMap['level'] is num) {
      volume = (volMap['level'] as num).toDouble();
    }
    if (volMap['muted'] is bool) {
      muted = volMap['muted'] as bool;
    }
  }

  var sessionId = '';
  var transportId = '';
  var appId = '';
  final namespaces = <String>[];
  final rawApps = status['applications'];
  if (rawApps is List && rawApps.isNotEmpty) {
    Map<String, dynamic>? selected;
    if (targetAppId.isNotEmpty) {
      final upperTarget = targetAppId.toUpperCase();
      for (final raw in rawApps) {
        if (raw is Map &&
            raw['appId']?.toString().toUpperCase() == upperTarget) {
          selected = Map<String, dynamic>.from(raw);
          break;
        }
      }
    } else if (rawApps.first is Map) {
      selected = Map<String, dynamic>.from(rawApps.first as Map);
    }
    if (selected != null) {
      sessionId = selected['sessionId']?.toString() ?? '';
      transportId = selected['transportId']?.toString() ?? '';
      appId = selected['appId']?.toString() ?? '';
      final rawNamespaces = selected['namespaces'];
      if (rawNamespaces is List) {
        for (final ns in rawNamespaces) {
          if (ns is Map && ns['name'] != null) {
            final name = ns['name'].toString();
            if (name.isNotEmpty) {
              namespaces.add(name);
            }
          }
        }
      }
    }
  }

  return CastReceiverStatus(
    sessionId: sessionId,
    transportId: transportId,
    appId: appId,
    volume: volume,
    muted: muted,
    namespaces: namespaces,
  );
}

CastMediaStatus _parseMediaStatus(Map<String, dynamic> body) {
  final rawStatuses = body['status'];
  if (rawStatuses is! List || rawStatuses.isEmpty) return const CastMediaStatus();
  final first = rawStatuses.first;
  if (first is! Map) return const CastMediaStatus();
  final entry = Map<String, dynamic>.from(first);

  var duration = 0.0;
  final rawMedia = entry['media'];
  if (rawMedia is Map && rawMedia['duration'] is num) {
    duration = (rawMedia['duration'] as num).toDouble();
  }

  var extendedPlayerState = '';
  final rawExt = entry['extendedStatus'];
  if (rawExt is Map) {
    extendedPlayerState = rawExt['playerState']?.toString() ?? '';
  }

  final activeTrackIds = <int>[];
  final rawTracks = entry['activeTrackIds'];
  if (rawTracks is List) {
    for (final raw in rawTracks) {
      if (raw is num) {
        activeTrackIds.add(raw.toInt());
      }
    }
  }

  final rawRate = entry['playbackRate'];
  final rate = (rawRate is num && rawRate > 0) ? rawRate.toDouble() : 1.0;

  return CastMediaStatus(
    mediaSessionId: (entry['mediaSessionId'] as num?)?.toInt() ?? 0,
    playerState: entry['playerState']?.toString() ?? '',
    idleReason: entry['idleReason']?.toString() ?? '',
    currentTime: (entry['currentTime'] as num?)?.toDouble() ?? 0.0,
    duration: duration,
    playbackRate: rate,
    currentItemId: (entry['currentItemId'] as num?)?.toInt() ?? 0,
    loadingItemId: (entry['loadingItemId'] as num?)?.toInt() ?? 0,
    extendedPlayerState: extendedPlayerState,
    activeTrackIds: activeTrackIds,
  );
}

class IoLocalCastTransport implements LocalCastTransport {
  final ApiService Function() _getApi;
  final AudioRepository Function() _getAudioRepo;
  final MethodChannel _discoveryChannel;
  final LocalDeviceDiscoverer? _udpDiscovererOverride;
  final Duration pollInterval;
  final Duration progressInterval;
  final bool? _isAndroidOverride;

  final _sessionController = StreamController<CastSessionSnapshot>.broadcast();
  Future<List<CastDevice>>? _inFlightDiscovery;

  DartCastV2Client? _client;
  CastSessionSnapshot? _session;
  List<_QueueTrackOffset> _queueTracks = const [];
  Timer? _pollTimer;
  DateTime _lastProgressSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _sessionCounter = 0;
  bool _disposed = false;

  IoLocalCastTransport(
    this._getApi,
    this._getAudioRepo, {
    MethodChannel? discoveryChannel,
    this._udpDiscovererOverride,
    this.pollInterval = const Duration(seconds: 2),
    this.progressInterval = const Duration(seconds: 10),
    this._isAndroidOverride,
  }) : _discoveryChannel =
            discoveryChannel ?? const MethodChannel(_androidDiscoveryChannelName);

  bool get _useAndroidNsd => _isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  @override
  bool get isSupported => true;

  @override
  bool get hasActiveSession => _session != null && _session!.isActive;

  @override
  CastSessionSnapshot? get currentSession => _session;

  @override
  Stream<CastSessionSnapshot> get sessionStream => _sessionController.stream;

  @override
  Future<List<CastDevice>> discoverDevices({
    Duration timeout = const Duration(milliseconds: 1800),
  }) {
    final existing = _inFlightDiscovery;
    if (existing != null) return existing;
    final future = _runDiscovery(timeout).whenComplete(() {
      _inFlightDiscovery = null;
    });
    _inFlightDiscovery = future;
    return future;
  }

  Future<List<CastDevice>> _runDiscovery(Duration timeout) async {
    final futures = <Future<List<CastDevice>>>[
      (_udpDiscovererOverride ?? _browseMdnsUdp)(timeout)
          .catchError((_) => const <CastDevice>[]),
    ];
    if (_useAndroidNsd) {
      futures.add(_discoverAndroidNsd(timeout));
    }

    final results = await Future.wait(futures);
    final byId = <String, CastDevice>{};
    for (final list in results) {
      for (final dev in list) {
        final localDev = dev.copyWith(isLocal: true);
        final prev = byId[localDev.id];
        if (prev == null || (prev.model.isEmpty && localDev.model.isNotEmpty)) {
          byId[localDev.id] = localDev;
        }
      }
    }

    final merged = byId.values.toList()
      ..sort((a, b) {
        final cmp = a.name.compareTo(b.name);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    return merged;
  }

  Future<List<CastDevice>> _discoverAndroidNsd(Duration timeout) async {
    try {
      final raw = await _discoveryChannel.invokeMethod<List<dynamic>>(
        'discoverDevices',
        {'timeoutMs': timeout.inMilliseconds},
      );
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((e) => CastDevice.fromJson(Map<String, dynamic>.from(e)))
          .where((d) => d.host.isNotEmpty)
          .map((d) => d.copyWith(isLocal: true))
          .toList();
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  Future<List<CastDevice>> _browseMdnsUdp(Duration timeout) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return const [];
    }
    final mcastAddr = InternetAddress(castMdnsMulticastIp);
    final quQuery = buildCastPtrQuery(unicastResponse: true);
    final qmQuery = buildCastPtrQuery(unicastResponse: false);
    final sendSockets = <RawDatagramSocket>[];
    final listenSockets = <RawDatagramSocket>[];
    final subs = <StreamSubscription<RawSocketEvent>>[];
    final accumulator = CastMdnsAccumulator();

    void sendPackets(List<Uint8List> packets) {
      for (final sock in sendSockets) {
        for (final pkt in packets) {
          try {
            sock.send(pkt, mcastAddr, castMdnsPort);
          } catch (_) {}
        }
      }
    }

    try {
      final activeInterfaces = <NetworkInterface>[];
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
          includeLinkLocal: false,
        );
        for (final iface in interfaces) {
          final hasIpv4 = iface.addresses.any(
            (a) => a.type == InternetAddressType.IPv4 && !a.isLoopback,
          );
          if (hasIpv4) {
            activeInterfaces.add(iface);
          }
        }
      } catch (_) {}

      // Bind one ephemeral UDP socket per active IPv4 address so multicast queries exit every NIC.
      for (final iface in activeInterfaces) {
        for (final addr in iface.addresses) {
          if (addr.type != InternetAddressType.IPv4 || addr.isLoopback) continue;
          try {
            final sock = await RawDatagramSocket.bind(addr, 0, reuseAddress: true);
            sock.multicastHops = 2;
            sendSockets.add(sock);
            listenSockets.add(sock);
          } catch (_) {}
        }
      }

      if (sendSockets.isEmpty) {
        final fallback = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          0,
          reuseAddress: true,
        );
        fallback.multicastHops = 2;
        sendSockets.add(fallback);
        listenSockets.add(fallback);
      }

      // Best-effort multicast listener on 224.0.0.251:5353 for QM responses.
      try {
        final mc = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          castMdnsPort,
          reuseAddress: true,
          reusePort: !Platform.isWindows,
        );
        mc.multicastLoopback = false;
        if (activeInterfaces.isNotEmpty) {
          for (final iface in activeInterfaces) {
            try {
              mc.joinMulticast(mcastAddr, iface);
            } catch (_) {}
          }
        } else {
          try {
            mc.joinMulticast(mcastAddr);
          } catch (_) {}
        }
        listenSockets.add(mc);
      } catch (_) {
        try {
          final mc = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            castMdnsPort,
            reuseAddress: true,
          );
          mc.multicastLoopback = false;
          try {
            mc.joinMulticast(mcastAddr);
          } catch (_) {}
          listenSockets.add(mc);
        } catch (_) {}
      }

      for (final sock in listenSockets) {
        final sub = sock.listen((event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final dg = sock.receive();
            if (dg == null) break;
            final followUps = accumulator.ingestPacket(
              dg.data,
              senderIp: dg.address.address,
            );
            for (final fu in followUps) {
              final q = buildCastFollowUpQuery(
                serviceInstance: fu.serviceInstance,
                targetHost: fu.targetHost,
              );
              if (q.isEmpty) continue;
              sendPackets([q]);
              try {
                if (dg.port > 0 && !dg.address.isMulticast) {
                  (sendSockets.first).send(q, dg.address, dg.port);
                }
              } catch (_) {}
            }
          }
        });
        subs.add(sub);
      }

      sendPackets([quQuery, qmQuery]);

      Timer? pulseTimer;
      if (timeout > const Duration(milliseconds: 750)) {
        pulseTimer = Timer(const Duration(milliseconds: 600), () {
          sendPackets([quQuery, qmQuery]);
        });
      }

      await Future<void>.delayed(timeout);
      pulseTimer?.cancel();
      return accumulator.buildDevices();
    } catch (_) {
      return accumulator.buildDevices();
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
      final closed = <RawDatagramSocket>{};
      for (final sock in [...sendSockets, ...listenSockets]) {
        if (closed.add(sock)) {
          sock.close();
        }
      }
    }
  }

  @override
  Future<CastSessionSnapshot> startSession({
    required CastDevice device,
    required Book book,
    String? fileId,
    double positionSeconds = 0.0,
    double speed = 1.0,
    bool captionsEnabled = false,
    bool hasReadalong = false,
    String? receiverAppId,
  }) async {
    await _stopInternal(emitIdle: false);

    final api = _getApi();
    final baseUrl = _trimTrailingSlash(api.baseUrl);
    final mediaToken = await api.mintBookMediaToken(
      book.id,
      ttlSeconds: _twelveHoursSeconds,
    );
    final token = mediaToken.token;
    final effectiveSpeed = speed > 0 ? speed : 1.0;
    final effectiveHasReadalong = book.hasReadalong || hasReadalong;
    final wantCaptions = captionsEnabled && device.hasVideo && effectiveHasReadalong;
    final trimmedAppId = receiverAppId?.trim() ?? '';
    final targetAppId = (device.hasVideo &&
            trimmedAppId.isNotEmpty &&
            trimmedAppId.toUpperCase() != _defaultMediaReceiverAppId)
        ? trimmedAppId
        : _defaultMediaReceiverAppId;
    final sessionId = 'local-${DateTime.now().microsecondsSinceEpoch}-${++_sessionCounter}';

    final client = await DartCastV2Client.connect(
      device.host,
      device.port,
      onReceiverStatus: (rs) => _handleReceiverStatus(sessionId, rs),
      onMediaStatus: (ms) => _handleMediaStatus(sessionId, ms),
      onDisconnect: (err) => _handleDisconnect(sessionId, err),
    );

    try {
      final rs = await client.launch(targetAppId);
      final artist = book.authors.isNotEmpty ? book.authors.first.name : '';
      final metadata = <String, dynamic>{
        'metadataType': 3,
        'title': book.title,
        if (artist.isNotEmpty) 'artist': artist,
        if (book.coverUrl != null && book.coverUrl!.isNotEmpty)
          'images': [
            {'url': _appendQueryParam('$baseUrl/api/v1/books/${book.id}/cover', 'token', token)},
          ],
      };
      final compactMetadata = <String, dynamic>{
        'metadataType': 3,
        'title': book.title,
        if (artist.isNotEmpty) 'artist': artist,
      };

      Map<String, dynamic> buildCustomData({
        required double trackGlobalBegin,
        required double trackGlobalEnd,
        String audioSrc = '',
        bool compact = false,
      }) {
        if (compact) {
          return <String, dynamic>{
            'shelfd': <String, dynamic>{
              'bookId': book.id,
              'trackGlobalBegin': trackGlobalBegin,
              'trackGlobalEnd': trackGlobalEnd,
            },
          };
        }
        return <String, dynamic>{
          'shelfd': <String, dynamic>{
            'bookId': book.id,
            'apiBase': baseUrl,
            'token': token,
            'layout': book.layout,
            'bookType': book.bookType,
            'title': book.title,
            'artist': artist,
            'trackGlobalBegin': trackGlobalBegin,
            'trackGlobalEnd': trackGlobalEnd,
            if (audioSrc.isNotEmpty) 'audioSrc': audioSrc,
          },
        };
      }

      ReadalongManifest? manifest;
      if ((fileId == null || fileId.isEmpty) && effectiveHasReadalong) {
        try {
          manifest = await api.getBookReadalong(book.id);
        } catch (_) {}
      }

      final queueTracks = <_QueueTrackOffset>[];
      var durationSeconds = book.durationSeconds ?? 0.0;
      CastMediaStatus ms;

      if (manifest != null && manifest.audioTracks.length > 1) {
        final items = <Map<String, dynamic>>[];
        var startIdx = 0;
        for (var i = 0; i < manifest.audioTracks.length; i++) {
          final tr = manifest.audioTracks[i];
          if (positionSeconds >= tr.globalBegin && positionSeconds < tr.globalEnd) {
            startIdx = i;
          }
          queueTracks.add(
            _QueueTrackOffset(
              itemId: i + 1,
              audioSrc: tr.audioSrc,
              globalBegin: tr.globalBegin,
              globalEnd: tr.globalEnd,
            ),
          );
          if (tr.globalEnd > durationSeconds) {
            durationSeconds = tr.globalEnd;
          }
        }
        for (var i = 0; i < manifest.audioTracks.length; i++) {
          final tr = manifest.audioTracks[i];
          final trackStart = (i == startIdx && positionSeconds > tr.globalBegin)
              ? positionSeconds - tr.globalBegin
              : 0.0;
          final resolvedTrackUrl = _appendQueryParam(
            api.resolveMediaStreamUrl(tr.streamUrl),
            'token',
            token,
          );
          final trackDur = tr.durationSeconds > 0
              ? tr.durationSeconds
              : (tr.globalEnd > tr.globalBegin ? tr.globalEnd - tr.globalBegin : 0.0);
          final isPrimaryItem = i == 0 || i == startIdx;
          final media = <String, dynamic>{
            'contentId': resolvedTrackUrl,
            'contentType': _detectAudioMime(tr.audioSrc),
            'streamType': 'BUFFERED',
            if (trackDur > 0) 'duration': trackDur,
            'metadata': isPrimaryItem ? metadata : compactMetadata,
            'customData': buildCustomData(
              trackGlobalBegin: tr.globalBegin,
              trackGlobalEnd: tr.globalEnd,
              audioSrc: tr.audioSrc,
              compact: !isPrimaryItem,
            ),
          };
          final activeIds = <int>[];
          if (device.hasVideo) {
            final vttBase =
                '$baseUrl/api/v1/books/${book.id}/readalong.vtt?track=${Uri.encodeQueryComponent(tr.audioSrc)}';
            media['tracks'] = [
              {
                'trackId': 1,
                'type': 'TEXT',
                'trackContentId': _appendQueryParam(vttBase, 'token', token),
                'trackContentType': 'text/vtt',
                'name': 'Read-Along',
                'subtype': 'SUBTITLES',
                'language': 'en-US',
              },
            ];
            if (wantCaptions) activeIds.add(1);
          }
          items.add({
            'media': media,
            'autoplay': true,
            if (trackStart > 0) 'startTime': trackStart,
            if (activeIds.isNotEmpty) 'activeTrackIds': activeIds,
          });
        }
        final (loadedMs, assignedIds) = await client.queueLoadAssigned(
          items,
          startIndex: startIdx,
        );
        ms = loadedMs;
        for (var i = 0; i < queueTracks.length; i++) {
          if (i < assignedIds.length && assignedIds[i] > 0) {
            final old = queueTracks[i];
            queueTracks[i] = _QueueTrackOffset(
              itemId: assignedIds[i],
              audioSrc: old.audioSrc,
              globalBegin: old.globalBegin,
              globalEnd: old.globalEnd,
            );
          }
        }
      } else {
        final streamPath = (fileId != null && fileId.isNotEmpty)
            ? '/api/v1/books/${book.id}/files/$fileId/stream'
            : '/api/v1/audiobooks/${book.id}/stream';
        final singleCustomData = buildCustomData(
          trackGlobalBegin: 0.0,
          trackGlobalEnd: durationSeconds,
        );
        final media = <String, dynamic>{
          'contentId': _appendQueryParam('$baseUrl$streamPath', 'token', token),
          'contentType': _resolveSingleStreamMime(book, fileId, manifest),
          'streamType': 'BUFFERED',
          if (durationSeconds > 0) 'duration': durationSeconds,
          'metadata': metadata,
          'customData': singleCustomData,
        };
        final activeIds = <int>[];
        if (device.hasVideo && effectiveHasReadalong) {
          final vttUrl = _appendQueryParam(
            '$baseUrl/api/v1/books/${book.id}/readalong.vtt',
            'token',
            token,
          );
          media['tracks'] = [
            {
              'trackId': 1,
              'type': 'TEXT',
              'trackContentId': vttUrl,
              'trackContentType': 'text/vtt',
              'name': 'Read-Along',
              'subtype': 'SUBTITLES',
              'language': 'en-US',
            },
          ];
          if (wantCaptions) activeIds.add(1);
        }
        ms = await client.load(
          media,
          currentTime: positionSeconds,
          playbackRate: effectiveSpeed,
          activeTrackIds: activeIds,
          customData: singleCustomData,
        );
      }

      if (!ms.isLoading && effectiveSpeed != 1.0) {
        try {
          ms = await client.setPlaybackRate(effectiveSpeed);
        } catch (_) {}
      }

      _client = client;
      _queueTracks = queueTracks;
      _lastProgressSaveAt = DateTime.now();
      final baseSnap = CastSessionSnapshot(
        sessionId: sessionId,
        userId: 'local',
        appId: targetAppId,
        device: device.copyWith(isLocal: true),
        bookId: book.id,
        fileId: fileId,
        phase: CastSessionPhase.loading,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds,
        speed: effectiveSpeed,
        volume: rs.volume > 0 ? rs.volume : 1.0,
        muted: rs.muted,
        captionsEnabled: wantCaptions,
        updatedAt: DateTime.now().toUtc(),
      );
      final snap = _applyMediaStatus(baseSnap, ms);
      _session = snap;
      _startPolling(sessionId, client);
      _emitSnapshot(snap);
      return snap;
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  @override
  Future<CastSessionSnapshot?> control({
    required String action,
    double? positionSeconds,
    double? speed,
    double? volume,
    bool? muted,
    bool? captionsEnabled,
  }) async {
    final client = _client;
    final current = _session;
    if (client == null || current == null) {
      return null;
    }

    final normalized = action.trim().toLowerCase();
    CastSessionSnapshot next;
    switch (normalized) {
      case 'play':
        next = _applyMediaStatus(current, await client.play());
        break;
      case 'pause':
        next = _applyMediaStatus(current, await client.pause());
        break;
      case 'seek':
        final targetPos = (positionSeconds ?? 0.0) < 0 ? 0.0 : (positionSeconds ?? 0.0);
        if (_queueTracks.length > 1) {
          var target = _queueTracks.last;
          for (final tr in _queueTracks) {
            if (targetPos >= tr.globalBegin && targetPos < tr.globalEnd) {
              target = tr;
              break;
            }
          }
          final ms = await client.queueJump(
            target.itemId,
            targetPos - target.globalBegin,
          );
          next = _applyMediaStatus(current, ms);
        } else {
          next = _applyMediaStatus(current, await client.seek(targetPos));
        }
        break;
      case 'speed':
        final targetSpeed = (speed ?? 1.0) > 0 ? (speed ?? 1.0) : 1.0;
        next = _applyMediaStatus(current, await client.setPlaybackRate(targetSpeed));
        break;
      case 'volume':
        final rs = await client.setVolume(level: volume, muted: muted);
        next = CastSessionSnapshot(
          sessionId: current.sessionId,
          userId: current.userId,
          appId: current.appId,
          device: current.device,
          bookId: current.bookId,
          fileId: current.fileId,
          phase: current.phase,
          positionSeconds: current.positionSeconds,
          durationSeconds: current.durationSeconds,
          speed: current.speed,
          volume: volume ?? (rs.volume > 0 ? rs.volume : current.volume),
          muted: muted ?? rs.muted,
          captionsEnabled: current.captionsEnabled,
          updatedAt: DateTime.now().toUtc(),
        );
        break;
      case 'captions':
        final enable = (captionsEnabled ?? false) && current.device.hasVideo;
        final ms = await client.editTracksInfo(enable ? const [1] : const []);
        final applied = _applyMediaStatus(current, ms);
        next = CastSessionSnapshot(
          sessionId: applied.sessionId,
          userId: applied.userId,
          appId: applied.appId,
          device: applied.device,
          bookId: applied.bookId,
          fileId: applied.fileId,
          phase: applied.phase,
          positionSeconds: applied.positionSeconds,
          durationSeconds: applied.durationSeconds,
          speed: applied.speed,
          volume: applied.volume,
          muted: applied.muted,
          captionsEnabled: enable,
          updatedAt: DateTime.now().toUtc(),
        );
        break;
      default:
        throw ArgumentError('Unsupported local cast action: $action');
    }

    if (_session?.sessionId != current.sessionId) {
      return _session;
    }
    _session = next;
    if (normalized == 'pause' || normalized == 'seek' || normalized == 'speed') {
      _lastProgressSaveAt = DateTime.now();
      unawaited(_persistProgress(next, isCompleted: false));
    }
    _emitSnapshot(next);
    return next;
  }

  @override
  Future<void> stop() => _stopInternal(emitIdle: true);

  Future<void> _stopInternal({required bool emitIdle}) async {
    _pollTimer?.cancel();
    _pollTimer = null;
    final client = _client;
    final ended = _session;
    _client = null;
    _session = null;
    _queueTracks = const [];

    if (ended != null) {
      unawaited(_persistProgress(ended, isCompleted: false));
    }
    if (client != null) {
      await client.stop();
      await client.close();
    }
    if (emitIdle && ended != null) {
      _emitSnapshot(
        CastSessionSnapshot(
          sessionId: ended.sessionId,
          userId: ended.userId,
          appId: ended.appId,
          device: ended.device,
          bookId: ended.bookId,
          fileId: ended.fileId,
          phase: CastSessionPhase.idle,
          positionSeconds: ended.positionSeconds,
          durationSeconds: ended.durationSeconds,
          speed: ended.speed,
          volume: ended.volume,
          muted: ended.muted,
          captionsEnabled: ended.captionsEnabled,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _sessionController.close();
  }

  void _startPolling(String sessionId, DartCastV2Client client) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) async {
      if (_disposed || _session?.sessionId != sessionId) return;
      try {
        final ms = await client.getMediaStatus();
        _handleMediaStatus(sessionId, ms);
      } catch (_) {}
    });
  }

  void _handleReceiverStatus(String sessionId, CastReceiverStatus rs) {
    final current = _session;
    if (current == null || current.sessionId != sessionId) return;
    final next = CastSessionSnapshot(
      sessionId: current.sessionId,
      userId: current.userId,
      appId: current.appId,
      device: current.device,
      bookId: current.bookId,
      fileId: current.fileId,
      phase: current.phase,
      positionSeconds: current.positionSeconds,
      durationSeconds: current.durationSeconds,
      speed: current.speed,
      volume: rs.volume > 0 ? rs.volume : current.volume,
      muted: rs.muted,
      captionsEnabled: current.captionsEnabled,
      updatedAt: DateTime.now().toUtc(),
    );
    _session = next;
    _emitSnapshot(next);
  }

  void _handleMediaStatus(String sessionId, CastMediaStatus ms) {
    final current = _session;
    if (current == null || current.sessionId != sessionId) return;
    final prevPhase = current.phase;
    final next = _applyMediaStatus(current, ms);
    _session = next;

    final client = _client;
    if (client != null &&
        (prevPhase == CastSessionPhase.loading ||
            prevPhase == CastSessionPhase.buffering) &&
        next.phase == CastSessionPhase.playing &&
        current.speed != 1.0 &&
        (ms.playbackRate - current.speed).abs() > 0.05) {
      unawaited(client.setPlaybackRate(current.speed).catchError((_) => ms));
    }

    var shouldSave = false;
    var isCompleted = false;
    if (ms.playerState.toUpperCase() == 'IDLE' &&
        ms.idleReason.toUpperCase() == 'FINISHED') {
      isCompleted = true;
      shouldSave = true;
    } else if (next.phase == CastSessionPhase.playing &&
        DateTime.now().difference(_lastProgressSaveAt) >= progressInterval) {
      shouldSave = true;
      _lastProgressSaveAt = DateTime.now();
    } else if (prevPhase != next.phase &&
        (next.phase == CastSessionPhase.paused || next.phase == CastSessionPhase.idle)) {
      shouldSave = true;
      _lastProgressSaveAt = DateTime.now();
    }

    if (shouldSave) {
      unawaited(_persistProgress(next, isCompleted: isCompleted));
    }
    _emitSnapshot(next);
  }

  void _handleDisconnect(String sessionId, Object? err) {
    final current = _session;
    if (current == null || current.sessionId != sessionId) return;
    _pollTimer?.cancel();
    _pollTimer = null;
    _client = null;
    _session = null;
    _queueTracks = const [];

    final errorSnap = CastSessionSnapshot(
      sessionId: current.sessionId,
      userId: current.userId,
      appId: current.appId,
      device: current.device,
      bookId: current.bookId,
      fileId: current.fileId,
      phase: CastSessionPhase.error,
      positionSeconds: current.positionSeconds,
      durationSeconds: current.durationSeconds,
      speed: current.speed,
      volume: current.volume,
      muted: current.muted,
      captionsEnabled: current.captionsEnabled,
      errorMessage: err?.toString(),
      updatedAt: DateTime.now().toUtc(),
    );
    unawaited(_persistProgress(errorSnap, isCompleted: false));
    _emitSnapshot(errorSnap);
  }

  CastSessionSnapshot _applyMediaStatus(CastSessionSnapshot current, CastMediaStatus ms) {
    var pos = current.positionSeconds;
    if (_queueTracks.length > 1) {
      if (ms.currentItemId > 0) {
        for (final tr in _queueTracks) {
          if (tr.itemId == ms.currentItemId) {
            pos = tr.globalBegin + ms.currentTime;
            break;
          }
        }
      } else if (ms.isLoading && ms.loadingItemId > 0 && ms.currentTime > 0) {
        for (final tr in _queueTracks) {
          if (tr.itemId == ms.loadingItemId) {
            pos = tr.globalBegin + ms.currentTime;
            break;
          }
        }
      }
    } else if (ms.isLoading &&
        ms.currentTime == 0 &&
        current.positionSeconds > 0) {
      pos = current.positionSeconds;
    } else if (ms.currentTime >= 0) {
      pos = ms.currentTime;
    }

    final dur = (ms.duration > 0 && _queueTracks.length <= 1)
        ? ms.duration
        : current.durationSeconds;
    final spd = ms.isLoading
        ? current.speed
        : (ms.playbackRate > 0 ? ms.playbackRate : current.speed);

    final upperState = ms.playerState.toUpperCase();
    final upperIdle = ms.idleReason.toUpperCase();
    String? errorMsg;
    CastSessionPhase phase;
    if (ms.isLoading) {
      phase = CastSessionPhase.loading;
    } else if (upperState == 'IDLE' && upperIdle == 'ERROR') {
      phase = CastSessionPhase.error;
      errorMsg = 'Cast receiver failed to load media';
    } else {
      phase = switch (upperState) {
        'PLAYING' => CastSessionPhase.playing,
        'PAUSED' => CastSessionPhase.paused,
        'BUFFERING' => CastSessionPhase.buffering,
        'IDLE' => CastSessionPhase.idle,
        _ => current.phase,
      };
    }

    final captions = ms.activeTrackIds.isNotEmpty
        ? true
        : current.captionsEnabled;

    return CastSessionSnapshot(
      sessionId: current.sessionId,
      userId: current.userId,
      appId: current.appId,
      device: current.device,
      bookId: current.bookId,
      fileId: current.fileId,
      phase: phase,
      positionSeconds: pos,
      durationSeconds: dur,
      speed: spd,
      volume: current.volume,
      muted: current.muted,
      captionsEnabled: captions,
      errorMessage: errorMsg,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  Future<void> _persistProgress(
    CastSessionSnapshot snap, {
    required bool isCompleted,
  }) async {
    try {
      await _getAudioRepo().saveProgress(
        snap.bookId,
        positionSeconds: snap.positionSeconds,
        speed: snap.speed,
        isCompleted: isCompleted,
      );
    } catch (_) {}
  }

  void _emitSnapshot(CastSessionSnapshot snap) {
    if (!_disposed && !_sessionController.isClosed) {
      _sessionController.add(snap);
    }
  }
}

String _trimTrailingSlash(String raw) {
  var s = raw.trim();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

String _appendQueryParam(String rawUrl, String key, String value) {
  if (value.isEmpty) return rawUrl;
  final uri = Uri.parse(rawUrl);
  final nextParams = Map<String, String>.from(uri.queryParameters);
  nextParams[key] = value;
  return uri.replace(queryParameters: nextParams).toString();
}

String _resolveSingleStreamMime(
  Book book,
  String? fileId,
  ReadalongManifest? manifest,
) {
  if (fileId != null && fileId.isNotEmpty) {
    for (final f in book.files) {
      if (f.id == fileId) {
        if (f.mimeType != null && f.mimeType!.trim().isNotEmpty) {
          return f.mimeType!.trim();
        }
        return _detectAudioMime(f.filePath);
      }
    }
  }
  if (manifest != null &&
      manifest.audioTracks.isNotEmpty &&
      manifest.audioTracks.first.audioSrc.isNotEmpty) {
    return _detectAudioMime(manifest.audioTracks.first.audioSrc);
  }
  for (final f in book.files) {
    if (f.fileType == 'audiobook' || f.fileType == 'audio') {
      if (f.mimeType != null && f.mimeType!.trim().isNotEmpty) {
        return f.mimeType!.trim();
      }
      return _detectAudioMime(f.filePath);
    }
  }
  if (book.filePath != null && book.filePath!.isNotEmpty) {
    return _detectAudioMime(book.filePath!);
  }
  return 'audio/mpeg';
}

String _detectAudioMime(String filePath) {
  final lower = filePath.toLowerCase();
  if (lower.endsWith('.m4b') || lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.ogg') || lower.endsWith('.oga')) return 'audio/ogg';
  if (lower.endsWith('.opus')) return 'audio/opus';
  if (lower.endsWith('.flac')) return 'audio/flac';
  if (lower.endsWith('.wav')) return 'audio/wav';
  return 'audio/mpeg';
}

LocalCastTransport createLocalCastTransport(
  ApiService Function() getApi,
  AudioRepository Function() getAudioRepo,
) {
  return IoLocalCastTransport(getApi, getAudioRepo);
}
