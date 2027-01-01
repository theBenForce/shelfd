import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/http/shelfd_http_client.dart';
import 'package:shelf/data/storage/app_storage.dart';
import 'package:shelf/domain/book.dart';
import 'package:shelf/domain/playback.dart';
import 'package:shelf/platform/audio/audio_engine.dart';
import 'package:shelf/state/playback_controller.dart';
import 'package:shelf/state/session_controller.dart';

void main() {
  test('rewinds at end, preserves fileId & audioTracks across Cast handoff, and restores sleep volume', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    await vault.write('shelfd_auth_token', 'tok-1');
    final storage = AppStorage(prefs, vault: vault);
    await storage.hydrateSecrets();

    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/audiobooks/b-ra/chapters') {
        return http.Response(jsonEncode({'chapters': []}), 200);
      }
      if (req.url.path == '/api/v1/books/b-ra/readalong') {
        return http.Response(
          jsonEncode({
            'book_id': 'b-ra',
            'has_readalong': true,
            'duration_seconds': 20.0,
            'audio_tracks': [
              {
                'audio_src': 'a.mp3',
                'stream_url': '/api/v1/books/b-ra/assets/a.mp3',
                'global_begin': 0.0,
                'global_end': 10.0,
              },
              {
                'audio_src': 'b.mp3',
                'stream_url': '/api/v1/books/b-ra/assets/b.mp3',
                'global_begin': 10.0,
                'global_end': 20.0,
              },
            ],
            'segments': [],
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final localEngine = SimulatedAudioPlayerEngine();
    final castEngine = SimulatedAudioPlayerEngine();
    addTearDown(castEngine.dispose);

    final container = ProviderContainer(
      overrides: [
        appStorageProvider.overrideWithValue(storage),
        audioPlayerEngineProvider.overrideWithValue(localEngine),
        httpClientFactoryProvider.overrideWithValue(
          ({required baseUrl, token, onUnauthorized}) => ShelfdHttpClient(
            baseUrl: baseUrl,
            token: token,
            client: mock,
            onUnauthorized: onUnauthorized,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    final controller = container.read(playbackControllerProvider.notifier);
    const book = Book(
      id: 'b-ra',
      title: 'Readalong Test',
      hasReadalong: true,
      durationSeconds: 20.0,
    );

    await controller.openOrSyncBook(
      book,
      fileId: 'file-77',
      initialPosition: 19.8,
      autoPlay: false,
    );

    // Opening near end must rewind to 0:00.
    expect(container.read(playbackClockProvider).value, Duration.zero);
    expect(localEngine.lastPlaylist, hasLength(2));

    // Attach Cast engine then hand back to local preserving fileId & audioTracks.
    await controller.attachCastEngine(
      castEngine,
      deviceName: 'Living Room TV',
      initialPosition: const Duration(seconds: 12),
      speed: 1.25,
      initialStatus: AudioPlaybackStatus.playing,
    );
    expect(container.read(playbackControllerProvider).isCasting, isTrue);

    await controller.detachCastEngine(
      handoffPosition: const Duration(seconds: 13),
      speed: 1.25,
    );
    final handed = container.read(playbackControllerProvider);
    expect(handed.isCasting, isFalse);
    expect(handed.fileId, 'file-77');
    expect(handed.audioTracks, hasLength(2));
    expect(handed.status, AudioPlaybackStatus.paused);
    expect(localEngine.lastPlaylist, hasLength(2));
    expect(container.read(playbackClockProvider).value, const Duration(seconds: 13));

    // Sleep timer captures preFadeVolume and restores it on cancel.
    await controller.setVolume(0.7);
    controller.setSleepTimer(SleepTimerOption.min5);
    expect(container.read(playbackControllerProvider).sleepTimer.preFadeVolume, closeTo(0.7, 0.001));
    controller.setSleepTimer(SleepTimerOption.none);
    expect(container.read(playbackControllerProvider).volume, closeTo(0.7, 0.001));
  });
}
