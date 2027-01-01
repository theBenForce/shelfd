import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../../domain/auth_session.dart';
import '../../../domain/plugins.dart';
import '../../../platform/files/book_file_picker.dart';
import '../../../platform/network/url_normalizer.dart';
import '../../../state/activity_controller.dart';
import '../../../state/plugins_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import '../plugins/plugin_config_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _usernameCtrl = TextEditingController();
  final _currentPwCtrl = TextEditingController();
  final _newPwCtrl = TextEditingController();
  final _confirmPwCtrl = TextEditingController();

  bool _showPasswordForm = false;
  bool _savingPw = false;
  List<ApiToken> _tokens = const [];
  bool _loadingTokens = false;

  @override
  void initState() {
    super.initState();
    final storage = ref.read(appStorageProvider);
    final session = ref.read(authSessionProvider);
    _usernameCtrl.text = storage.savedUsername ?? session.user?.username ?? '';
    Future.microtask(_loadTokens);
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _currentPwCtrl.dispose();
    _newPwCtrl.dispose();
    _confirmPwCtrl.dispose();
    super.dispose();
  }

  Future<({List<int> bytes, String filename})?> _pickZip() async {
    if (kIsWeb) {
      final f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (f == null) return null;
      return (bytes: await f.readAsBytes(), filename: f.name);
    }
    final f = await pickSingleFile(allowedExtensions: ['zip']);
    if (f == null) return null;
    final bytes = f.bytes ?? (f.readBytes != null ? await f.readBytes!() : null);
    if (bytes == null) return null;
    return (bytes: bytes, filename: f.name);
  }

  Future<void> _installZip() async {
    final picked = await _pickZip();
    if (picked == null || !mounted) return;
    try {
      final res = await ref
          .read(pluginsControllerProvider.notifier)
          .installZip(picked.bytes, picked.filename);
      if (!mounted) return;
      final msg = res.updated && res.previousVersion != null
          ? 'Updated ${res.plugin.displayName} v${res.previousVersion} → v${res.plugin.version}.'
          : 'Installed ${res.plugin.displayName} v${res.plugin.version}.';
      showShelfdToast(context, msg, kind: ShelfdBannerKind.success);
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _updateZip(PluginSummary plugin) async {
    final picked = await _pickZip();
    if (picked == null || !mounted) return;
    try {
      final res = await ref
          .read(pluginsControllerProvider.notifier)
          .updateZip(plugin.name, picked.bytes, picked.filename);
      if (!mounted) return;
      final msg = res.updated && res.previousVersion != null
          ? 'Updated ${res.plugin.displayName} v${res.previousVersion} → v${res.plugin.version}.'
          : 'Updated ${res.plugin.displayName} to v${res.plugin.version}.';
      showShelfdToast(context, msg, kind: ShelfdBannerKind.success);
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _openLogsDialog(PluginSummary plugin) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PluginLogsDialog(plugin: plugin),
    );
  }

  Future<void> _openPairingDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _PairDeviceDialog(),
    );
  }

  Future<void> _loadTokens() async {
    if (!ref.read(authSessionProvider).isAuthenticated) return;
    setState(() => _loadingTokens = true);
    try {
      final list = await ref.read(authApiProvider).listTokens();
      if (!mounted) return;
      setState(() {
        _tokens = list;
        _loadingTokens = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingTokens = false);
    }
  }

  Future<void> _createTokenDialog() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _CreateTokenDialog(),
    );
    if (name == null || name.isEmpty || !mounted) return;

    try {
      final created = await ref.read(authApiProvider).createToken(name: name);
      await _loadTokens();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Token Created'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const ShelfdInlineBanner(
                  kind: ShelfdBannerKind.warning,
                  message:
                      'Copy this token now. It is shown only once and cannot be viewed again.',
                ),
                const SizedBox(height: AppTokens.space3),
                Container(
                  padding: const EdgeInsets.all(AppTokens.space3),
                  decoration: BoxDecoration(
                    color: ctx.colors.containerLow,
                    borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    border: Border.all(color: ctx.colors.border),
                  ),
                  child: SelectableText(
                    created.token,
                    style: ShelfdTypography.mono(12, color: ctx.colors.ink),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            ShelfdSecondaryButton(
              label: 'Copy',
              icon: Icons.copy_rounded,
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: created.token));
                if (ctx.mounted) {
                  showShelfdToast(
                    ctx,
                    'API token copied to clipboard.',
                    kind: ShelfdBannerKind.success,
                  );
                }
              },
            ),
            ShelfdPrimaryButton(
              label: 'Done',
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _revokeToken(ApiToken token) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke API Token?'),
        content: Text(
          'Clients using "${token.name}" will immediately lose access.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ShelfdDangerButton(
            label: 'Revoke',
            filled: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(authApiProvider).revokeToken(token.id);
      await _loadTokens();
      if (mounted) {
        showShelfdToast(context, 'Token revoked.', kind: ShelfdBannerKind.success);
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _saveUsername() async {
    final name = _usernameCtrl.text.trim();
    await ref.read(appStorageProvider).setSavedUsername(name.isEmpty ? null : name);
    if (mounted) {
      showShelfdToast(context, 'Default username saved.', kind: ShelfdBannerKind.success);
    }
  }

  Future<void> _submitPasswordChange() async {
    final current = _currentPwCtrl.text;
    final next = _newPwCtrl.text;
    final confirm = _confirmPwCtrl.text;
    if (current.isEmpty || next.isEmpty) {
      showShelfdToast(
        context,
        'Enter your current and new password.',
        kind: ShelfdBannerKind.warning,
      );
      return;
    }
    if (next != confirm) {
      showShelfdToast(
        context,
        'New passwords do not match.',
        kind: ShelfdBannerKind.error,
      );
      return;
    }
    setState(() => _savingPw = true);
    try {
      await ref
          .read(authApiProvider)
          .changePassword(currentPassword: current, newPassword: next);
      _currentPwCtrl.clear();
      _newPwCtrl.clear();
      _confirmPwCtrl.clear();
      if (!mounted) return;
      setState(() {
        _savingPw = false;
        _showPasswordForm = false;
      });
      showShelfdToast(context, 'Password updated.', kind: ShelfdBannerKind.success);
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingPw = false);
      showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);
    final prefs = ref.watch(readerPreferencesProvider);
    final plugins = ref.watch(pluginsControllerProvider);
    final session = ref.watch(authSessionProvider);
    final activity = ref.watch(activityControllerProvider);

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop ? null : const ShelfdTopBar(title: 'Settings'),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Center(
            child: ConstrainedBox(
              constraints:
                  const BoxConstraints(maxWidth: AppTokens.maxReadingWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (desktop) ...[
                    const ShelfdPageHeader(
                      title: 'Settings',
                      subtitle:
                          'Appearance, storefront plugins, server pairing, and account security.',
                    ),
                    const SizedBox(height: AppTokens.space6),
                  ],
                  // 1. Appearance
                  ShelfdSectionCard(
                    title: 'Appearance',
                    icon: Icons.palette_outlined,
                    child: SegmentedButton<ReadingPaletteMode>(
                      segments: const [
                        ButtonSegment(
                          value: ReadingPaletteMode.bone,
                          label: Text('Bone'),
                        ),
                        ButtonSegment(
                          value: ReadingPaletteMode.sepia,
                          label: Text('Sepia'),
                        ),
                        ButtonSegment(
                          value: ReadingPaletteMode.dark,
                          label: Text('Dark'),
                        ),
                      ],
                      selected: {prefs.palette},
                      onSelectionChanged: (sel) => ref
                          .read(readerPreferencesProvider.notifier)
                          .setPalette(sel.first),
                    ),
                  ),
                  const SizedBox(height: AppTokens.space5),
                  // 2. Plugins & Storefronts
                  _buildPluginsCard(c, plugins),
                  const SizedBox(height: AppTokens.space5),
                  // 3. Server & Indexing
                  _buildServerCard(c, session, activity),
                  const SizedBox(height: AppTokens.space5),
                  // 4. Account & Security
                  _buildAccountCard(c, session),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPluginsCard(ShelfdColors c, PluginsState plugins) {
    return ShelfdSectionCard(
      title: 'Plugins & Storefronts',
      icon: Icons.extension_outlined,
      trailing: Wrap(
        spacing: AppTokens.space2,
        children: [
          ShelfdSecondaryButton(
            label: 'Rescan',
            icon: Icons.refresh_rounded,
            onPressed: plugins.isBusy
                ? null
                : () => ref.read(pluginsControllerProvider.notifier).discover(),
          ),
          ShelfdPrimaryButton(
            label: 'Install .zip',
            icon: Icons.upload_rounded,
            loading: plugins.isBusy,
            onPressed: _installZip,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (plugins.errorMessage != null) ...[
            ShelfdInlineBanner(
              kind: ShelfdBannerKind.error,
              message: plugins.errorMessage!,
            ),
            const SizedBox(height: AppTokens.space3),
          ],
          if (plugins.isLoading)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(AppTokens.space4),
                child: CircularProgressIndicator(color: c.accentPrimary),
              ),
            )
          else if (plugins.plugins.isEmpty)
            Text(
              'No plugins installed. Install a plugin .zip archive or rescan your server directory.',
              style: ShelfdTypography.sans(13, color: c.mutedInk),
            )
          else
            for (var i = 0; i < plugins.plugins.length; i++) ...[
              if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space5),
              _buildPluginRow(c, plugins.plugins[i]),
            ],
        ],
      ),
    );
  }

  Widget _buildPluginRow(ShelfdColors c, PluginSummary plugin) {
    final statusKind = plugin.lastError != null && plugin.lastError!.isNotEmpty
        ? ShelfdBannerKind.error
        : (plugin.enabled ? ShelfdBannerKind.success : ShelfdBannerKind.info);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: AppTokens.space2,
                    runSpacing: AppTokens.space1,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        plugin.displayName,
                        style: ShelfdTypography.sans(
                          15,
                          color: c.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'v${plugin.version}',
                        style: ShelfdTypography.mono(11, color: c.mutedInk),
                      ),
                      StatusBadge(
                        label: plugin.status.toUpperCase(),
                        kind: statusKind,
                      ),
                    ],
                  ),
                  if (plugin.description != null &&
                      plugin.description!.isNotEmpty)
                    Text(
                      plugin.description!,
                      style: ShelfdTypography.sans(12, color: c.mutedInk),
                    ),
                ],
              ),
            ),
            Switch(
              value: plugin.enabled,
              activeThumbColor: c.accentPrimary,
              onChanged: (enabled) async {
                try {
                  await ref
                      .read(pluginsControllerProvider.notifier)
                      .setEnabled(plugin.name, enabled);
                } catch (e) {
                  if (mounted) {
                    showShelfdToast(
                      context,
                      e.toString(),
                      kind: ShelfdBannerKind.error,
                    );
                  }
                }
              },
            ),
          ],
        ),
        const SizedBox(height: AppTokens.space2),
        Wrap(
          spacing: AppTokens.space2,
          runSpacing: AppTokens.space2,
          children: [
            ShelfdSecondaryButton(
              label: 'Configure',
              onPressed: () => PluginConfigDialog.show(context, plugin),
            ),
            ShelfdSecondaryButton(
              label: 'Update .zip',
              onPressed: () => _updateZip(plugin),
            ),
            ShelfdSecondaryButton(
              label: 'Logs',
              onPressed: () => _openLogsDialog(plugin),
            ),
            if (plugin.hasCatalog && plugin.enabled)
              ShelfdSecondaryButton(
                label: 'Browse Catalog',
                onPressed: () => context.go('/plugins/catalog'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildServerCard(
    ShelfdColors c,
    AuthSession session,
    ActivityState activity,
  ) {
    final queue = activity.queue;
    final onlineLabel = session.offline
        ? 'Offline'
        : (activity.sseConnected ? 'Connected · Live' : 'Connected');
    return ShelfdSectionCard(
      title: 'Server & Indexing',
      icon: Icons.dns_outlined,
      badge: StatusBadge(
        label: onlineLabel,
        kind: session.offline
            ? ShelfdBannerKind.error
            : ShelfdBannerKind.success,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(
            session.serverUrl.isNotEmpty ? session.serverUrl : 'Not connected',
            style: ShelfdTypography.mono(13, color: c.ink),
          ),
          if (queue.isActive) ...[
            const SizedBox(height: AppTokens.space4),
            Text(
              'AI Indexing: ${queue.indexedChapters} / ${queue.totalChapters} chapters'
              ' (${queue.progressPercent.round()}%)',
              style: ShelfdTypography.sans(
                13,
                color: c.secondaryInk,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: AppTokens.space2),
            LinearProgressIndicator(
              value: (queue.progressPercent / 100.0).clamp(0.0, 1.0),
              color: c.accentPrimary,
            ),
            if (queue.currentBook != null && queue.currentBook!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                [
                  queue.currentBook!,
                  if (queue.currentChapter != null &&
                      queue.currentChapter!.isNotEmpty)
                    queue.currentChapter!,
                ].join(' · '),
                style: ShelfdTypography.mono(11, color: c.mutedInk),
              ),
            ],
          ],
          const SizedBox(height: AppTokens.space4),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              ShelfdSecondaryButton(
                label: 'Pair Mobile Device',
                icon: Icons.qr_code_2_rounded,
                onPressed: _openPairingDialog,
              ),
              ShelfdSecondaryButton(
                label: activity.isScanning ? 'Scanning...' : 'Rescan Library',
                icon: Icons.sync_rounded,
                onPressed: activity.isScanning
                    ? null
                    : () async {
                        try {
                          await ref
                              .read(activityControllerProvider.notifier)
                              .triggerScan();
                          if (mounted) {
                            showShelfdToast(
                              context,
                              'Library scan started.',
                              kind: ShelfdBannerKind.success,
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            showShelfdToast(
                              context,
                              e.toString(),
                              kind: ShelfdBannerKind.error,
                            );
                          }
                        }
                      },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAccountCard(ShelfdColors c, AuthSession session) {
    return ShelfdSectionCard(
      title: 'Account & Security',
      icon: Icons.shield_outlined,
      badge: session.user != null
          ? StatusBadge(
              label: session.user!.role.toUpperCase(),
              kind: ShelfdBannerKind.info,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (session.user != null) ...[
            Text(
              'Signed in as ${session.user!.username}',
              style: ShelfdTypography.sans(
                14,
                color: c.ink,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppTokens.space3),
          ],
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _usernameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Default Username',
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space2),
              ShelfdSecondaryButton(label: 'Save', onPressed: _saveUsername),
            ],
          ),
          const SizedBox(height: AppTokens.space5),
          Divider(color: c.subtleBorder),
          const SizedBox(height: AppTokens.space4),
          Row(
            children: [
              Expanded(
                child: Text(
                  'MCP & API Tokens',
                  style: ShelfdTypography.serif(17, color: c.ink),
                ),
              ),
              ShelfdSecondaryButton(
                label: 'Create API Token',
                icon: Icons.add_rounded,
                onPressed: _createTokenDialog,
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space3),
          if (_loadingTokens)
            const LinearProgressIndicator()
          else if (_tokens.isEmpty)
            Text(
              'No active API tokens.',
              style: ShelfdTypography.sans(13, color: c.mutedInk),
            )
          else
            for (final token in _tokens)
              Padding(
                padding: const EdgeInsets.only(bottom: AppTokens.space2),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            token.name,
                            style: ShelfdTypography.sans(
                              13,
                              color: c.ink,
                              weight: FontWeight.w600,
                            ),
                          ),
                          if (token.tokenPrefix != null &&
                              token.tokenPrefix!.isNotEmpty)
                            Text(
                              '${token.tokenPrefix}…',
                              style:
                                  ShelfdTypography.mono(11, color: c.mutedInk),
                            ),
                        ],
                      ),
                    ),
                    ShelfdDangerButton(
                      label: 'Revoke',
                      onPressed: () => _revokeToken(token),
                    ),
                  ],
                ),
              ),
          const SizedBox(height: AppTokens.space4),
          Divider(color: c.subtleBorder),
          const SizedBox(height: AppTokens.space2),
          InkWell(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            onTap: () => setState(() => _showPasswordForm = !_showPasswordForm),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Change Password',
                      style: ShelfdTypography.serif(17, color: c.ink),
                    ),
                  ),
                  Icon(
                    _showPasswordForm
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: c.secondaryInk,
                  ),
                ],
              ),
            ),
          ),
          if (_showPasswordForm) ...[
            const SizedBox(height: AppTokens.space2),
            TextField(
              controller: _currentPwCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Current Password'),
            ),
            const SizedBox(height: AppTokens.space3),
            TextField(
              controller: _newPwCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'New Password'),
            ),
            const SizedBox(height: AppTokens.space3),
            TextField(
              controller: _confirmPwCtrl,
              obscureText: true,
              decoration:
                  const InputDecoration(labelText: 'Confirm New Password'),
            ),
            const SizedBox(height: AppTokens.space3),
            Align(
              alignment: Alignment.centerRight,
              child: ShelfdPrimaryButton(
                label: 'Update Password',
                loading: _savingPw,
                onPressed: _submitPasswordChange,
              ),
            ),
          ],
          const SizedBox(height: AppTokens.space5),
          Divider(color: c.subtleBorder),
          const SizedBox(height: AppTokens.space4),
          Align(
            alignment: Alignment.centerLeft,
            child: ShelfdDangerButton(
              label: 'Disconnect / Sign Out',
              icon: Icons.logout_rounded,
              onPressed: () =>
                  ref.read(authSessionProvider.notifier).logout(),
            ),
          ),
        ],
      ),
    );
  }
}

