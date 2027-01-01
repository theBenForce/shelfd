import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'data/storage/app_storage.dart';
import 'platform/pdf/pdf_cache.dart';
import 'state/session_controller.dart';
import 'ui/design/theme.dart';
import 'ui/router.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();
  initPdfPlatform();

  if (!kIsWeb) {
    try {
      await JustAudioBackground.init(
        androidNotificationChannelId: 'com.justwriteapps.shelfd.audio',
        androidNotificationChannelName: 'Shelfd Audiobook Playback',
        androidNotificationOngoing: true,
      );
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
    } catch (_) {
      // Desktop platforms without background service fall back to foreground playback.
    }
  }

  final prefs = await SharedPreferences.getInstance();
  final storage = AppStorage(prefs);
  await storage.hydrateSecrets();

  runApp(
    ProviderScope(
      overrides: [appStorageProvider.overrideWithValue(storage)],
      child: const ShelfdApp(),
    ),
  );
}

class ShelfdApp extends ConsumerStatefulWidget {
  const ShelfdApp({super.key});

  @override
  ConsumerState<ShelfdApp> createState() => _ShelfdAppState();
}

class _ShelfdAppState extends ConsumerState<ShelfdApp> {
  StreamSubscription<String>? _pairSub;

  @override
  void initState() {
    super.initState();
    final bridge = ref.read(devicePairingBridgeProvider);
    _pairSub = bridge.pairUriStream.listen((uri) {
      unawaited(
        ref.read(authSessionProvider.notifier).connectWithPairingUri(uri),
      );
    });
    unawaited(bridge.getInitialPairUri().then((uri) {
      if (uri != null && uri.isNotEmpty && mounted) {
        unawaited(
          ref.read(authSessionProvider.notifier).connectWithPairingUri(uri),
        );
      }
    }));
  }

  @override
  void dispose() {
    _pairSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ref.watch(
      readerPreferencesProvider.select((p) => p.palette),
    );
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: 'Shelfd',
      debugShowCheckedModeBanner: false,
      theme: buildShelfdTheme(palette),
      routerConfig: router,
    );
  }
}
