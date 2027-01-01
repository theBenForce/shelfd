import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/plugins.dart';
import '../../../platform/files/file_saver.dart';
import '../../../platform/network/sha256.dart';
import '../../../state/plugins_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'schema_form.dart';

class PluginConfigDialog extends ConsumerStatefulWidget {
  final PluginSummary plugin;

  const PluginConfigDialog({super.key, required this.plugin});

  static Future<bool?> show(BuildContext context, PluginSummary plugin) {
    return showDialog<bool>(
      context: context,
      builder: (_) => PluginConfigDialog(plugin: plugin),
    );
  }

  @override
  ConsumerState<PluginConfigDialog> createState() => _PluginConfigDialogState();
}

class _PluginConfigDialogState extends ConsumerState<PluginConfigDialog> {
  bool _loading = true;
  bool _savingConfig = false;
  bool _authBusy = false;
  String? _error;
  String? _notice;

  Map<String, dynamic> _initialConfig = const {};
  Map<String, dynamic> _draftConfig = const {};
  Set<String> _secretFieldsSet = const {};

  PluginAuthStatus? _authStatus;
  String? _pkceState;
  String? _pkceVerifier;
  bool _awaitingPkceCode = false;
  final _pkceCodeCtrl = TextEditingController();
  final Map<String, TextEditingController> _authFieldCtrls = {};
  final Set<String> _revealedAuthFields = {};

  @override
  void initState() {
    super.initState();
    _initAuthControllers();
    _load();
  }

