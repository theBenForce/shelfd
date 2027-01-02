import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/api/activity_api.dart';
import '../data/api/auth_api.dart';
import '../data/api/cast_api.dart';
import '../data/api/catalog_api.dart';
import '../data/api/plugins_api.dart';
import '../data/api/reader_api.dart';
import '../data/api/search_api.dart';
import '../data/api/upload_api.dart';
import '../data/http/media_auth.dart';
import '../data/http/shelfd_http_client.dart';
import '../data/storage/app_storage.dart';
import '../domain/auth_session.dart';
import '../domain/errors.dart';
import '../platform/device_pairing.dart';
import '../platform/network/connect_diagnostics.dart';
import '../platform/network/url_normalizer.dart';
import '../platform/wake_lock/wake_lock.dart';

final appStorageProvider = Provider<AppStorage>((ref) {
  throw UnimplementedError('appStorageProvider must be overridden at startup');
});

final devicePairingBridgeProvider = Provider<DevicePairingBridge>((ref) {
  final bridge = DevicePairingBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

final screenWakeLockProvider = Provider<ScreenWakeLock>((ref) {
  final lock = createScreenWakeLock();
  ref.onDispose(lock.dispose);
  return lock;
});

final baseUrlOverrideProvider = Provider<String>((ref) => '');

/// Optional override used by tests to inject a custom `http.Client`.
final httpClientFactoryProvider = Provider<ShelfdHttpClient Function({
  required String baseUrl,
  String? token,
  UnauthorizedCallback? onUnauthorized,
})>((ref) {
  return ({
    required String baseUrl,
    String? token,
    UnauthorizedCallback? onUnauthorized,
  }) =>
      ShelfdHttpClient(
        baseUrl: baseUrl,
        token: token,
        onUnauthorized: onUnauthorized,
      );
});

class AuthSessionNotifier extends Notifier<AuthSession> {
  int _authSeq = 0;
  bool _autoRestorePending = false;

  @override
  AuthSession build() {
    final storage = ref.watch(appStorageProvider);
    final initialUrl = storage.serverUrl.isNotEmpty
        ? storage.serverUrl
        : ref.watch(baseUrlOverrideProvider);
    final token = storage.authToken;
    final hasCreds =
        initialUrl.isNotEmpty && ((token != null && token.isNotEmpty));
    final savedId = storage.savedUserId;
    final initialUser = (savedId != null && savedId.isNotEmpty)
        ? User(id: savedId, username: storage.savedUsername ?? '', role: 'user')
        : null;

    _autoRestorePending = hasCreds;
    ref.onDispose(() {
      _autoRestorePending = false;
      ++_authSeq;
    });
    if (hasCreds) {
      Future.microtask(() {
        if (_autoRestorePending && ref.mounted) unawaited(restoreSession());
      });
    }

    return AuthSession(
      serverUrl: initialUrl,
      token: token,
      user: initialUser,
      isLoading: hasCreds,
    );
  }

  ShelfdHttpClient _probeClient(String serverUrl, {String? token}) {
    return ref.read(httpClientFactoryProvider)(
      baseUrl: serverUrl,
      token: token,
      onUnauthorized: null,
    );
  }

  Future<void> restoreSession() async {
    if (!ref.mounted) return;
    _autoRestorePending = false;
    final seq = ++_authSeq;
    final storage = ref.read(appStorageProvider);
    final url = state.serverUrl.isNotEmpty ? state.serverUrl : storage.serverUrl;
    final token = storage.authToken;
    if (url.isEmpty) {
      state = const AuthSession();
      return;
    }

    state = state.copyWith(isLoading: true, clearError: true);
    final client = _probeClient(url, token: token);
    try {
      final authApi = AuthApi(client);
      final meFuture = authApi.getMe();
      final infoFuture =
          authApi.getConnectInfo().then<ServerConnectInfo?>((v) => v).catchError((_) => null);
      final user = await meFuture;
      final info = await infoFuture;
      if (!ref.mounted || seq != _authSeq) return;
      final hasUser = user.id.isNotEmpty || user.username.isNotEmpty;
      if (hasUser) {
        if (user.id.isNotEmpty) await storage.setSavedUserId(user.id);
        if (user.username.isNotEmpty) {
          await storage.setSavedUsername(user.username);
        }
        if (!ref.mounted || seq != _authSeq) return;
      }
      state = AuthSession(
        serverUrl: url,
        token: token,
        user: hasUser ? user : state.user,
        serverInfo: info,
        offline: false,
        isLoading: false,
      );
    } on ApiException catch (e) {
      if (!ref.mounted || seq != _authSeq) return;
      if (e.isUnauthorized) {
        await storage.clearAuthSession();
        if (!ref.mounted || seq != _authSeq) return;
        state = AuthSession(serverUrl: url, isLoading: false);
        return;
      }
      state = state.copyWith(
        offline: false,
        isLoading: false,
        errorMessage: e.message,
      );
    } catch (_) {
      if (!ref.mounted || seq != _authSeq) return;
      // Preserve saved credentials across transient offline startups.
      final savedId = storage.savedUserId;
      final savedName = storage.savedUsername;
      state = state.copyWith(
        user: (savedId != null && savedId.isNotEmpty)
            ? User(id: savedId, username: savedName ?? '', role: 'user')
            : state.user,
        offline: true,
        isLoading: false,
      );
    } finally {
      client.dispose();
    }
  }

  Future<bool> connectWithPassword({
    required String rawServerUrl,
    required String username,
    required String password,
    String? deviceName,
  }) async {
    _autoRestorePending = false;
    final seq = ++_authSeq;
    final storage = ref.read(appStorageProvider);
    state = state.copyWith(isLoading: true, clearError: true);

    String normalizedUrl;
    try {
      normalizedUrl = UrlNormalizer.normalizeServerUrl(rawServerUrl).url;
    } on FormatException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
      return false;
    }

    final client = _probeClient(normalizedUrl);
    try {
      final authApi = AuthApi(client);
      final info = await authApi.getConnectInfo();
      if (!ref.mounted || seq != _authSeq) return false;
      final resolvedDeviceName = deviceName ??
          (!kIsWeb
              ? await ref.read(devicePairingBridgeProvider).getDeviceTokenLabel()
              : null);
      if (!ref.mounted || seq != _authSeq) return false;
      final result = await authApi.login(
        username: username,
        password: password,
        deviceName: resolvedDeviceName,
      );
      if (!ref.mounted || seq != _authSeq) return false;
      await storage.setServerUrl(normalizedUrl);
      await storage.setAuthCredentials(
        token: result.token,
        tokenId: result.tokenId,
      );
      await storage.setSavedUsername(result.user.username);
      await storage.setSavedUserId(result.user.id);
      if (!ref.mounted || seq != _authSeq) return false;
      state = AuthSession(
        serverUrl: normalizedUrl,
        token: result.token,
        user: result.user,
        serverInfo: info,
        offline: false,
        isLoading: false,
      );
      return true;
    } catch (e) {
      if (!ref.mounted || seq != _authSeq) return false;
      final diag = ConnectDiagnostics.fromError(e, serverUrl: normalizedUrl);
      state = state.copyWith(isLoading: false, errorMessage: diag.message);
      return false;
    } finally {
      client.dispose();
    }
  }

  Future<bool> connectWithPairingUri(
    String rawInput, {
    String? deviceName,
    bool? rejectLoopback,
  }) async {
    _autoRestorePending = false;
    final seq = ++_authSeq;
    final storage = ref.read(appStorageProvider);
    state = state.copyWith(isLoading: true, clearError: true);

    ParsedPairingUri parsed;
    try {
      parsed = UrlNormalizer.parsePairingInput(
        rawInput,
        rejectLoopback: rejectLoopback ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.android),
      );
    } on FormatException catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.message);
      return false;
    }

    final client = _probeClient(parsed.serverUrl);
    try {
      final authApi = AuthApi(client);
      final info = await authApi.getConnectInfo();
      if (!ref.mounted || seq != _authSeq) return false;
      final deviceLabel = deviceName ??
          await ref.read(devicePairingBridgeProvider).getDeviceTokenLabel();
      if (!ref.mounted || seq != _authSeq) return false;
      final result = await authApi.exchangePairing(
        code: parsed.code,
        deviceName: deviceLabel,
      );
      if (!ref.mounted || seq != _authSeq) return false;
      await storage.setServerUrl(parsed.serverUrl);
      await storage.setAuthCredentials(
        token: result.token,
        tokenId: result.tokenId,
      );
      await storage.setSavedUsername(result.user.username);
      await storage.setSavedUserId(result.user.id);
      if (!ref.mounted || seq != _authSeq) return false;
      state = AuthSession(
        serverUrl: parsed.serverUrl,
        token: result.token,
        user: result.user,
        serverInfo: info,
        offline: false,
        isLoading: false,
      );
      return true;
    } catch (e) {
      if (!ref.mounted || seq != _authSeq) return false;
      final diag = ConnectDiagnostics.fromError(e, serverUrl: parsed.serverUrl);
      state = state.copyWith(isLoading: false, errorMessage: diag.message);
      return false;
    } finally {
      client.dispose();
    }
  }

  Future<void> handleUnauthorized() async {
    _autoRestorePending = false;
    if (!state.isAuthenticated && (state.token == null || state.token!.isEmpty)) {
      return;
    }
    final seq = ++_authSeq;
    final storage = ref.read(appStorageProvider);
    final url = state.serverUrl;
    await storage.clearAuthSession();
    if (!ref.mounted || seq != _authSeq) return;
    state = AuthSession(
      serverUrl: url,
      errorMessage: 'Your session expired. Please sign in again.',
    );
  }

  Future<void> logout() async {
    _autoRestorePending = false;
    final seq = ++_authSeq;
    final url = state.serverUrl;
    final token = state.token;
    if (url.isNotEmpty) {
      final client = _probeClient(url, token: token);
      try {
        await AuthApi(client).logout();
      } catch (_) {
        // Always finish local session teardown even if server logout fails.
      } finally {
        client.dispose();
      }
    }
    if (!ref.mounted || seq != _authSeq) return;
    await ref.read(appStorageProvider).clearAuthSession();
    if (!ref.mounted || seq != _authSeq) return;
    state = AuthSession(serverUrl: url);
  }

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }
}

