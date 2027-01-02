import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/api/auth_api.dart';
import 'package:shelf/data/api/reader_api.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/domain/auth_session.dart';
import 'package:shelf/domain/book.dart';
import 'package:shelf/domain/cast.dart';
import 'package:shelf/domain/playback.dart';
import 'package:shelf/domain/reader.dart';
import 'package:shelf/platform/audio/audio_engine.dart';
import 'package:shelf/platform/cast/cast_mdns_codec.dart';
import 'package:shelf/platform/cast/cast_wire_codec.dart';
import 'package:shelf/platform/cast/local_cast_transport_base.dart';
import 'package:shelf/platform/cast/local_cast_transport_io.dart';
import 'package:shelf/state/cast_controller.dart';
import 'package:shelf/state/playback_controller.dart';
import 'package:shelf/state/session_controller.dart';

class _TestCastMediaBackend implements CastMediaBackend {
  final ShelfdHttpClient httpClient;
  late final AuthApi _auth = AuthApi(httpClient);
  late final ReaderApi _reader = ReaderApi(httpClient);

  _TestCastMediaBackend(this.httpClient);

  @override
  String get baseUrl => httpClient.baseUrl;

  @override
  Future<MediaToken> mintBookMediaToken(String bookId, {int ttlSeconds = 3600}) =>
      _auth.mintBookMediaToken(bookId, ttlSeconds: ttlSeconds);

  @override
  Future<ReadalongManifest?> getBookReadalong(String bookId) =>
      _reader.getBookReadalong(bookId);

  @override
  String resolveMediaStreamUrl(String streamUrl) =>
      _reader.resolveMediaStreamUrl(streamUrl);

  @override
  Future<void> saveAudiobookProgress(
    String bookId, {
    required double positionSeconds,
    required double speed,
    required bool isCompleted,
  }) =>
      _reader.saveAudiobookProgress(
        bookId,
        positionSeconds: positionSeconds,
        speed: speed,
        isCompleted: isCompleted,
      );
}

class _LoopbackCastReceiver {
  final SecureServerSocket server;
  final Directory tempDir;
  final List<Map<String, dynamic>> received = [];
  final List<Socket> _sockets = [];
  int _currentItemId = 1;
  int _loadingItemId = 0;
  int _nextItemId = 1;
  final List<int> _queueItemIds = [];
  final Map<int, String> queueItemContentById = {};
  double _currentTime = 0.0;
  double _playbackRate = 1.0;
  String _playerState = 'PLAYING';
  List<int> _activeTrackIds = const [1];
  int _mediaSessionId = 42;
  String _launchedAppId = '';
  double _volume = 0.8;
  int coldLaunchMediaDrops = 0;
  int delayedMediaNamespacePolls = 0;
  bool simulateCafLoadingStatus = false;
  bool simulateLaunchStatus = false;
  bool broadcastReceiverStatusOnLaunch = true;
  String? rejectLaunchStatusReason;
  bool simulateUnsolicitedLoadMediaStatus = false;
  String? rejectAppId;
  bool sawQueueItemId = false;
  int maxPayloadBytes = 0;
  final Map<String, int> connectsByDest = {};
  final Map<String, Map<String, dynamic>> lastConnectPayload = {};
  List<String> _namespacesForApp() {
    if (delayedMediaNamespacePolls > 0) {
      delayedMediaNamespacePolls--;
      return const [];
    }
    return const ['urn:x-cast:com.google.cast.media'];
  }

  List<Map<String, dynamic>> _namespaceObjects() => [
    for (final ns in _namespacesForApp()) {'name': ns},
  ];

  List<int> get queueItemIds => List<int>.unmodifiable(_queueItemIds);
  int get currentItemId => _currentItemId;

  _LoopbackCastReceiver._(this.server, this.tempDir) {
    server.listen(_handleClient);
  }

  int get port => server.port;