class _PluginLogsDialog extends ConsumerStatefulWidget {
  final PluginSummary plugin;

  const _PluginLogsDialog({required this.plugin});

  @override
  ConsumerState<_PluginLogsDialog> createState() => _PluginLogsDialogState();
}

class _PluginLogsDialogState extends ConsumerState<_PluginLogsDialog> {
  List<String> _logs = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail =
          await ref.read(pluginsApiProvider).getPlugin(widget.plugin.name);
      if (!mounted) return;
      setState(() {
        _logs = detail.logs;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      title: Text('${widget.plugin.displayName} Logs'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 420),
        child: _loading
            ? Center(child: CircularProgressIndicator(color: c.accentPrimary))
            : _error != null
                ? ShelfdInlineBanner(
                    kind: ShelfdBannerKind.error,
                    message: _error!,
                  )
                : _logs.isEmpty
                    ? Text(
                        'No logs recorded.',
                        style: ShelfdTypography.sans(13, color: c.mutedInk),
                      )
                    : SingleChildScrollView(
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(AppTokens.space3),
                          decoration: BoxDecoration(
                            color: c.containerLow,
                            borderRadius:
                                BorderRadius.circular(AppTokens.radiusMd),
                            border: Border.all(color: c.border),
                          ),
                          child: SelectableText(
                            _logs.join('\n'),
                            style: ShelfdTypography.mono(11, color: c.ink),
                          ),
                        ),
                      ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _PairDeviceDialog extends ConsumerStatefulWidget {
  const _PairDeviceDialog();

  @override
  ConsumerState<_PairDeviceDialog> createState() => _PairDeviceDialogState();
}

class _PairDeviceDialogState extends ConsumerState<_PairDeviceDialog> {
  late final TextEditingController _urlCtrl;
  PairBeginResult? _pairing;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(
      text: ref.read(authSessionProvider).serverUrl,
    );
    _begin();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _begin() async {
    try {
      final result = await ref.read(authApiProvider).beginPairing();
      if (!mounted) return;
      setState(() {
        _pairing = result;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    String? qrData;
    bool isLoopback = false;
    if (_pairing != null && _pairing!.code.isNotEmpty) {
      try {
        final norm = UrlNormalizer.normalizeServerUrl(_urlCtrl.text);
        isLoopback = UrlNormalizer.isLoopbackHost(norm.uri.host);
        qrData = UrlNormalizer.buildPairingUri(
          serverUrl: norm.url,
          code: _pairing!.code,
        );
      } catch (_) {}
    }

    return AlertDialog(
      title: const Text('Pair Mobile Device'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _urlCtrl,
                decoration: const InputDecoration(
                  labelText: 'Server URL (LAN or Tailscale)',
                  hintText: 'http://192.168.1.50:8080',
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (isLoopback) ...[
                const SizedBox(height: AppTokens.space3),
                const ShelfdInlineBanner(
                  kind: ShelfdBannerKind.warning,
                  message:
                      'Replace localhost with your LAN IP or Tailscale address so your phone can reach this server.',
                ),
              ],
              const SizedBox(height: AppTokens.space4),
              if (_loading)
                Center(
                  child: CircularProgressIndicator(color: c.accentPrimary),
                )
              else if (_error != null)
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _error!,
                )
              else if (qrData != null) ...[
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(AppTokens.space3),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                      border: Border.all(color: c.border),
                    ),
                    child: QrImageView(data: qrData, size: 200),
                  ),
                ),
                const SizedBox(height: AppTokens.space3),
                Text(
                  'Code: ${_pairing!.code}',
                  textAlign: TextAlign.center,
                  style: ShelfdTypography.mono(
                    16,
                    color: c.ink,
                    weight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _CreateTokenDialog extends StatefulWidget {
  const _CreateTokenDialog();

  @override
  State<_CreateTokenDialog> createState() => _CreateTokenDialogState();
}

class _CreateTokenDialogState extends State<_CreateTokenDialog> {
  final TextEditingController _nameCtrl =
      TextEditingController(text: 'MCP Client');

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create API Token'),
      content: TextField(
        controller: _nameCtrl,
        decoration: const InputDecoration(
          labelText: 'Token name',
          hintText: 'e.g. Claude Desktop',
        ),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ShelfdPrimaryButton(
          label: 'Create',
          onPressed: () => Navigator.pop(context, _nameCtrl.text.trim()),
        ),
      ],
    );
  }
}