final authSessionProvider =
    NotifierProvider<AuthSessionNotifier, AuthSession>(AuthSessionNotifier.new);

final activeScopeKeyProvider = Provider<String>((ref) {
  final serverUrl = ref.watch(authSessionProvider.select((s) => s.serverUrl));
  final userId = ref.watch(authSessionProvider.select((s) => s.user?.id));
  return AppStorage.computeScopeKey(serverUrl, userId);
});

final shelfdHttpClientProvider = Provider<ShelfdHttpClient>((ref) {
  final serverUrl = ref.watch(authSessionProvider.select((s) => s.serverUrl));
  final token = ref.watch(authSessionProvider.select((s) => s.token));
  final factory = ref.watch(httpClientFactoryProvider);
  final client = factory(
    baseUrl: serverUrl,
    token: token,
    onUnauthorized: () {
      unawaited(ref.read(authSessionProvider.notifier).handleUnauthorized());
    },
  );
  ref.onDispose(client.dispose);
  return client;
});

final authApiProvider =
    Provider<AuthApi>((ref) => AuthApi(ref.watch(shelfdHttpClientProvider)));
final catalogApiProvider =
    Provider<CatalogApi>((ref) => CatalogApi(ref.watch(shelfdHttpClientProvider)));
final readerApiProvider =
    Provider<ReaderApi>((ref) => ReaderApi(ref.watch(shelfdHttpClientProvider)));