  static Future<_LoopbackCastReceiver> start() async {
    final tempDir = await Directory.systemTemp.createTemp('shelfd-cast-test-');
    final certPath = '${tempDir.path}/cert.pem';
    final keyPath = '${tempDir.path}/key.pem';

    final res = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'ec',
      '-pkeyopt',
      'ec_paramgen_curve:prime256v1',
      '-keyout',
      keyPath,
      '-out',
      certPath,
      '-days',
      '1',
      '-nodes',
      '-subj',
      '/CN=127.0.0.1',
    ]);
    if (res.exitCode != 0) {
      await tempDir.delete(recursive: true);
      throw StateError('openssl failed: ${res.stderr}');
    }

    final ctx = SecurityContext()
      ..useCertificateChain(certPath)
      ..usePrivateKey(keyPath);
    final server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      ctx,
    );
    return _LoopbackCastReceiver._(server, tempDir);
  }

  void _handleClient(SecureSocket socket) {
    _sockets.add(socket);
    final reader = CastFrameChunkReader();
    socket.listen(
      (chunk) {
        final msgs = reader.addChunk(chunk);
        for (final msg in msgs) {
          if (msg.payloadType != castPayloadTypeString ||
              msg.payloadUtf8.isEmpty) {
            continue;
          }
          final payloadLen = utf8.encode(msg.payloadUtf8).length;
          if (payloadLen > maxPayloadBytes) {
            maxPayloadBytes = payloadLen;
          }
          final body = Map<String, dynamic>.from(
            jsonDecode(msg.payloadUtf8) as Map,
          );
          received.add({
            'source': msg.sourceId,
            'namespace': msg.namespace,
            'destination': msg.destinationId,
            'body': body,
          });
          _respond(socket, msg, body);
        }
      },
      onError: (_) {},
      onDone: () {},
    );
  }

  void _respond(
    SecureSocket socket,
    CastWireMessage msg,
    Map<String, dynamic> body,
  ) {
    final type = body['type']?.toString() ?? '';
    final reqId = body['requestId'];
    void send(String src, String ns, Map<String, dynamic> payload) {
      final frame = encodeCastFrame(
        CastWireMessage(
          sourceId: src,
          destinationId: msg.sourceId,
          namespace: ns,
          payloadType: castPayloadTypeString,
          payloadUtf8: jsonEncode(payload),
        ),
      );
      socket.add(frame);
    }

    if (msg.namespace == 'urn:x-cast:com.google.cast.tp.connection') {
      if (type == 'CONNECT') {
        connectsByDest[msg.destinationId] =
            (connectsByDest[msg.destinationId] ?? 0) + 1;
        lastConnectPayload[msg.destinationId] = Map<String, dynamic>.from(body);
      }
      return;
    }

    if (msg.namespace == 'urn:x-cast:com.google.cast.tp.heartbeat' &&
        type == 'PING') {
      send(msg.destinationId, msg.namespace, {'type': 'PONG'});
      return;
    }

    if (msg.namespace == 'urn:x-cast:com.google.cast.receiver') {
      if (type == 'LAUNCH') {
        if (rejectAppId != null && body['appId']?.toString() == rejectAppId) {
          send('receiver-0', msg.namespace, {
            'type': 'LAUNCH_ERROR',
            'requestId': reqId,
            'reason': 'NOT_FOUND',
          });
          return;
        }
        if (rejectLaunchStatusReason != null) {
          send('receiver-0', msg.namespace, {
            'type': 'LAUNCH_STATUS',
            'launchRequestId': reqId,
            'status': rejectLaunchStatusReason,
          });
          return;
        }
        _launchedAppId = body['appId']?.toString() ?? '';
        if (simulateLaunchStatus) {
          send('receiver-0', msg.namespace, {
            'type': 'LAUNCH_STATUS',
            'launchRequestId': reqId,
            'status': 'USER_ALLOWED',
          });
          if (broadcastReceiverStatusOnLaunch) {
            final appId = _launchedAppId;
            final nsList = _namespaceObjects();
            Future<void>.delayed(const Duration(milliseconds: 40), () {
              if (!socket.remotePort.isNegative) {
                try {
                  final frame = encodeCastFrame(
                    CastWireMessage(
                      sourceId: 'receiver-0',
                      destinationId: '*',
                      namespace: msg.namespace,
                      payloadType: castPayloadTypeString,
                      payloadUtf8: jsonEncode({
                        'type': 'RECEIVER_STATUS',
                        'requestId': 0,
                        'status': {
                          'volume': {'level': _volume, 'muted': false},
                          'applications': [
                            {
                              'appId': appId,
                              'sessionId': 'sess-cast-1',
                              'transportId': 'transport-1',
                              'namespaces': nsList,
                            },
                          ],
                        },
                      }),
                    ),
                  );
                  socket.add(frame);
                } catch (_) {}
              }
            });
          }
          return;
        }
        send('receiver-0', msg.namespace, {
          'type': 'RECEIVER_STATUS',
          'requestId': reqId,
          'status': {
            'volume': {'level': _volume, 'muted': false},
            'applications': [
              {
                'appId': _launchedAppId,
                'sessionId': 'sess-cast-1',
                'transportId': 'transport-1',
                'namespaces': _namespaceObjects(),
              },
            ],
          },
        });
      } else if (type == 'GET_STATUS') {
        send('receiver-0', msg.namespace, {
          'type': 'RECEIVER_STATUS',
          'requestId': reqId,
          'status': {
            'volume': {'level': _volume, 'muted': false},
            'applications': _launchedAppId.isEmpty
                ? const []
                : [
                    {
                      'appId': _launchedAppId,
                      'sessionId': 'sess-cast-1',
                      'transportId': 'transport-1',
                      'namespaces': _namespaceObjects(),
                    },
                  ],
          },
        });
      } else if (type == 'SET_VOLUME') {
        final vol = body['volume'] as Map?;
        if (vol != null && vol['level'] is num) {
          _volume = (vol['level'] as num).toDouble();
        }
        send('receiver-0', msg.namespace, {
          'type': 'RECEIVER_STATUS',
          'requestId': reqId,
          'status': {
            'volume': {'level': _volume, 'muted': false},
          },
        });
      } else if (type == 'STOP') {
        send('receiver-0', msg.namespace, {
          'type': 'RECEIVER_STATUS',
          'requestId': reqId,
          'status': {
            'volume': {'level': _volume, 'muted': false},
          },
        });
      }
      return;
    }

    if (msg.namespace == 'urn:x-cast:com.google.cast.media') {
      if (coldLaunchMediaDrops > 0) {
        coldLaunchMediaDrops--;
        return;
      }
      var respReqId = reqId;
      switch (type) {
        case 'LOAD':
          if (simulateUnsolicitedLoadMediaStatus) {
            _mediaSessionId++;
            respReqId = 0;
          }
          _currentItemId = 1;
          _currentTime = (body['currentTime'] as num?)?.toDouble() ?? 0.0;
          if (simulateCafLoadingStatus) {
            _playerState = 'IDLE';
            _loadingItemId = 1;
          } else {
            _playerState = 'PLAYING';
            _loadingItemId = 0;
          }
          _activeTrackIds = ((body['activeTrackIds'] as List?) ?? const [])
              .whereType<num>()
              .map((e) => e.toInt())
              .toList();
          break;
        case 'QUEUE_LOAD':
          if (simulateUnsolicitedLoadMediaStatus) {
            _mediaSessionId++;
            respReqId = 0;
          }
          final startIdx = (body['startIndex'] as num?)?.toInt() ?? 0;
          final items = (body['items'] as List?) ?? const [];
          for (final raw in items) {
            if (raw is Map && raw.containsKey('itemId')) {
              sawQueueItemId = true;
              send(msg.destinationId, msg.namespace, {
                'type': 'INVALID_REQUEST',
                'reason': 'INVALID_PARAMS',
                'requestId': reqId,
              });
              return;
            }
          }
          _queueItemIds.clear();
          queueItemContentById.clear();
          for (final raw in items) {
            final assigned = _nextItemId++;
            _queueItemIds.add(assigned);
            if (raw is Map) {
              final media = raw['media'];
              if (media is Map && media['contentId'] != null) {
                queueItemContentById[assigned] = media['contentId'].toString();
              }
            }
          }
          if (items.isNotEmpty && startIdx < items.length) {
            final item = items[startIdx] as Map;
            _currentItemId = _queueItemIds[startIdx];
            _currentTime = (item['startTime'] as num?)?.toDouble() ?? 0.0;
            _activeTrackIds = ((item['activeTrackIds'] as List?) ?? const [])
                .whereType<num>()
                .map((e) => e.toInt())
                .toList();
          }
          if (simulateCafLoadingStatus) {
            _playerState = 'IDLE';
            _loadingItemId = _currentItemId;
          } else {
            _playerState = 'PLAYING';
            _loadingItemId = 0;
          }
          break;
        case 'QUEUE_INSERT':
          final items = (body['items'] as List?) ?? const [];
          for (final raw in items) {
            if (raw is Map && raw.containsKey('itemId')) {
              sawQueueItemId = true;
              send(msg.destinationId, msg.namespace, {
                'type': 'INVALID_REQUEST',
                'reason': 'INVALID_PARAMS',
                'requestId': reqId,
              });
              return;
            }
          }
          final insertedIds = <int>[];
          for (final raw in items) {
            final assigned = _nextItemId++;
            insertedIds.add(assigned);
            if (raw is Map) {
              final media = raw['media'];
              if (media is Map && media['contentId'] != null) {
                queueItemContentById[assigned] = media['contentId'].toString();
              }
            }
          }
          final insertBefore = (body['insertBefore'] as num?)?.toInt();
          final insertIdx = insertBefore != null
              ? _queueItemIds.indexOf(insertBefore)
              : -1;
          if (insertIdx >= 0) {
            _queueItemIds.insertAll(insertIdx, insertedIds);
          } else {
            _queueItemIds.addAll(insertedIds);
          }
          break;
        case 'QUEUE_UPDATE':
          if (body['currentItemId'] is num) {
            _currentItemId = (body['currentItemId'] as num).toInt();
            _currentTime = 0.0;
          }
          if (body['currentTime'] is num) {
            _currentTime = (body['currentTime'] as num).toDouble();
          }
          break;
        case 'PLAY':
          _playerState = 'PLAYING';
          _loadingItemId = 0;
          break;
        case 'PAUSE':
          _playerState = 'PAUSED';
          break;
        case 'SEEK':
          _currentTime = (body['currentTime'] as num?)?.toDouble() ?? _currentTime;
          break;
        case 'SET_PLAYBACK_RATE':
          _playbackRate = (body['playbackRate'] as num?)?.toDouble() ?? 1.0;
          break;
        case 'EDIT_TRACKS_INFO':
          _activeTrackIds = ((body['activeTrackIds'] as List?) ?? const [])
              .whereType<num>()
              .map((e) => e.toInt())
              .toList();
          break;
        case 'STOP':
          _playerState = 'IDLE';
          _loadingItemId = 0;
          break;
      }

      final entry = <String, dynamic>{
        'mediaSessionId': _mediaSessionId,
        'playerState': _playerState,
        'currentTime': _currentTime,
        'playbackRate': _playbackRate,
        'activeTrackIds': _activeTrackIds,
        'media': {'duration': 9.0},
      };
      if (_playerState == 'IDLE' && _loadingItemId > 0) {
        entry['loadingItemId'] = _loadingItemId;
        entry['extendedStatus'] = {'playerState': 'LOADING'};
      } else {
        entry['currentItemId'] = _currentItemId;
      }

      send(msg.destinationId, msg.namespace, {
        'type': 'MEDIA_STATUS',
        'requestId': respReqId,
        'status': [entry],
      });
    }
  }

  Future<void> close() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await server.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Uint8List _encodeDnsName(String name) {
  final out = BytesBuilder(copy: false);
  for (final label in name.split('.')) {
    if (label.isEmpty) continue;
    final bytes = utf8.encode(label);
    out.addByte(bytes.length);
    out.add(bytes);
  }
  out.addByte(0);
  return out.toBytes();
}

