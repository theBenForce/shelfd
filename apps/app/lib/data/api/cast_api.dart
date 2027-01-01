import '../../domain/cast.dart';
import '../http/shelfd_http_client.dart';

class CastApi {
  final ShelfdHttpClient _http;

  const CastApi(this._http);

  Future<CastReceiverConfig> getConfig() async {
    final res = await _http.get('/api/v1/cast/config');
    return CastReceiverConfig.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load Cast config.'),
    );
  }

  Future<CastReceiverConfig> updateConfig(String receiverAppId) async {
    final res = await _http.putJson(
      '/api/v1/cast/config',
      body: {'receiver_app_id': receiverAppId.trim()},
    );
    return CastReceiverConfig.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to update Cast config.'),
    );
  }

  Future<List<CastDevice>> listDevices({bool refresh = false}) async {
    final res = await _http.get(
      '/api/v1/cast/devices',
      query: refresh ? const {'refresh': 'true'} : null,
    );
    final items = _http.decodeJsonList(res, listKey: 'devices');
    return items
        .whereType<Map>()
        .map((e) => CastDevice.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<CastSessionSnapshot?> getSession() async {
    final res = await _http.get('/api/v1/cast/session');
    if (res.statusCode == 404) return null;
    final json = _http.decodeJsonMap(res, fallback: 'Failed to load Cast session.');
    final session = json['session'];
    if (session is Map) {
      return CastSessionSnapshot.fromJson(Map<String, dynamic>.from(session));
    }
    return null;
  }

  Future<CastSessionSnapshot> startSession({
    required String deviceId,
    required String bookId,
    String? fileId,
    double positionSeconds = 0.0,
    double speed = 1.0,
    bool captionsEnabled = false,
  }) async {
    final res = await _http.postJson(
      '/api/v1/cast/session',
      body: {
        'device_id': deviceId,
        'book_id': bookId,
        if (fileId != null && fileId.isNotEmpty) 'file_id': fileId,
        'position_seconds': positionSeconds,
        'speed': speed,
        'captions_enabled': captionsEnabled,
      },
      timeout: const Duration(seconds: 30),
    );
    final json = _http.decodeJsonMap(res, fallback: 'Failed to start Cast session.');
    final session = json['session'] is Map
        ? Map<String, dynamic>.from(json['session'] as Map)
        : json;
    return CastSessionSnapshot.fromJson(session);
  }

  Future<CastSessionSnapshot?> controlSession({
    required String action,
    double? positionSeconds,
    double? speed,
    double? volume,
    bool? muted,
    bool? captionsEnabled,
  }) async {
    final res = await _http.postJson(
      '/api/v1/cast/session/control',
      body: {
        'action': action,
        'position_seconds': ?positionSeconds,
        'speed': ?speed,
        'volume': ?volume,
        'muted': ?muted,
        'captions_enabled': ?captionsEnabled,
      },
    );
    final json = _http.decodeJsonMap(res, fallback: 'Cast command failed.');
    final session = json['session'];
    if (session is Map) {
      return CastSessionSnapshot.fromJson(Map<String, dynamic>.from(session));
    }
    return null;
  }

  Future<void> stopSession() async {
    final res = await _http.delete('/api/v1/cast/session');
    _http.throwIfError(res, fallback: 'Failed to stop Cast session.');
  }
}
