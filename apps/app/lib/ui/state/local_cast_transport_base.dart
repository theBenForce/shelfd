import '../../data/models/book.dart';
import '../../data/models/cast_models.dart';
import 'cast_audio_player_engine.dart';

/// Platform abstraction for LAN Chromecast discovery and direct CastV2 control.
abstract class LocalCastTransport implements CastControlBackend {
  bool get isSupported;

  bool get hasActiveSession;

  CastSessionSnapshot? get currentSession;

  Stream<CastSessionSnapshot> get sessionStream;

  Future<List<CastDevice>> discoverDevices({
    Duration timeout = const Duration(milliseconds: 1800),
  });

  Future<CastSessionSnapshot> startSession({
    required CastDevice device,
    required Book book,
    String? fileId,
    double positionSeconds = 0.0,
    double speed = 1.0,
    bool captionsEnabled = false,
    bool hasReadalong = false,
    String? receiverAppId,
  });

  Future<void> dispose();
}