Uint8List _buildDnsPacket({
  List<(String, int, Uint8List)> answers = const [],
  List<(String, int, Uint8List)> additionals = const [],
}) {
  final out = BytesBuilder(copy: false);
  out.add([
    0, 0,
    0x84, 0x00,
    0, 0,
    0, answers.length,
    0, 0,
    0, additionals.length,
  ]);
  void writeRR((String, int, Uint8List) rr) {
    out.add(_encodeDnsName(rr.$1));
    final type = rr.$2;
    final rdata = rr.$3;
    out.add([
      (type >> 8) & 0xFF, type & 0xFF,
      0x00, 0x01,
      0, 0, 0, 120,
      (rdata.length >> 8) & 0xFF, rdata.length & 0xFF,
    ]);
    out.add(rdata);
  }

  for (final rr in answers) {
    writeRR(rr);
  }
  for (final rr in additionals) {
    writeRR(rr);
  }
  return out.toBytes();
}

Uint8List _txtRdata(List<String> entries) {
  final out = BytesBuilder(copy: false);
  for (final e in entries) {
    final b = utf8.encode(e);
    out.addByte(b.length);
    out.add(b);
  }
  return out.toBytes();
}

Uint8List _srvRdata(int port, String target) {
  final out = BytesBuilder(copy: false);
  out.add([0, 0, 0, 0, (port >> 8) & 0xFF, port & 0xFF]);
  out.add(_encodeDnsName(target));
  return out.toBytes();
}