final searchApiProvider =
    Provider<SearchApi>((ref) => SearchApi(ref.watch(shelfdHttpClientProvider)));
final uploadApiProvider =
    Provider<UploadApi>((ref) => UploadApi(ref.watch(shelfdHttpClientProvider)));
final activityApiProvider =
    Provider<ActivityApi>((ref) => ActivityApi(ref.watch(shelfdHttpClientProvider)));
final pluginsApiProvider =
    Provider<PluginsApi>((ref) => PluginsApi(ref.watch(shelfdHttpClientProvider)));
final castApiProvider =
    Provider<CastApi>((ref) => CastApi(ref.watch(shelfdHttpClientProvider)));

final bookMediaTokenManagerProvider = Provider<BookMediaTokenManager>((ref) {
  final authApi = ref.watch(authApiProvider);
  final manager = BookMediaTokenManager(
    (bookId, {ttlSeconds = 3600}) =>
        authApi.mintBookMediaToken(bookId, ttlSeconds: ttlSeconds),
  );
  ref.onDispose(manager.clear);
  return manager;
});

enum ReadingPaletteMode { bone, sepia, dark }

enum PdfColorMode { original, sepia, dark }

enum ReaderFontFamily { serif, sans }

class ReaderPreferences {
  final ReadingPaletteMode palette;
  final PdfColorMode pdfColorMode;
  final double fontSize;
  final double lineHeight;
  final ReaderFontFamily fontFamily;
  final bool autoCommitUploads;