  @override
  void dispose() {
    _pkceCodeCtrl.dispose();
    for (final c in _authFieldCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _initAuthControllers() {
    final auth = widget.plugin.auth;
    if (auth == null) return;
    if (auth.fields.isNotEmpty) {
      for (final f in auth.fields) {
        _authFieldCtrls[f.key] = TextEditingController();
      }
    } else if (auth.supportsToken) {
      _authFieldCtrls['token'] = TextEditingController();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(pluginsApiProvider);
      final configFuture = api.getConfig(widget.plugin.name);
      final authFuture = widget.plugin.hasAuth
          ? api.getAuthStatus(widget.plugin.name).then<PluginAuthStatus?>((v) => v)
          : Future<PluginAuthStatus?>.value(null);
      final configRes = await configFuture;
      final authRes = await authFuture;
      if (!mounted) return;
      setState(() {
        _initialConfig = Map<String, dynamic>.from(configRes.config);
        _draftConfig = Map<String, dynamic>.from(configRes.config);
        _secretFieldsSet = configRes.secretFieldsSet.toSet();
        _authStatus = authRes;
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

  Future<void> _saveConfig() async {
    setState(() {
      _savingConfig = true;
      _error = null;
      _notice = null;
    });
    try {
      final res = await ref
          .read(pluginsApiProvider)
          .updateConfig(widget.plugin.name, _draftConfig);
      await ref.read(pluginsControllerProvider.notifier).refresh();
      if (!mounted) return;
      setState(() {
        _initialConfig = Map<String, dynamic>.from(res.config);
        _draftConfig = Map<String, dynamic>.from(res.config);
        _secretFieldsSet = res.secretFieldsSet.toSet();
        _savingConfig = false;
        _notice = 'Configuration saved.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _savingConfig = false;
      });
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _authBusy = true;
      _error = null;
      _notice = null;
    });
    try {
      final res = await ref.read(pluginsApiProvider).testAuth(widget.plugin.name);
      if (!mounted) return;
      setState(() {
        _authBusy = false;
        if (res.ok) {
          _notice = res.message.isNotEmpty ? res.message : 'Connection verified.';
        } else {
          _error = res.message.isNotEmpty ? res.message : 'Connection test failed.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _authBusy = false;
      });
    }
  }

  Future<void> _disconnectAuth() async {
    setState(() {
      _authBusy = true;
      _error = null;
      _notice = null;
    });
    try {
      await ref.read(pluginsApiProvider).disconnectAuth(widget.plugin.name);
      final status =
          await ref.read(pluginsApiProvider).getAuthStatus(widget.plugin.name);
      if (!mounted) return;
      setState(() {
        _authStatus = status;
        _awaitingPkceCode = false;
        _pkceCodeCtrl.clear();
        _authBusy = false;
        _notice = 'Account disconnected.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _authBusy = false;
      });
    }
  }

  Future<void> _beginOAuthPkce() async {
    setState(() {
      _authBusy = true;
      _error = null;
      _notice = null;
    });
    try {
      final verifier = generatePkceVerifier();
      final challenge = computePkceS256Challenge(verifier);
      final oauthState = generatePkceVerifier(24);
      final storage = ref.read(appStorageProvider);
      await storage.savePkceVerifier(oauthState, verifier);

      final res = await ref.read(pluginsApiProvider).beginAuth(
            widget.plugin.name,
            method: 'oauth_pkce',
            codeChallenge: challenge,
            state: oauthState,
          );
      final effectiveState = (res.state != null && res.state!.isNotEmpty)
          ? res.state!
          : oauthState;
      if (effectiveState != oauthState) {
        await storage.savePkceVerifier(effectiveState, verifier);
      }

      if (res.authorizeUrl.isNotEmpty) {
        await openExternalUrl(res.authorizeUrl);
      }
      if (!mounted) return;
      setState(() {
        _pkceState = effectiveState;
        _pkceVerifier = verifier;
        _awaitingPkceCode = true;
        _authBusy = false;
        _notice =
            'Authorization opened in browser. Paste the callback code or URL below.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _authBusy = false;
      });
    }
  }

  String _extractCallbackCode(String rawInput) {
    final trimmed = rawInput.trim();
    final param = widget.plugin.auth?.callbackParam ?? 'code';
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.queryParameters.containsKey(param)) {
      return uri.queryParameters[param] ?? trimmed;
    }
    if (uri != null && uri.queryParameters.containsKey('code')) {
      return uri.queryParameters['code'] ?? trimmed;
    }
    return trimmed;
  }

  Future<void> _completeOAuthPkce() async {
    final code = _extractCallbackCode(_pkceCodeCtrl.text);
    if (code.isEmpty) {
      setState(() => _error = 'Enter the authorization code from the callback URL.');
      return;
    }
    setState(() {
      _authBusy = true;
      _error = null;
      _notice = null;
    });
    try {
      final storage = ref.read(appStorageProvider);
      final savedVerifier =
          _pkceState != null ? storage.consumePkceVerifier(_pkceState!) : null;
      final verifier = savedVerifier ?? _pkceVerifier;
      final status = await ref.read(pluginsApiProvider).completeAuth(
            widget.plugin.name,
            method: 'oauth_pkce',
            code: code,
            codeVerifier: verifier,
          );
      if (!mounted) return;
      setState(() {
        _authStatus = status;
        _awaitingPkceCode = false;
        _pkceCodeCtrl.clear();
        _pkceVerifier = null;
        _pkceState = null;
        _authBusy = false;
        _notice = 'Account connected.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _authBusy = false;
      });
    }
  }

  Future<void> _completeTokenAuth() async {
    final fields = <String, String>{};
    for (final entry in _authFieldCtrls.entries) {
      final val = entry.value.text.trim();
      if (val.isNotEmpty) fields[entry.key] = val;
    }
    if (fields.isEmpty) {
      setState(() => _error = 'Enter credentials before connecting.');
      return;
    }
    setState(() {
      _authBusy = true;
      _error = null;
      _notice = null;
    });
    try {
      final status = await ref.read(pluginsApiProvider).completeAuth(
            widget.plugin.name,
            method: 'token',
            fields: fields,
          );
      for (final ctrl in _authFieldCtrls.values) {
        ctrl.clear();
      }
      if (!mounted) return;
      setState(() {
        _authStatus = status;
        _authBusy = false;
        _notice = 'Account connected.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _authBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final p = widget.plugin;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.displayName,
                          style: ShelfdTypography.serif(22, color: c.ink),
                        ),
                        Text(
                          'v${p.version} · ${p.name}',
                          style: ShelfdTypography.mono(11, color: c.mutedInk),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context, _notice != null),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space3),
              if (_error != null) ...[
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _error!,
                  onDismiss: () => setState(() => _error = null),
                ),
                const SizedBox(height: AppTokens.space3),
              ],
              if (_notice != null) ...[
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.success,
                  message: _notice!,
                  onDismiss: () => setState(() => _notice = null),
                ),
                const SizedBox(height: AppTokens.space3),
              ],
              if (_loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppTokens.space8),
                  child: Center(
                    child: CircularProgressIndicator(color: c.accentPrimary),
                  ),
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (p.description != null && p.description!.isNotEmpty) ...[
                          Text(
                            p.description!,
                            style: ShelfdTypography.sans(13, color: c.secondaryInk),
                          ),
                          const SizedBox(height: AppTokens.space4),
                        ],
                        if (p.hasAuth) ...[
                          _buildAuthSection(c, p.auth!),
                          const SizedBox(height: AppTokens.space5),
                        ],
                        if (p.hasConfigSchema) ...[
                          Text(
                            'Configuration',
                            style: ShelfdTypography.serif(18, color: c.ink),
                          ),
                          const SizedBox(height: AppTokens.space3),
                          SchemaForm(
                            schema: p.configSchema!,
                            initialValues: _initialConfig,
                            secretFieldsSet: _secretFieldsSet,
                            enabled: !_savingConfig,
                            onChanged: (next) => _draftConfig = next,
                          ),
                          const SizedBox(height: AppTokens.space4),
                          Align(
                            alignment: Alignment.centerRight,
                            child: ShelfdPrimaryButton(
                              label: 'Save Configuration',
                              icon: Icons.save_outlined,
                              loading: _savingConfig,
                              onPressed: _saveConfig,
                            ),
                          ),
                        ] else if (!p.hasAuth)
                          Text(
                            'This plugin has no configurable settings.',
                            style: ShelfdTypography.sans(14, color: c.mutedInk),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAuthSection(ShelfdColors c, PluginAuthSpec spec) {
    final status = _authStatus;
    final linked = status?.linked ?? false;

    return Container(
      padding: const EdgeInsets.all(AppTokens.space4),
      decoration: BoxDecoration(
        color: c.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  spec.title ?? 'Account Connection',
                  style: ShelfdTypography.serif(17, color: c.ink),
                ),
              ),
              StatusBadge(
                label: linked ? 'Linked' : 'Not Linked',
                kind: linked ? ShelfdBannerKind.success : ShelfdBannerKind.warning,
              ),
            ],
          ),
          if (spec.description != null && spec.description!.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space1),
            Text(
              spec.description!,
              style: ShelfdTypography.sans(12, color: c.mutedInk),
            ),
          ],
          if (status?.accountLabel != null && status!.accountLabel!.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space2),
            Text(
              'Account: ${status.accountLabel}',
              style: ShelfdTypography.mono(12, color: c.secondaryInk),
            ),
          ],
          if (status?.authError != null && status!.authError!.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space2),
            ShelfdInlineBanner(
              kind: ShelfdBannerKind.error,
              message: status.authError!,
            ),
          ],
          const SizedBox(height: AppTokens.space3),
          if (linked)
            Wrap(
              spacing: AppTokens.space2,
              runSpacing: AppTokens.space2,
              children: [
                ShelfdSecondaryButton(
                  label: 'Test Connection',
                  icon: Icons.verified_outlined,
                  onPressed: _authBusy ? null : _testConnection,
                ),
                ShelfdDangerButton(
                  label: 'Disconnect',
                  icon: Icons.link_off_rounded,
                  onPressed: _authBusy ? null : _disconnectAuth,
                ),
              ],
            ),
          if (spec.supportsOAuthPkce) ...[
            if (linked) const SizedBox(height: AppTokens.space3),
            ShelfdPrimaryButton(
              label: linked ? 'Reconnect via OAuth' : 'Authorize with OAuth',
              icon: Icons.open_in_new_rounded,
              loading: _authBusy && !_awaitingPkceCode,
              onPressed: _authBusy ? null : _beginOAuthPkce,
            ),
            if (_awaitingPkceCode) ...[
              const SizedBox(height: AppTokens.space3),
              TextField(
                controller: _pkceCodeCtrl,
                decoration: InputDecoration(
                  labelText: 'Callback code or redirect URL',
                  hintText: 'Paste the ?${spec.callbackParam}=... value',
                ),
                onSubmitted: (_) => _completeOAuthPkce(),
              ),
              const SizedBox(height: AppTokens.space2),
              Align(
                alignment: Alignment.centerRight,
                child: ShelfdPrimaryButton(
                  label: 'Complete Authorization',
                  loading: _authBusy,
                  onPressed: _authBusy ? null : _completeOAuthPkce,
                ),
              ),
            ],
          ],
          if (spec.supportsToken || spec.fields.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space3),
            if (spec.fields.isNotEmpty)
              for (var i = 0; i < spec.fields.length; i++) ...[
                if (i > 0) const SizedBox(height: AppTokens.space3),
                _buildAuthField(spec.fields[i], c),
              ]
            else
              _buildAuthField(
                const PluginAuthFieldSpec(
                  key: 'token',
                  title: 'API Token',
                  secret: true,
                  required: true,
                ),
                c,
              ),
            const SizedBox(height: AppTokens.space3),
            Align(
              alignment: Alignment.centerRight,
              child: ShelfdSecondaryButton(
                label: linked ? 'Update Credentials' : 'Connect Account',
                icon: Icons.key_rounded,
                onPressed: _authBusy ? null : _completeTokenAuth,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAuthField(PluginAuthFieldSpec field, ShelfdColors c) {
    final ctrl =
        _authFieldCtrls.putIfAbsent(field.key, () => TextEditingController());
    final revealed = _revealedAuthFields.contains(field.key);
    return TextField(
      controller: ctrl,
      obscureText: field.secret && !revealed,
      enableSuggestions: !field.secret,
      autocorrect: !field.secret,
      decoration: InputDecoration(
        labelText: field.required ? '${field.title} *' : field.title,
        hintText: field.placeholder,
        helperText: field.description,
        suffixIcon: field.secret
            ? IconButton(
                tooltip: revealed ? 'Hide secret' : 'Show secret',
                icon: Icon(
                  revealed
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                  color: c.secondaryInk,
                ),
                onPressed: () => setState(() {
                  if (!_revealedAuthFields.add(field.key)) {
                    _revealedAuthFields.remove(field.key);
                  }
                }),
              )
            : null,
      ),
    );
  }
}