void main() {
  group('cast_wire_codec', () {
    test('round-trips frames across split chunks, enforces 64KB bound, and skips unknown fixed fields', () {
      final orig = CastWireMessage(
        sourceId: 'sender-shelfd-app',
        destinationId: 'receiver-0',
        namespace: 'urn:x-cast:com.google.cast.heartbeat',
        payloadUtf8: '{"type":"PING"}',
      );
      final frame = encodeCastFrame(orig);

      // Feed byte-by-byte to verify chunk reassembly.
      final reader = CastFrameChunkReader();
      final decoded = <CastWireMessage>[];
      for (var i = 0; i < frame.length; i++) {
        decoded.addAll(reader.addChunk(Uint8List.sublistView(frame, i, i + 1)));
      }
      expect(decoded, hasLength(1));
      expect(decoded.first.sourceId, orig.sourceId);
      expect(decoded.first.destinationId, orig.destinationId);
      expect(decoded.first.namespace, orig.namespace);
      expect(decoded.first.payloadUtf8, orig.payloadUtf8);

      // Oversized packet throws.
      expect(
        () => encodeCastMessage(
          CastWireMessage(
            sourceId: 'sender',
            destinationId: 'receiver-0',
            namespace: 'ns',
            payloadUtf8: 'x' * (castMaxPacketSize + 5),
          ),
        ),
        throwsFormatException,
      );

      // Unknown wire type 1 (64-bit) and 5 (32-bit) are skipped safely.
      final raw = encodeCastMessage(orig);
      final extended = BytesBuilder(copy: false)
        ..add(raw)
        ..addByte((10 << 3) | 1)
        ..add([1, 2, 3, 4, 5, 6, 7, 8])
        ..addByte((11 << 3) | 5)
        ..add([9, 10, 11, 12]);
      final skipped = decodeCastMessage(extended.toBytes());
      expect(skipped.payloadUtf8, orig.payloadUtf8);
    });
  });

  group('cast_mdns_codec', () {
    test('accumulates multi-packet records, falls back to sender IP, prefers routable IPv4, and parses capabilities', () {
      final acc = CastMdnsAccumulator();
      const svc = 'LivingRoom._googlecast._tcp.local';
      const host = 'livingroom.local';

      final pkt1 = _buildDnsPacket(
        answers: [
          ('_googlecast._tcp.local', 12, _encodeDnsName(svc)),
          (svc, 33, _srvRdata(8009, host)),
          (svc, 16, _txtRdata(['id=tv-1', 'fn=Living Room TV'])),
        ],
      );
      final followUps = acc.ingestPacket(pkt1, senderIp: '192.168.1.42');
      expect(followUps, isNotEmpty);

      // Sender IP fallback works before any A record arrives.
      var devs = acc.buildDevices();
      expect(devs, hasLength(1));
      expect(devs.first.host, '192.168.1.42');
      expect(devs.first.isLocal, isTrue);

      // Link-local A record + remaining TXT fields.
      final pkt2 = _buildDnsPacket(
        answers: [
          (svc, 16, _txtRdata(['md=Google TV', 'ca=196613'])),
        ],
        additionals: [
          (host, 1, Uint8List.fromList([169, 254, 1, 2])),
        ],
      );
      acc.ingestPacket(pkt2, senderIp: '192.168.1.42');

      // Routable IPv4 overrides 169.254.1.2.
      final pkt3 = _buildDnsPacket(
        answers: [
          (host, 1, Uint8List.fromList([192, 168, 1, 55])),
        ],
      );
      acc.ingestPacket(pkt3, senderIp: '192.168.1.55');

      devs = acc.buildDevices();
      expect(devs, hasLength(1));
      expect(devs.first.id, 'tv-1');
      expect(devs.first.name, 'Living Room TV');
      expect(devs.first.model, 'Google TV');
      expect(devs.first.host, '192.168.1.55');
      expect(devs.first.hasVideo, isTrue);
      expect(devs.first.hasAudio, isTrue);

      // Capabilities parsing: audio-only, default, TV.
      expect(parseCastCapabilities('4'), (false, true));
      expect(parseCastCapabilities(''), (false, true));
      expect(parseCastCapabilities('196613'), (true, true));

      // Compression pointer loop must not hang.
      final loopPkt = Uint8List.fromList([
        0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0,
        0xC0, 0x0C, // self-pointer at offset 12
        0, 1, 0, 1, 0, 0, 0, 120, 0, 4, 1, 2, 3, 4,
      ]);
      expect(() => CastMdnsAccumulator().ingestPacket(loopPkt), returnsNormally);
    });
  });

  group('IoLocalCastTransport + CastNotifier loopback TLS', () {
    test('discovers and casts multi-track read-along when server returns no devices or session', () async {
      final receiver = await _LoopbackCastReceiver.start();
      addTearDown(receiver.close);

      SharedPreferences.setMockInitialValues({
        'shelfd_server_url': 'https://shelfd.thebenforce.com',
        'shelfd_auth_token': 'user-auth-tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = AppStorage(prefs, vault: InMemorySecureTokenVault());
      await storage.hydrateSecrets();

      final mintedTtls = <int?>[];
      final progressPosts = <Map<String, dynamic>>[];

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/cast/devices') {
          return http.Response(jsonEncode({'devices': []}), 200);
        }
        if (req.url.path == '/api/v1/cast/session') {
          return http.Response(jsonEncode({'session': null}), 200);
        }
        if (req.url.path == '/api/v1/books/book-ra-1/media-token') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          mintedTtls.add((body['ttl_seconds'] as num?)?.toInt());
          return http.Response(
            jsonEncode({
              'token': 'cast-jwt-123',
              'expires_at': DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 12))
                  .toIso8601String(),
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/books/book-ra-1/readalong') {
          return http.Response(
            jsonEncode({
              'book_id': 'book-ra-1',
              'has_readalong': true,
              'audio_tracks': [
                {
                  'audio_src': 'OEBPS/audio/ch1.mp3',
                  'stream_url': '/api/v1/books/book-ra-1/assets/OEBPS/audio/ch1.mp3',
                  'global_begin': 0.0,
                  'global_end': 4.0,
                  'duration_seconds': 4.0,
                },
                {
                  'audio_src': 'OEBPS/audio/ch2.mp3',
                  'stream_url': '/api/v1/books/book-ra-1/assets/OEBPS/audio/ch2.mp3',
                  'global_begin': 4.0,
                  'global_end': 9.0,
                  'duration_seconds': 5.0,
                },
              ],
              'segments': [],
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/audiobooks/book-ra-1/progress' &&
            req.method == 'POST') {
          progressPosts.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'book_id': 'book-ra-1',
              'position_seconds': 6.0,
              'speed': 1.5,
              'is_completed': false,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final httpClient = ShelfdHttpClient(
        baseUrl: 'https://shelfd.thebenforce.com',
        token: 'user-auth-tok',
        client: mockClient,
      );
      final localDevice = CastDevice(
        id: 'tv-local-1',
        name: 'Living Room TV',
        model: 'Google TV',
        host: '127.0.0.1',
        port: receiver.port,
        hasVideo: true,
        isLocal: true,
      );

      final container = ProviderContainer(
        overrides: [
          appStorageProvider.overrideWithValue(storage),
          httpClientFactoryProvider.overrideWithValue(
            ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
              baseUrl: baseUrl,
              token: token,
              client: mockClient,
              onUnauthorized: onUnauthorized,
            ),
          ),
          shelfdHttpClientProvider.overrideWithValue(httpClient),
          audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
          localCastTransportProvider.overrideWith(
            (ref) {
              final transport = IoLocalCastTransport(
                () => ref.read(castMediaBackendProvider),
                isAndroidOverride: false,
                udpDiscovererOverride: (_) async => [localDevice],
                pollInterval: const Duration(seconds: 60),
              );
              ref.onDispose(() => unawaited(transport.dispose()));
              return transport;
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      // Mount castControllerProvider and verify local device appears despite empty server list.
      final castNotifier = container.read(castControllerProvider.notifier);
      await castNotifier.refreshDevices(refresh: true);
      final discovered = container.read(castControllerProvider).devices;
      expect(discovered, hasLength(1));
      expect(discovered.first.id, 'tv-local-1');
      expect(discovered.first.isLocal, isTrue);

      // Load a read-along book and connect locally.
      final audioNotifier = container.read(playbackControllerProvider.notifier);
      const book = Book(
        id: 'book-ra-1',
        title: 'The Good, the Bad, and the Spooky',
        coverUrl: 'https://shelfd.thebenforce.com/api/v1/books/book-ra-1/cover',
        hasReadalong: true,
        durationSeconds: 9.0,
      );
      await audioNotifier.loadBook(book, initialPosition: 1.5, autoPlay: false);
      audioNotifier.setPlaybackMode(AudioPlaybackMode.readalong);

      await castNotifier.connectToDevice(discovered.first);
      expect(container.read(castControllerProvider).errorMessage, isNull);
      expect(container.read(castControllerProvider).isConnected, isTrue);
      expect(mintedTtls, contains(43200));

      final queueLoad = receiver.received.firstWhere(
        (m) => (m['body'] as Map)['type'] == 'QUEUE_LOAD',
      );
      final items = (queueLoad['body'] as Map)['items'] as List;
      expect(items, hasLength(2));
      final firstMedia = (items.first as Map)['media'] as Map;
      expect(
        firstMedia['contentId'].toString(),
        contains('https://shelfd.thebenforce.com/api/v1/books/book-ra-1/assets/OEBPS/audio/ch1.mp3?token=cast-jwt-123'),
      );
      final firstTrack = ((firstMedia['tracks'] as List).first as Map);
      expect(
        firstTrack['trackContentId'].toString(),
        contains('readalong.vtt?track=OEBPS%2Faudio%2Fch1.mp3&token=cast-jwt-123'),
      );
      final firstImage = (((firstMedia['metadata'] as Map)['images'] as List).first as Map);
      expect(
        firstImage['url'].toString(),
        'https://shelfd.thebenforce.com/api/v1/books/book-ra-1/cover?token=cast-jwt-123',
      );

      // 5s reconcile timer polling server's {"session": null} must NOT drop local Cast session.
      await castNotifier.refreshSession();
      expect(container.read(castControllerProvider).isConnected, isTrue);
      expect(container.read(playbackControllerProvider).isCasting, isTrue);

      // Exercise controls routed through CastControlBackend -> DartCastV2Client.
      await castNotifier.setCastVolume(0.4);
      expect(container.read(castControllerProvider).session?.volume, closeTo(0.4, 0.01));

      await castNotifier.setCaptionsEnabled(false);
      expect(container.read(castControllerProvider).session?.captionsEnabled, isFalse);

      await audioNotifier.seek(const Duration(seconds: 6));
      await audioNotifier.setSpeed(1.5);
      await audioNotifier.pause();

      expect(
        receiver.received.any((m) =>
            (m['body'] as Map)['type'] == 'QUEUE_UPDATE' &&
            (m['body'] as Map)['currentItemId'] == 2 &&
            ((m['body'] as Map)['currentTime'] as num).toDouble() == 2.0),
        isTrue,
      );
      expect(
        receiver.received.any((m) => (m['body'] as Map)['type'] == 'PAUSE'),
        isTrue,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(progressPosts, isNotEmpty);

      // Disconnect hands back to local paused state at Cast playhead.
      await castNotifier.disconnectToLocal();
      expect(container.read(castControllerProvider).isConnected, isFalse);
      expect(container.read(playbackControllerProvider).isCasting, isFalse);
      expect(container.read(playbackClockProvider).value.inMilliseconds, greaterThanOrEqualTo(5900));
      expect(
        receiver.received.any((m) => (m['body'] as Map)['type'] == 'STOP'),
        isTrue,
      );
    });

    test('casts single-stream audiobook without tracks when hasReadalong is false', () async {
      final receiver = await _LoopbackCastReceiver.start();
      addTearDown(receiver.close);

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/books/book-audio-1/media-token') {
          return http.Response(
            jsonEncode({'token': 'audio-jwt', 'expires_at': DateTime.now().toUtc().add(const Duration(hours: 12)).toIso8601String()}),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      final httpClient = ShelfdHttpClient(
        baseUrl: 'https://shelfd.thebenforce.com',
        token: 'user-auth-tok',
        client: mockClient,
      );
      final transport = IoLocalCastTransport(
        () => _TestCastMediaBackend(httpClient),
        isAndroidOverride: false,
        pollInterval: const Duration(seconds: 60),
      );
      addTearDown(transport.dispose);

      await transport.startSession(
        device: CastDevice(
          id: 'tv-2',
          name: 'Living Room TV',
          host: '127.0.0.1',
          port: receiver.port,
          hasVideo: true,
          isLocal: true,
        ),
        book: const Book(
          id: 'book-audio-1',
          title: 'Dune',
          filePath: 'Frank Herbert/Dune/Dune.m4b',
          hasReadalong: false,
          durationSeconds: 300,
        ),
        positionSeconds: 12.0,
        captionsEnabled: true,
      );

      final load = receiver.received.firstWhere((m) => (m['body'] as Map)['type'] == 'LOAD');
      final media = (load['body'] as Map)['media'] as Map;
      expect(
        media['contentId'],
        'https://shelfd.thebenforce.com/api/v1/audiobooks/book-audio-1/stream?token=audio-jwt',
      );
      expect(media['contentType'], 'audio/mp4');
      expect(media.containsKey('tracks'), isFalse);
    });

    test('launches custom receiver on video TV with customData.shelfd, keeps CC1AD845 on speaker, preserves appId, and handles LAUNCH_ERROR', () async {
      final receiver = await _LoopbackCastReceiver.start();
      addTearDown(receiver.close);

      SharedPreferences.setMockInitialValues({
        'shelfd_server_url': 'https://shelfd.thebenforce.com',
        'shelfd_auth_token': 'user-auth-tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = AppStorage(prefs, vault: InMemorySecureTokenVault());
      await storage.hydrateSecrets();

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/cast/config') {
          return http.Response(
            jsonEncode({
              'receiver_app_id': 'A1B2C3D4',
              'env_receiver_app_id': '',
              'effective_app_id': 'A1B2C3D4',
              'default_app_id': 'CC1AD845',
              'custom_receiver_configured': true,
              'receiver_url': 'https://shelfd.thebenforce.com/cast/receiver',
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/cast/devices') {
          return http.Response(jsonEncode({'devices': []}), 200);
        }
        if (req.url.path == '/api/v1/cast/session') {
          return http.Response(jsonEncode({'session': null}), 200);
        }
        if (req.url.path == '/api/v1/books/book-tv-1/media-token') {
          return http.Response(
            jsonEncode({
              'token': 'tv-cast-jwt',
              'expires_at': DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 12))
                  .toIso8601String(),
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/books/book-tv-1/readalong') {
          return http.Response(
            jsonEncode({
              'book_id': 'book-tv-1',
              'has_readalong': true,
              'audio_tracks': [
                {
                  'audio_src': 'OEBPS/audio/ch1.mp3',
                  'stream_url': '/api/v1/books/book-tv-1/assets/OEBPS/audio/ch1.mp3',
                  'global_begin': 0.0,
                  'global_end': 4.0,
                  'duration_seconds': 4.0,
                },
                {
                  'audio_src': 'OEBPS/audio/ch2.mp3',
                  'stream_url': '/api/v1/books/book-tv-1/assets/OEBPS/audio/ch2.mp3',
                  'global_begin': 4.0,
                  'global_end': 9.0,
                  'duration_seconds': 5.0,
                },
              ],
              'segments': [],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final httpClient = ShelfdHttpClient(
        baseUrl: 'https://shelfd.thebenforce.com',
        token: 'user-auth-tok',
        client: mockClient,
      );
      final tvDevice = CastDevice(
        id: 'tv-custom-1',
        name: 'Living Room TV',
        host: '127.0.0.1',
        port: receiver.port,
        hasVideo: true,
        isLocal: true,
      );
      final speakerDevice = CastDevice(
        id: 'spk-audio-1',
        name: 'Kitchen Speaker',
        host: '127.0.0.1',
        port: receiver.port,
        hasVideo: false,
        isLocal: true,
      );

      final container = ProviderContainer(
        overrides: [
          appStorageProvider.overrideWithValue(storage),
          httpClientFactoryProvider.overrideWithValue(
            ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
              baseUrl: baseUrl,
              token: token,
              client: mockClient,
              onUnauthorized: onUnauthorized,
            ),
          ),
          shelfdHttpClientProvider.overrideWithValue(httpClient),
          audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
          localCastTransportProvider.overrideWith(
            (ref) {
              final transport = IoLocalCastTransport(
                () => ref.read(castMediaBackendProvider),
                isAndroidOverride: false,
                udpDiscovererOverride: (_) async => [tvDevice, speakerDevice],
                pollInterval: const Duration(seconds: 60),
              );
              ref.onDispose(() => unawaited(transport.dispose()));
              return transport;
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      final castNotifier = container.read(castControllerProvider.notifier);
      await castNotifier.refreshCastConfig();
      expect(container.read(castControllerProvider).receiverConfig?.effectiveAppId, 'A1B2C3D4');

      final audioNotifier = container.read(playbackControllerProvider.notifier);
      const book = Book(
        id: 'book-tv-1',
        title: 'Picture Book',
        hasReadalong: true,
        durationSeconds: 9.0,
      );
      await audioNotifier.loadBook(book, initialPosition: 0.0, autoPlay: false);
      audioNotifier.setPlaybackMode(AudioPlaybackMode.readalong);

      // Video TV launches custom app ID, defaults WebVTT captions off, and attaches customData.shelfd.
      await castNotifier.connectToDevice(tvDevice);
      expect(container.read(castControllerProvider).errorMessage, isNull);
      expect(container.read(castControllerProvider).session?.appId, 'A1B2C3D4');
      expect(container.read(castControllerProvider).session?.captionsEnabled, isFalse);

      final tvLaunch = receiver.received.lastWhere((m) => (m['body'] as Map)['type'] == 'LAUNCH');
      expect((tvLaunch['body'] as Map)['appId'], 'A1B2C3D4');

      final queueLoad = receiver.received.lastWhere((m) => (m['body'] as Map)['type'] == 'QUEUE_LOAD');
      final firstItemMedia = (((queueLoad['body'] as Map)['items'] as List).first as Map)['media'] as Map;
      final shelfdCustom = ((firstItemMedia['customData'] as Map)['shelfd'] as Map);
      expect(shelfdCustom['bookId'], 'book-tv-1');
      expect(shelfdCustom['apiBase'], 'https://shelfd.thebenforce.com');
      expect(shelfdCustom['token'], 'tv-cast-jwt');
      expect(shelfdCustom['trackGlobalBegin'], 0.0);
      expect(shelfdCustom['trackGlobalEnd'], 4.0);

      // appId persists across volume, seek, and pause updates.
      await castNotifier.setCastVolume(0.5);
      expect(container.read(castControllerProvider).session?.appId, 'A1B2C3D4');
      await audioNotifier.seek(const Duration(seconds: 5));
      expect(container.read(castControllerProvider).session?.appId, 'A1B2C3D4');
      await audioNotifier.pause();
      expect(container.read(castControllerProvider).session?.appId, 'A1B2C3D4');

      // Audio-only speaker launches CC1AD845.
      await castNotifier.connectToDevice(speakerDevice);
      expect(container.read(castControllerProvider).session?.appId, 'CC1AD845');
      final spkLaunch = receiver.received.lastWhere((m) => (m['body'] as Map)['type'] == 'LAUNCH');
      expect((spkLaunch['body'] as Map)['appId'], 'CC1AD845');

      // LAUNCH_ERROR (NOT_FOUND) fails fast without hanging.
      receiver.rejectAppId = 'BADAPP01';
      final transport = container.read(localCastTransportProvider);
      await expectLater(
        transport.startSession(
          device: tvDevice,
          book: book,
          receiverAppId: 'BADAPP01',
        ),
        throwsA(predicate((e) => e.toString().contains('NOT_FOUND'))),
      );
    });

    test('retries cold-launch media probes, omits itemId on QUEUE_LOAD, and preserves session on CAF IDLE+LOADING', () async {
      final receiver = await _LoopbackCastReceiver.start();
      addTearDown(receiver.close);
      receiver.coldLaunchMediaDrops = 2;
      receiver.simulateCafLoadingStatus = true;

      SharedPreferences.setMockInitialValues({
        'shelfd_server_url': 'https://shelfd.thebenforce.com',
        'shelfd_auth_token': 'user-auth-tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = AppStorage(prefs, vault: InMemorySecureTokenVault());
      await storage.hydrateSecrets();

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/cast/config') {
          return http.Response(
            jsonEncode({
              'receiver_app_id': '3400ADE1',
              'env_receiver_app_id': '',
              'effective_app_id': '3400ADE1',
              'default_app_id': 'CC1AD845',
              'custom_receiver_configured': true,
              'receiver_url': 'https://shelfd.thebenforce.com/cast/receiver',
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/cast/devices') {
          return http.Response(jsonEncode({'devices': []}), 200);
        }
        if (req.url.path == '/api/v1/cast/session') {
          return http.Response(jsonEncode({'session': null}), 200);
        }
        if (req.url.path == '/api/v1/books/book-tv-2/media-token') {
          return http.Response(
            jsonEncode({
              'token': 'tv-cast-jwt-2',
              'expires_at': DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 12))
                  .toIso8601String(),
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/books/book-tv-2/readalong') {
          return http.Response(
            jsonEncode({
              'book_id': 'book-tv-2',
              'has_readalong': true,
              'audio_tracks': [
                {
                  'audio_src': 'OEBPS/audio/ch1.mp3',
                  'stream_url': '/api/v1/books/book-tv-2/assets/OEBPS/audio/ch1.mp3',
                  'global_begin': 0.0,
                  'global_end': 4.0,
                  'duration_seconds': 4.0,
                },
                {
                  'audio_src': 'OEBPS/audio/ch2.mp3',
                  'stream_url': '/api/v1/books/book-tv-2/assets/OEBPS/audio/ch2.mp3',
                  'global_begin': 4.0,
                  'global_end': 9.0,
                  'duration_seconds': 5.0,
                },
              ],
              'segments': [],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final httpClient = ShelfdHttpClient(
        baseUrl: 'https://shelfd.thebenforce.com',
        token: 'user-auth-tok',
        client: mockClient,
      );
      final tvDevice = CastDevice(
        id: 'tv-custom-2',
        name: 'Living Room TV',
        host: '127.0.0.1',
        port: receiver.port,
        hasVideo: true,
        isLocal: true,
      );

      final container = ProviderContainer(
        overrides: [
          appStorageProvider.overrideWithValue(storage),
          httpClientFactoryProvider.overrideWithValue(
            ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
              baseUrl: baseUrl,
              token: token,
              client: mockClient,
              onUnauthorized: onUnauthorized,
            ),
          ),
          shelfdHttpClientProvider.overrideWithValue(httpClient),
          audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
          localCastTransportProvider.overrideWith(
            (ref) {
              final transport = IoLocalCastTransport(
                () => ref.read(castMediaBackendProvider),
                isAndroidOverride: false,
                udpDiscovererOverride: (_) async => [tvDevice],
                pollInterval: const Duration(seconds: 60),
              );
              ref.onDispose(() => unawaited(transport.dispose()));
              return transport;
            },
          ),
        ],
      );
      addTearDown(container.dispose);

      final castNotifier = container.read(castControllerProvider.notifier);
      await castNotifier.refreshCastConfig();

      final audioNotifier = container.read(playbackControllerProvider.notifier);
      const book = Book(
        id: 'book-tv-2',
        title: 'The Good, the Bad, and the Spooky',
        hasReadalong: true,
        durationSeconds: 9.0,
      );
      await audioNotifier.loadBook(book, initialPosition: 5.5, autoPlay: false);
      audioNotifier.setPlaybackMode(AudioPlaybackMode.readalong);

      await castNotifier.connectToDevice(tvDevice);

      final castState = container.read(castControllerProvider);
      expect(castState.errorMessage, isNull);
      expect(castState.isConnected, isTrue);
      expect(castState.session?.phase, CastSessionPhase.loading);
      expect(castState.session?.positionSeconds, closeTo(5.5, 0.05));

      final mediaStatusProbes = receiver.received.where(
        (m) =>
            m['namespace'] == 'urn:x-cast:com.google.cast.media' &&
            (m['body'] as Map)['type'] == 'GET_STATUS',
      );
      expect(mediaStatusProbes.length, greaterThanOrEqualTo(3));

      final queueLoad = receiver.received.firstWhere(
        (m) => (m['body'] as Map)['type'] == 'QUEUE_LOAD',
      );
      final items = (queueLoad['body'] as Map)['items'] as List;
      expect(items, hasLength(2));
      for (final rawItem in items) {
        expect((rawItem as Map).containsKey('itemId'), isFalse);
      }
    });

    test('DartCastV2Client handles firmware 3.74 LAUNCH_STATUS (broadcast and GET_STATUS-only) and unsolicited load MEDIA_STATUS', () async {
      for (final broadcast in [true, false]) {
        final receiver = await _LoopbackCastReceiver.start()
          ..simulateLaunchStatus = true
          ..broadcastReceiverStatusOnLaunch = broadcast
          ..simulateUnsolicitedLoadMediaStatus = true;
        addTearDown(receiver.close);

        final client = await DartCastV2Client.connect('127.0.0.1', receiver.port);
        addTearDown(client.close);

        final rs = await client.launch(
          '3400ADE1',
          readyTimeout: const Duration(seconds: 5),
        );
        expect(rs.appId, '3400ADE1');
        expect(rs.transportId, 'transport-1');

        final ms = await client.queueLoad(
          const [
            {
              'media': {
                'contentId': 'https://example.com/ch1.mp3',
                'contentType': 'audio/mpeg',
                'streamType': 'BUFFERED',
              },
              'autoplay': true,
            },
          ],
          startIndex: 0,
        );
        expect(ms.mediaSessionId, greaterThan(42));
        expect(ms.playerState, 'PLAYING');
      }
    });

    test('DartCastV2Client fails fast on rejected LAUNCH_STATUS', () async {
      final receiver = await _LoopbackCastReceiver.start()
        ..rejectLaunchStatusReason = 'USER_NOT_ALLOWED';
      addTearDown(receiver.close);

      final client = await DartCastV2Client.connect('127.0.0.1', receiver.port);
      addTearDown(client.close);

      await expectLater(
        client.launch('3400ADE1', readyTimeout: const Duration(seconds: 5)),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('LAUNCH_ERROR (USER_NOT_ALLOWED)'),
          ),
        ),
      );
    });

    test('DartCastV2Client waits for media namespace before CONNECT and sends standard sender-0 payload', () async {
      final receiver = await _LoopbackCastReceiver.start()
        ..delayedMediaNamespacePolls = 3;
      addTearDown(receiver.close);

      final client = await DartCastV2Client.connect('127.0.0.1', receiver.port);
      addTearDown(client.close);

      final rs = await client.launch(
        '3400ADE1',
        readyTimeout: const Duration(seconds: 15),
      );
      expect(rs.transportId, 'transport-1');
      expect(receiver.connectsByDest['transport-1'], 1);

      final connPayload = receiver.lastConnectPayload['transport-1']!;
      expect(connPayload['type'], 'CONNECT');
      expect(connPayload['origin'], isA<Map>());
      expect(connPayload['userAgent'], isNotEmpty);
      expect(connPayload['senderInfo'], isA<Map>());

      final transportConnect = receiver.received.firstWhere(
        (m) =>
            m['namespace'] == 'urn:x-cast:com.google.cast.tp.connection' &&
            m['destination'] == 'transport-1' &&
            (m['body'] as Map)['type'] == 'CONNECT',
      );
      expect(transportConnect['source'], 'sender-0');

      final getStatusCount = receiver.received.where(
        (m) =>
            m['namespace'] == 'urn:x-cast:com.google.cast.receiver' &&
            (m['body'] as Map)['type'] == 'GET_STATUS',
      ).length;
      expect(getStatusCount, greaterThanOrEqualTo(2));
    });

    test('IoLocalCastTransport chunks 40-track and 95-track read-along queues under 64KB and seeks accurately across chunks', () async {
      for (final tc in [
        (tracks: 40, startTrack: 0, startPos: 0.0),
        (tracks: 95, startTrack: 55, startPos: 221.5),
      ]) {
        final receiver = await _LoopbackCastReceiver.start();
        addTearDown(receiver.close);

        SharedPreferences.setMockInitialValues({
          'shelfd_server_url': 'https://shelfd.thebenforce.com',
          'shelfd_auth_token': 'user-auth-tok',
        });
        final prefs = await SharedPreferences.getInstance();
        final storage = AppStorage(prefs, vault: InMemorySecureTokenVault());
      await storage.hydrateSecrets();

        final audioTracks = List.generate(tc.tracks, (i) {
          final numStr = (i + 1).toString().padLeft(3, '0');
          return {
            'audio_src': 'OEBPS/audio/t$numStr.mp3',
            'stream_url': '/api/v1/books/book-big/assets/OEBPS/audio/t$numStr.mp3',
            'global_begin': i * 4.0,
            'global_end': (i + 1) * 4.0,
            'duration_seconds': 4.0,
          };
        });

        final mockClient = MockClient((req) async {
          if (req.url.path == '/api/v1/cast/config') {
            return http.Response(
              jsonEncode({
                'receiver_app_id': '3400ADE1',
                'env_receiver_app_id': '',
                'effective_app_id': '3400ADE1',
                'default_app_id': 'CC1AD845',
                'custom_receiver_configured': true,
                'receiver_url': 'https://shelfd.thebenforce.com/cast/receiver',
              }),
              200,
            );
          }
          if (req.url.path == '/api/v1/cast/devices') {
            return http.Response(jsonEncode({'devices': []}), 200);
          }
          if (req.url.path == '/api/v1/cast/session') {
            return http.Response(jsonEncode({'session': null}), 200);
          }
          if (req.url.path == '/api/v1/books/book-big/media-token') {
            return http.Response(
              jsonEncode({
                'token': 'tv-cast-jwt-big',
                'expires_at': DateTime.now()
                    .toUtc()
                    .add(const Duration(hours: 12))
                    .toIso8601String(),
              }),
              200,
            );
          }
          if (req.url.path == '/api/v1/books/book-big/readalong') {
            return http.Response(
              jsonEncode({
                'book_id': 'book-big',
                'has_readalong': true,
                'audio_tracks': audioTracks,
                'segments': [],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });

        final httpClient = ShelfdHttpClient(
          baseUrl: 'https://shelfd.thebenforce.com',
          token: 'user-auth-tok',
          client: mockClient,
        );
        final tvDevice = CastDevice(
          id: 'tv-big-${tc.tracks}',
          name: 'Living Room TV',
          host: '127.0.0.1',
          port: receiver.port,
          hasVideo: true,
          isLocal: true,
        );

        final container = ProviderContainer(
          overrides: [
            appStorageProvider.overrideWithValue(storage),
            httpClientFactoryProvider.overrideWithValue(
              ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
                baseUrl: baseUrl,
                token: token,
                client: mockClient,
                onUnauthorized: onUnauthorized,
              ),
            ),
            shelfdHttpClientProvider.overrideWithValue(httpClient),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            localCastTransportProvider.overrideWith(
              (ref) {
                final transport = IoLocalCastTransport(
                  () => ref.read(castMediaBackendProvider),
                  isAndroidOverride: false,
                  udpDiscovererOverride: (_) async => [tvDevice],
                  pollInterval: const Duration(seconds: 60),
                );
                ref.onDispose(() => unawaited(transport.dispose()));
                return transport;
              },
            ),
          ],
        );
        addTearDown(container.dispose);

        final castNotifier = container.read(castControllerProvider.notifier);
        await castNotifier.refreshCastConfig();
        final audioNotifier = container.read(playbackControllerProvider.notifier);
        final book = Book(
          id: 'book-big',
          title: 'The Good, the Bad, and the Spooky',
          coverUrl: '/api/v1/books/book-big/cover',
          hasReadalong: true,
          durationSeconds: tc.tracks * 4.0,
        );
        await audioNotifier.loadBook(
          book,
          initialPosition: tc.startPos,
          autoPlay: false,
        );
        audioNotifier.setPlaybackMode(AudioPlaybackMode.readalong);

        await castNotifier.connectToDevice(tvDevice);
        expect(container.read(castControllerProvider).errorMessage, isNull);
        expect(receiver.sawQueueItemId, isFalse);
        expect(receiver.maxPayloadBytes, lessThan(60 * 1024));
        expect(receiver.queueItemIds, hasLength(tc.tracks));

        final expectedStartTrack =
            't${(tc.startTrack + 1).toString().padLeft(3, '0')}.mp3';
        expect(
          receiver.queueItemContentById[receiver.currentItemId],
          contains(expectedStartTrack),
        );

        final allQueuedItems = <Map>[];
        for (final m in receiver.received) {
          final b = m['body'] as Map;
          if (b['type'] == 'QUEUE_LOAD' || b['type'] == 'QUEUE_INSERT') {
            allQueuedItems.addAll((b['items'] as List).cast<Map>());
          }
        }
        final fullItems = allQueuedItems.where((it) {
          final shelfd = ((it['media'] as Map)['customData'] as Map)['shelfd'] as Map;
          return shelfd.containsKey('apiBase');
        }).length;
        expect(fullItems, tc.startTrack == 0 ? 1 : 2);

        if (tc.tracks == 95) {
          final queueInserts = receiver.received.where(
            (m) => (m['body'] as Map)['type'] == 'QUEUE_INSERT',
          );
          expect(queueInserts.length, greaterThanOrEqualTo(2));

          await audioNotifier.seek(const Duration(seconds: 41));
          expect(
            receiver.queueItemContentById[receiver.currentItemId],
            contains('t011.mp3'),
          );

          await audioNotifier.seek(const Duration(seconds: 321));
          expect(
            receiver.queueItemContentById[receiver.currentItemId],
            contains('t081.mp3'),
          );
        }
      }
    });
  });
}