  const ReaderPreferences({
    this.palette = ReadingPaletteMode.bone,
    this.pdfColorMode = PdfColorMode.original,
    this.fontSize = 18.0,
    this.lineHeight = 1.65,
    this.fontFamily = ReaderFontFamily.serif,
    this.autoCommitUploads = false,
  });

  ReaderPreferences copyWith({
    ReadingPaletteMode? palette,
    PdfColorMode? pdfColorMode,
    double? fontSize,
    double? lineHeight,
    ReaderFontFamily? fontFamily,
    bool? autoCommitUploads,
  }) {
    return ReaderPreferences(
      palette: palette ?? this.palette,
      pdfColorMode: pdfColorMode ?? this.pdfColorMode,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      fontFamily: fontFamily ?? this.fontFamily,
      autoCommitUploads: autoCommitUploads ?? this.autoCommitUploads,
    );
  }
}

class ReaderPreferencesNotifier extends Notifier<ReaderPreferences> {
  @override
  ReaderPreferences build() {
    final s = ref.watch(appStorageProvider);
    final palette = switch (s.themeMode) {
      'sepia' => ReadingPaletteMode.sepia,
      'dark' => ReadingPaletteMode.dark,
      _ => ReadingPaletteMode.bone,
    };
    final pdfMode = switch (s.pdfColorMode) {
      'sepia' => PdfColorMode.sepia,
      'dark' => PdfColorMode.dark,
      _ => PdfColorMode.original,
    };
    final family = s.fontFamily == 'sans'
        ? ReaderFontFamily.sans
        : ReaderFontFamily.serif;
    return ReaderPreferences(
      palette: palette,
      pdfColorMode: pdfMode,
      fontSize: s.fontSize.clamp(13.0, 28.0),
      lineHeight: s.lineHeight.clamp(1.2, 2.2),
      fontFamily: family,
      autoCommitUploads: s.autoCommitUploads,
    );
  }

  Future<void> setPalette(ReadingPaletteMode mode) async {
    state = state.copyWith(palette: mode);
    await ref.read(appStorageProvider).setThemeMode(mode.name);
  }

  Future<void> setPdfColorMode(PdfColorMode mode) async {
    state = state.copyWith(pdfColorMode: mode);
    await ref.read(appStorageProvider).setPdfColorMode(mode.name);
  }

  Future<void> setFontSize(double size) async {
    final clamped = size.clamp(13.0, 28.0);
    state = state.copyWith(fontSize: clamped);
    await ref.read(appStorageProvider).setFontSize(clamped);
  }

  Future<void> setLineHeight(double height) async {
    final clamped = height.clamp(1.2, 2.2);
    state = state.copyWith(lineHeight: clamped);
    await ref.read(appStorageProvider).setLineHeight(clamped);
  }

  Future<void> setFontFamily(ReaderFontFamily family) async {
    state = state.copyWith(fontFamily: family);
    await ref.read(appStorageProvider).setFontFamily(family.name);
  }

  Future<void> setAutoCommitUploads(bool value) async {
    state = state.copyWith(autoCommitUploads: value);
    await ref.read(appStorageProvider).setAutoCommitUploads(value);
  }
}

final readerPreferencesProvider =
    NotifierProvider<ReaderPreferencesNotifier, ReaderPreferences>(
  ReaderPreferencesNotifier.new,
);
