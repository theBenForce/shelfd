import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/models/book.dart';
import 'package:shelf/data/models/cast_models.dart';
import 'package:shelf/data/services/api_service.dart';
import 'package:shelf/data/services/storage_service.dart';
import 'package:shelf/ui/features/audiobook/widgets/cast_device_sheet.dart';
import 'package:shelf/ui/state/cast_audio_player_engine.dart';
import 'package:shelf/ui/state/providers.dart';

class _FakeCastNotifier extends CastNotifier {
  final CastState _initial;
  CastDevice? lastConnected;
  bool disconnected = false;
  bool? lastCaptions;
  double? lastVolume;

  _FakeCastNotifier(this._initial);

  @override
  CastState build() => _initial;

  @override
  Future<void> refreshDevices({bool refresh = true}) async {}

  @override
  Future<void> connectToDevice(CastDevice device, {bool? captionsEnabled}) async {
    lastConnected = device;
  }

  @override
  Future<void> disconnectToLocal() async {
    disconnected = true;
  }

  @override
  Future<void> setCaptionsEnabled(bool enabled) async {
    lastCaptions = enabled;
  }

  @override
  Future<void> setCastVolume(double volume) async {
    lastVolume = volume;
  }
}

void main() {
  testWidgets('CastDeviceSheet renders devices, captions toggle for video TV, volume slider, and Stop Casting without overflow', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((_) async => http.Response(jsonEncode({'devices': []}), 200)),
    );

    const tv = CastDevice(
      id: 'tv-1',
      name: 'Living Room TV With A Very Long Name For Ahem Overflow Test',
      model: 'Chromecast Ultra',
      host: '192.168.1.40',
      hasVideo: true,
    );
    const speaker = CastDevice(
      id: 'spk-1',
      name: 'Bedroom Speaker',
      model: 'Nest Audio',
      host: '192.168.1.41',
      hasVideo: false,
    );

    final fakeNotifier = _FakeCastNotifier(
      const CastState(
        devices: [tv, speaker],
        session: CastSessionSnapshot(
          sessionId: 'sess-1',
          userId: 'u1',
          device: tv,
          bookId: 'b1',
          phase: CastSessionPhase.playing,
          positionSeconds: 12,
          durationSeconds: 120,
          volume: 0.6,
          captionsEnabled: true,
        ),
      ),
    );

    final castEngine = CastAudioPlayerEngine(api);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            castAudioEngineProvider.overrideWithValue(castEngine),
            castProvider.overrideWith(() => fakeNotifier),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(id: 'b1', title: 'Peter Rabbit', hasReadalong: true),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cast_sheet_this_device_tile')), findsOneWidget);
      expect(find.byKey(const Key('cast_device_tile_tv-1')), findsOneWidget);
      expect(find.byKey(const Key('cast_device_tile_spk-1')), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_captions_toggle')), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_volume_slider')), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_stop_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('cast_sheet_captions_toggle')));
      await tester.pumpAndSettle();
      expect(fakeNotifier.lastCaptions, isFalse);

      await tester.tap(find.byKey(const Key('cast_sheet_stop_button')));
      await tester.pumpAndSettle();
      expect(fakeNotifier.disconnected, isTrue);
    } finally {
      await castEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet hides TV captions toggle for audio-only speakers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((_) async => http.Response(jsonEncode({'devices': []}), 200)),
    );

    const speaker = CastDevice(
      id: 'spk-1',
      name: 'Bedroom Speaker',
      model: 'Nest Audio',
      host: '192.168.1.41',
      hasVideo: false,
    );

    final fakeNotifier = _FakeCastNotifier(
      const CastState(
        devices: [speaker],
        session: CastSessionSnapshot(
          sessionId: 'sess-2',
          userId: 'u1',
          device: speaker,
          bookId: 'b1',
          phase: CastSessionPhase.playing,
          positionSeconds: 5,
          durationSeconds: 120,
          volume: 0.5,
          captionsEnabled: false,
        ),
      ),
    );

    final castEngine = CastAudioPlayerEngine(api);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            castAudioEngineProvider.overrideWithValue(castEngine),
            castProvider.overrideWith(() => fakeNotifier),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(id: 'b1', title: 'Peter Rabbit', hasReadalong: true),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cast_sheet_captions_toggle')), findsNothing);
      expect(find.byKey(const Key('cast_sheet_volume_slider')), findsOneWidget);
    } finally {
      await castEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet switches book when opening on a different book and stays open on connection error', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/progress')) {
          return http.Response(jsonEncode({'book_id': 'b2', 'position_seconds': 0, 'speed': 1.0}), 200);
        }
        return http.Response(jsonEncode({'devices': []}), 200);
      }),
    );

    const tv = CastDevice(
      id: 'tv-1',
      name: 'Living Room TV',
      model: 'Google TV',
      host: '192.168.1.40',
      hasVideo: true,
      isLocal: true,
    );

    final fakeNotifier = _ErrorOnConnectCastNotifier(
      const CastState(devices: [tv]),
      errorToSet: 'Connection refused',
    );
    final castEngine = CastAudioPlayerEngine(api);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        apiServiceProvider.overrideWithValue(api),
        audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
        castAudioEngineProvider.overrideWithValue(castEngine),
        castProvider.overrideWith(() => fakeNotifier),
      ],
    );
    addTearDown(container.dispose);

    try {
      await container
          .read(audioPlayerProvider.notifier)
          .loadBook(const Book(id: 'b1', title: 'Old Book'), autoPlay: false);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => showCastDeviceSheet(
                    ctx,
                    book: const Book(id: 'b2', title: 'New Book', hasReadalong: true),
                    hasReadalong: true,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('cast_device_tile_tv-1')));
      await tester.pumpAndSettle();

      expect(container.read(audioPlayerProvider).book?.id, 'b2');
      expect(fakeNotifier.lastConnected?.id, 'tv-1');
      // Sheet stays open showing the connection error.
      expect(find.text('Connection refused'), findsOneWidget);
      expect(find.byKey(const Key('cast_device_tile_tv-1')), findsOneWidget);
    } finally {
      await castEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet shows scanning row without overflow at 320x640', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((_) async => http.Response(jsonEncode({'devices': []}), 200)),
    );

    final fakeNotifier = _FakeCastNotifier(
      const CastState(devices: [], isDiscovering: true),
    );
    final castEngine = CastAudioPlayerEngine(api);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            castAudioEngineProvider.overrideWithValue(castEngine),
            castProvider.overrideWith(() => fakeNotifier),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(id: 'b1', title: 'Peter Rabbit', hasReadalong: true),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('cast_sheet_scanning_row')), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await castEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet renders TV pages active banner without overflow at 320x640', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((_) async => http.Response(jsonEncode({'devices': []}), 200)),
    );
    const tv = CastDevice(
      id: 'tv-1',
      name: 'Living Room TV',
      model: 'Google TV',
      host: '192.168.1.40',
      hasVideo: true,
    );

    final activeEngine = CastAudioPlayerEngine(api);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            castAudioEngineProvider.overrideWithValue(activeEngine),
            castProvider.overrideWith(
              () => _FakeCastNotifier(
                const CastState(
                  devices: [tv],
                  receiverConfig: CastReceiverConfig(
                    receiverAppId: 'A1B2C3D4',
                    effectiveAppId: 'A1B2C3D4',
                    customReceiverConfigured: true,
                  ),
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(id: 'b1', title: 'Peter Rabbit', hasReadalong: true),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cast_sheet_tv_pages_active_banner')), findsOneWidget);
      expect(find.textContaining('A1B2C3D4'), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_tv_pages_setup_hint')), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await activeEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet renders TV pages setup hint without overflow at 375x812', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((_) async => http.Response(jsonEncode({'devices': []}), 200)),
    );
    const tv = CastDevice(
      id: 'tv-1',
      name: 'Living Room TV',
      model: 'Google TV',
      host: '192.168.1.40',
      hasVideo: true,
    );

    final hintEngine = CastAudioPlayerEngine(api);
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            apiServiceProvider.overrideWithValue(api),
            audioPlayerEngineProvider.overrideWithValue(SimulatedAudioPlayerEngine()),
            castAudioEngineProvider.overrideWithValue(hintEngine),
            castProvider.overrideWith(
              () => _FakeCastNotifier(
                const CastState(
                  devices: [tv],
                  receiverConfig: CastReceiverConfig(
                    effectiveAppId: 'CC1AD845',
                    customReceiverConfigured: false,
                  ),
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(id: 'b1', title: 'Peter Rabbit', hasReadalong: true),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cast_sheet_tv_pages_setup_hint')), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_configure_receiver_button')), findsOneWidget);
      expect(find.byKey(const Key('cast_sheet_tv_pages_active_banner')), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await hintEngine.dispose();
    }
  });

  testWidgets('CastDeviceSheet shows connecting spinner immediately, blocks double-tap, and avoids local setUrl for read-along book', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = StorageService(prefs);
    final api = ApiService(
      baseUrl: 'http://localhost:8080',
      token: 'tok',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/progress')) {
          return http.Response(
            jsonEncode({'book_id': 'ra-1', 'position_seconds': 12.0, 'speed': 1.25}),
            200,
          );
        }
        return http.Response(jsonEncode({'devices': []}), 200);
      }),
    );

    const tv = CastDevice(
      id: 'tv-1',
      name: 'Living Room TV',
      model: 'SmartTV 4K',
      host: '192.168.1.40',
      hasVideo: true,
      isLocal: true,
    );

    final simEngine = SimulatedAudioPlayerEngine();
    final delayedNotifier = _DelayedConnectCastNotifier(const CastState(devices: [tv]));
    final castEngine = CastAudioPlayerEngine(api);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        apiServiceProvider.overrideWithValue(api),
        audioPlayerEngineProvider.overrideWithValue(simEngine),
        castAudioEngineProvider.overrideWithValue(castEngine),
        castProvider.overrideWith(() => delayedNotifier),
      ],
    );
    addTearDown(container.dispose);

    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: CastDeviceSheet(
                book: Book(
                  id: 'ra-1',
                  title: 'The Good, the Bad, and the Spooky',
                  hasReadalong: true,
                ),
                hasReadalong: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('cast_device_tile_tv-1')));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('cast_device_connecting_tv-1')), findsOneWidget);
      expect(find.text('Connecting to TV…'), findsOneWidget);
      expect(delayedNotifier.connectCalls, 1);

      // Duplicate tap while connecting must be ignored.
      await tester.tap(find.byKey(const Key('cast_device_tile_tv-1')), warnIfMissed: false);
      await tester.pump();
      expect(delayedNotifier.connectCalls, 1);

      // Read-along preparation populated book metadata without calling local setUrl.
      final playerState = container.read(audioPlayerProvider);
      expect(playerState.book?.id, 'ra-1');
      expect(playerState.playbackMode, AudioPlaybackMode.readalong);
      expect(playerState.position, const Duration(seconds: 12));
      expect(playerState.speed, 1.25);
      expect(simEngine.lastUrl, isNull);

      delayedNotifier.completeConnect();
      await tester.pumpAndSettle();
    } finally {
      await castEngine.dispose();
    }
  });
}

class _ErrorOnConnectCastNotifier extends _FakeCastNotifier {
  final String errorToSet;

  _ErrorOnConnectCastNotifier(super.initial, {required this.errorToSet});

  @override
  Future<void> connectToDevice(CastDevice device, {bool? captionsEnabled}) async {
    lastConnected = device;
    state = state.copyWith(errorMessage: errorToSet);
  }
}

class _DelayedConnectCastNotifier extends _FakeCastNotifier {
  int connectCalls = 0;
  final _connectDone = Completer<void>();

  _DelayedConnectCastNotifier(super.initial);

  void completeConnect() {
    if (!_connectDone.isCompleted) {
      _connectDone.complete();
    }
  }

  @override
  Future<void> connectToDevice(CastDevice device, {bool? captionsEnabled}) async {
    connectCalls++;
    lastConnected = device;
    state = state.copyWith(isBusy: true, connectingDeviceId: device.id, clearError: true);
    await _connectDone.future;
    state = state.copyWith(
      isBusy: false,
      clearConnectingDevice: true,
      errorMessage: 'done-keep-open',
    );
  }
}
