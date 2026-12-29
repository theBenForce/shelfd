import '../../data/models/book.dart';
import '../../data/models/cast_models.dart';
import '../../data/repositories/audio_repository.dart';
import '../../data/services/api_service.dart';
import 'local_cast_transport_base.dart';

class WebLocalCastTransport implements LocalCastTransport {
  @override
  bool get isSupported => false;

  @override
  bool get hasActiveSession => false;

  @override
  CastSessionSnapshot? get currentSession => null;

  @override
  Stream<CastSessionSnapshot> get sessionStream => const Stream.empty();

  @override
  Future<List<CastDevice>> discoverDevices({
    Duration timeout = const Duration(milliseconds: 1800),
  }) async {
    return const [];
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
  }) {
    throw UnsupportedError('Direct LAN CastV2 is not supported on web.');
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
    return null;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

LocalCastTransport createLocalCastTransport(
  ApiService Function() getApi,
  AudioRepository Function() getAudioRepo,
) {
  return WebLocalCastTransport();
}
