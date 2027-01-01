import '../../domain/auth_session.dart';
import '../../domain/book.dart';
import '../../domain/cast.dart';
import '../../domain/reader.dart';

abstract class CastControlBackend {
  Future<CastSessionSnapshot?> control({
    required String action,
    double? positionSeconds,
    double? speed,
    double? volume,
    bool? muted,
    bool? captionsEnabled,
  });

  Future<void> stop();
}

/// Minimal backend contract required by direct LAN CastV2 playback.
abstract class CastMediaBackend {
  String get baseUrl;

  Future<MediaToken> mintBookMediaToken(
    String bookId, {
    int ttlSeconds = 3600,
  });

  Future<ReadalongManifest?> getBookReadalong(String bookId);

  String resolveMediaStreamUrl(String streamUrl);

  Future<void> saveAudiobookProgress(
    String bookId, {
    required double positionSeconds,
    required double speed,
    required bool isCompleted,
  });
}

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
