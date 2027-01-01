import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../platform/device_pairing.dart';
import '../../../platform/network/url_normalizer.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});

  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _serverController;
  late final TextEditingController _usernameController;
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    final session = ref.read(authSessionProvider);
    final storage = ref.read(appStorageProvider);
    _serverController = TextEditingController(text: session.serverUrl);
    _usernameController = TextEditingController(
      text: storage.savedUsername ?? session.user?.username ?? '',
    );
  }

  @override
  void dispose() {
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleConnect() async {
    if (ref.read(authSessionProvider).isLoading) return;
    final rawServerUrl = _serverController.text.trim();
    final username = _usernameController.text.trim();
    final password = _passwordController.text;

    NormalizedServerUrl? normalized;
    try {
      normalized = UrlNormalizer.normalizeServerUrl(rawServerUrl);
    } on FormatException {
      // Let connectWithPassword surface the validation message in the banner.
    }

    if (normalized != null && normalized.requiresCleartextWarning) {
      final proceed = await _confirmCleartextConnection(normalized.url);
      if (!proceed || !mounted) return;
    }

    await ref.read(authSessionProvider.notifier).connectWithPassword(
          rawServerUrl: rawServerUrl,
          username: username,
          password: password,
        );
  }

  Future<bool> _confirmCleartextConnection(String url) async {
    final c = context.colors;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: c.warningText, size: 22),
            const SizedBox(width: AppTokens.space2),
            const Expanded(child: Text('Unencrypted HTTP Connection')),
          ],
        ),
        content: Text(
          '$url uses plain HTTP on a public host. Your username, password, and '
          'session token will not be encrypted in transit. Prefer HTTPS, a LAN '
          'address, or Tailscale when available.\n\nContinue anyway?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ShelfdPrimaryButton(
            label: 'Connect Anyway',
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _handleScanQr() async {
    if (ref.read(authSessionProvider).isLoading) return;
    try {
      final scanned = await ref.read(devicePairingBridgeProvider).scanQrCode();
      if (scanned == null || !mounted) return;
      await ref
          .read(authSessionProvider.notifier)
          .connectWithPairingUri(scanned);
    } on QrScannerUnavailableException catch (e) {
      if (!mounted) return;
      showShelfdToast(context, e.message, kind: ShelfdBannerKind.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = ref.watch(authSessionProvider);
    final showQrButton =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppTokens.space5),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: ShelfdSectionCard(
                padding: const EdgeInsets.all(AppTokens.space6),
                child: Form(
                  key: _formKey,
                  child: AutofillGroup(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: c.accentContainer,
                                shape: BoxShape.circle,
                                border: Border.all(color: c.border),
                              ),
                              child: Icon(
                                Icons.auto_stories_rounded,
                                size: 20,
                                color: c.accentPrimary,
                              ),
                            ),
                            const SizedBox(width: AppTokens.space3),
                            Text(
                              'SHELFD',
                              style: ShelfdTypography.mono(
                                12,
                                color: c.mutedInk,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppTokens.space5),
                        Semantics(
                          header: true,
                          child: Text(
                            'Connect to your Library',
                            style: ShelfdTypography.serif(
                              28,
                              color: c.ink,
                              letterSpacing: -0.4,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppTokens.space2),
                        Text(
                          'Sign in to your self-hosted Shelfd server to sync '
                          'books, audiobooks, and reading progress.',
                          style: ShelfdTypography.sans(14, color: c.mutedInk),
                        ),
                        if (session.errorMessage != null) ...[
                          const SizedBox(height: AppTokens.space4),
                          ShelfdInlineBanner(
                            kind: ShelfdBannerKind.error,
                            message: session.errorMessage!,
                            onDismiss: () => ref
                                .read(authSessionProvider.notifier)
                                .clearError(),
                          ),
                        ],
                        const SizedBox(height: AppTokens.space5),
                        TextFormField(
                          controller: _serverController,
                          enabled: !session.isLoading,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          enableSuggestions: false,
                          autofillHints: const [AutofillHints.url],
                          style: ShelfdTypography.sans(14, color: c.ink),
                          decoration: InputDecoration(
                            labelText: 'Server URL',
                            hintText: 'https://books.example.com',
                            prefixIcon: Icon(
                              Icons.dns_outlined,
                              size: 20,
                              color: c.secondaryInk,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppTokens.space4),
                        TextFormField(
                          controller: _usernameController,
                          enabled: !session.isLoading,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          enableSuggestions: false,
                          autofillHints: const [AutofillHints.username],
                          style: ShelfdTypography.sans(14, color: c.ink),
                          decoration: InputDecoration(
                            labelText: 'Username',
                            prefixIcon: Icon(
                              Icons.person_outline_rounded,
                              size: 20,
                              color: c.secondaryInk,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppTokens.space4),
                        TextFormField(
                          controller: _passwordController,
                          enabled: !session.isLoading,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          autofillHints: const [AutofillHints.password],
                          onFieldSubmitted: (_) => _handleConnect(),
                          style: ShelfdTypography.sans(14, color: c.ink),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: Icon(
                              Icons.lock_outline_rounded,
                              size: 20,
                              color: c.secondaryInk,
                            ),
                            suffixIcon: IconButton(
                              tooltip: _obscurePassword
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                size: 20,
                                color: c.secondaryInk,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppTokens.space6),
                        ShelfdPrimaryButton(
                          label: 'Connect & Sync Library',
                          icon: Icons.login_rounded,
                          loading: session.isLoading,
                          expand: true,
                          onPressed: session.isLoading ? null : _handleConnect,
                        ),
                        if (showQrButton) ...[
                          const SizedBox(height: AppTokens.space4),
                          Row(
                            children: [
                              Expanded(
                                child: Divider(color: c.subtleBorder, height: 1),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppTokens.space3,
                                ),
                                child: Text(
                                  'OR',
                                  style: ShelfdTypography.mono(
                                    10,
                                    color: c.mutedInk,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Divider(color: c.subtleBorder, height: 1),
                              ),
                            ],
                          ),
                          const SizedBox(height: AppTokens.space4),
                          ShelfdSecondaryButton(
                            label: 'Scan Server QR Code',
                            icon: Icons.qr_code_scanner_rounded,
                            expand: true,
                            onPressed: session.isLoading ? null : _handleScanQr,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
