import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/plugin_forms.dart';
import '../../../domain/plugins.dart';
import '../../../platform/files/file_saver.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'plugin_asset_picker_dialog.dart';
import 'plugin_config_dialog.dart';

Future<void> runPluginOutboundAction(
  BuildContext context,
  WidgetRef ref, {
  required PluginSummary plugin,
  required PluginActionDef action,
  required PluginActionTarget target,
}) async {
  try {
    PluginActionResult? result;
    if (action.isForm) {
      result = await showDialog<PluginActionResult>(
        context: context,
        builder: (_) => PluginActionDialog(
          plugin: plugin,
          action: action,
          target: target,
        ),
      );
      if (result == null) return;
    } else {
      result = await ref
          .read(pluginsApiProvider)
          .invokeAction(plugin.name, action.name, target: target);
    }

    if (!context.mounted) return;
    await _handleActionResult(context, ref, result);
  } catch (e) {
    if (context.mounted) {
      showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
    }
  }
}

Future<void> _handleActionResult(
  BuildContext context,
  WidgetRef ref,
  PluginActionResult result,
) async {
  if (result.isClientHandoff) {
    final downloadPath = result.downloadApiPath;
    if (downloadPath != null && downloadPath.isNotEmpty) {
      final bytes =
          await ref.read(readerApiProvider).getApiDownloadBytes(downloadPath);
      await saveDownloadedFile(
        bytes,
        result.fileName ?? 'shelfd-export',
        mimeType: result.mimeType,
      );
    }
    final launchUrl = result.openUrl ?? result.externalUrl;
    if (launchUrl != null && launchUrl.isNotEmpty) {
      await openExternalUrl(launchUrl);
    }
    if (context.mounted) {
      showShelfdToast(
        context,
        result.message ?? 'File prepared for download.',
        kind: ShelfdBannerKind.success,
      );
    }
    return;
  }

  if (result.isJobStarted) {
    if (context.mounted) {
      showShelfdToast(
        context,
        result.message ?? 'Plugin job started in the background.',
        kind: ShelfdBannerKind.info,
      );
    }
    return;
  }

  final external = result.openUrl ?? result.externalUrl;
  if (external != null && external.isNotEmpty) {
    await openExternalUrl(external);
  }
  if (context.mounted) {
    showShelfdToast(
      context,
      result.message ?? 'Action completed.',
      kind: ShelfdBannerKind.success,
    );
  }
}

class PluginActionDialog extends ConsumerStatefulWidget {
  final PluginSummary plugin;
  final PluginActionDef action;
  final PluginActionTarget target;

  const PluginActionDialog({
    super.key,
    required this.plugin,
    required this.action,
    required this.target,
  });

  @override
  ConsumerState<PluginActionDialog> createState() => _PluginActionDialogState();
}

class _PluginActionDialogState extends ConsumerState<PluginActionDialog> {
  bool _loading = true;
  bool _submitting = false;
  String? _error;
  PluginActionFormSpec? _spec;

  final Map<String, dynamic> _values = {};
  final Map<String, PluginOptionItem> _selectedAssets = {};
  final Map<String, TextEditingController> _textCtrls = {};
  final Map<String, List<PluginOptionItem>> _remoteItems = {};
  final Map<String, String?> _remoteCursors = {};
  final Map<String, bool> _remoteLoading = {};
  final Map<String, TextEditingController> _remoteSearchCtrls = {};
  final Map<String, Map<String, String>> _entryOverrides = {};
  bool _overridesExpanded = false;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    for (final c in _textCtrls.values) {
      c.dispose();
    }
    for (final c in _remoteSearchCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _prepare() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final spec = await ref.read(pluginsApiProvider).prepareAction(
            widget.plugin.name,
            widget.action.name,
            target: widget.target,
          );
      if (!mounted) return;
      _values.clear();
      for (final field in spec.fields) {
        if (field.defaultValue != null) {
          _values[field.key] = field.defaultValue;
        } else if (field is BooleanFieldSpec) {
          _values[field.key] = false;
        } else if (field is SegmentedFieldSpec && field.options.isNotEmpty) {
          _values[field.key] = field.options.first.value;
        }
        if (field is TextFieldSpec) {
          _textCtrls[field.key] = TextEditingController(
            text: field.defaultValue?.toString() ?? '',
          );
        }
        if (field is RemoteSelectFieldSpec) {
          _remoteSearchCtrls[field.key] = TextEditingController();
          _remoteItems[field.key] = field.options;
          if (field.optionsSource != null && field.optionsSource!.isNotEmpty) {
            Future.microtask(() => _loadRemoteOptions(field));
          }
        }
      }
      setState(() {
        _spec = spec;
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

  Future<void> _loadRemoteOptions(
    RemoteSelectFieldSpec field, {
    bool append = false,
  }) async {
    final source = field.optionsSource;
    if (source == null || source.isEmpty) return;
    setState(() => _remoteLoading[field.key] = true);
    try {
      final res = await ref.read(pluginsApiProvider).getActionOptions(
            widget.plugin.name,
            widget.action.name,
            source: source,
            query: _remoteSearchCtrls[field.key]?.text.trim(),
            cursor: append ? _remoteCursors[field.key] : null,
          );
      if (!mounted) return;
      setState(() {
        _remoteItems[field.key] = append
            ? [...(_remoteItems[field.key] ?? const []), ...res.items]
            : res.items;
        _remoteCursors[field.key] = res.nextCursor;
        _remoteLoading[field.key] = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _remoteLoading[field.key] = false;
      });
    }
  }

  Future<void> _submit() async {
    final spec = _spec;
    if (spec == null) return;
    for (final field in spec.fields) {
      if (!field.isVisible(_values) || !field.required) continue;
      final val = _values[field.key];
      if (val == null || (val is String && val.trim().isEmpty)) {
        setState(() => _error = '${field.title} is required.');
        return;
      }
    }

    final payload = <String, dynamic>{};
    for (final field in spec.fields) {
      if (!field.isVisible(_values)) continue;
      if (_values.containsKey(field.key)) payload[field.key] = _values[field.key];
      if (field is AssetPickerFieldSpec && field.perEntryOverride) {
        final ovKey = field.overrideKey ?? '${field.key}_overrides';
        final ov = _entryOverrides[field.key];
        if (ov != null && ov.isNotEmpty) payload[ovKey] = ov;
      }
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await ref.read(pluginsApiProvider).invokeAction(
            widget.plugin.name,
            widget.action.name,
            target: widget.target,
            inputs: payload,
          );
      if (!mounted) return;
      Navigator.pop(context, res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final spec = _spec;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 740),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      spec?.title ?? widget.action.title,
                      style: ShelfdTypography.serif(21, color: c.ink),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close dialog',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              if (spec?.description != null && spec!.description!.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space1),
                Text(
                  spec.description!,
                  style: ShelfdTypography.sans(13, color: c.mutedInk),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: AppTokens.space3),
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _error!,
                  onDismiss: () => setState(() => _error = null),
                ),
              ],
              const SizedBox(height: AppTokens.space4),
              if (_loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppTokens.space8),
                  child: Center(
                    child: CircularProgressIndicator(color: c.accentPrimary),
                  ),
                )
              else if (spec != null) ...[
                if (spec.authRequired) ...[
                  ShelfdInlineBanner(
                    kind: ShelfdBannerKind.warning,
                    message: spec.authMessage ??
                        'Connect your account in plugin settings to continue.',
                    action: TextButton(
                      onPressed: () async {
                        await PluginConfigDialog.show(context, widget.plugin);
                        if (mounted) _prepare();
                      },
                      child: const Text('Configure'),
                    ),
                  ),
                  const SizedBox(height: AppTokens.space4),
                ],
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final field in spec.fields)
                          if (field.isVisible(_values)) ...[
                            _buildField(c, spec, field),
                            const SizedBox(height: AppTokens.space4),
                          ],
                      ],
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _submitting ? null : () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: AppTokens.space2),
                    ShelfdPrimaryButton(
                      label: spec.submitLabel ?? 'Run Action',
                      loading: _submitting,
                      onPressed: spec.authRequired ? null : _submit,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildField(
    ShelfdColors c,
    PluginActionFormSpec spec,
    PluginInputFieldSpec field,
  ) {
    final label = field.required ? '${field.title} *' : field.title;
    return switch (field) {
      TextFieldSpec() => TextField(
          controller: _textCtrls.putIfAbsent(
            field.key,
            () => TextEditingController(text: field.defaultValue?.toString() ?? ''),
          ),
          obscureText: field.kind == 'password',
          maxLines: field.kind == 'textarea' ? 4 : 1,
          keyboardType: (field.kind == 'number' || field.kind == 'integer')
              ? TextInputType.numberWithOptions(decimal: field.kind == 'number')
              : TextInputType.text,
          decoration: InputDecoration(
            labelText: label,
            hintText: field.placeholder,
            helperText: field.description,
          ),
          onChanged: (v) => setState(() {
            _values[field.key] = field.kind == 'integer'
                ? int.tryParse(v.trim())
                : field.kind == 'number'
                    ? double.tryParse(v.trim())
                    : v;
          }),
        ),
      BooleanFieldSpec() => Container(
          decoration: BoxDecoration(
            color: c.containerLow,
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(color: c.border),
          ),
          child: SwitchListTile(
            value: _values[field.key] == true,
            title: Text(label, style: ShelfdTypography.sans(14, color: c.ink)),
            subtitle: field.description != null
                ? Text(
                    field.description!,
                    style: ShelfdTypography.sans(12, color: c.mutedInk),
                  )
                : null,
            onChanged: (v) => setState(() => _values[field.key] = v),
          ),
        ),
      SelectFieldSpec() => DropdownButtonFormField<String>(
          initialValue: field.options
                  .any((o) => o.value == _values[field.key]?.toString())
              ? _values[field.key]?.toString()
              : null,
          decoration: InputDecoration(
            labelText: label,
            helperText: field.description,
          ),
          items: [
            for (final opt in field.options)
              DropdownMenuItem(value: opt.value, child: Text(opt.label)),
          ],
          onChanged: (v) => setState(() => _values[field.key] = v),
        ),
      SegmentedFieldSpec() => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: ShelfdTypography.sans(13, color: c.ink, weight: FontWeight.w600),
            ),
            if (field.description != null)
              Text(
                field.description!,
                style: ShelfdTypography.sans(12, color: c.mutedInk),
              ),
            const SizedBox(height: AppTokens.space2),
            if (field.options.isNotEmpty)
              FilterPillsRow<String>(
                options: [
                  for (final opt in field.options)
                    FilterPillOption(value: opt.value, label: opt.label),
                ],
                selected: _values[field.key]?.toString() ?? field.options.first.value,
                onSelected: (v) => setState(() => _values[field.key] = v),
              ),
          ],
        ),
      RemoteSelectFieldSpec() => _buildRemoteSelect(c, field, label),
      AssetPickerFieldSpec() => _buildAssetPicker(c, spec, field, label),
    };
  }

  Widget _buildRemoteSelect(
    ShelfdColors c,
    RemoteSelectFieldSpec field,
    String label,
  ) {
    final items = _remoteItems[field.key] ?? const [];
    final isLoading = _remoteLoading[field.key] ?? false;
    final cursor = _remoteCursors[field.key];
    final current = _values[field.key]?.toString();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: ShelfdTypography.sans(13, color: c.ink, weight: FontWeight.w600),
        ),
        if (field.searchable) ...[
          const SizedBox(height: AppTokens.space2),
          TextField(
            controller: _remoteSearchCtrls.putIfAbsent(
              field.key,
              () => TextEditingController(),
            ),
            decoration: InputDecoration(
              hintText: field.placeholder ?? 'Search options...',
              suffixIcon: IconButton(
                tooltip: 'Search options',
                icon: Icon(Icons.search_rounded, color: c.accentPrimary),
                onPressed: isLoading ? null : () => _loadRemoteOptions(field),
              ),
            ),
            onSubmitted: (_) => _loadRemoteOptions(field),
          ),
        ],
        const SizedBox(height: AppTokens.space2),
        if (isLoading && items.isEmpty)
          const LinearProgressIndicator()
        else if (items.isEmpty)
          Text(
            field.emptyMessage ?? 'No options available.',
            style: ShelfdTypography.sans(12, color: c.mutedInk),
          )
        else
          DropdownButtonFormField<String>(
            initialValue: items.any((o) => o.value == current) ? current : null,
            decoration: InputDecoration(helperText: field.description),
            items: [
              for (final opt in items)
                DropdownMenuItem(value: opt.value, child: Text(opt.label)),
            ],
            onChanged: (v) => setState(() => _values[field.key] = v),
          ),
        if (cursor != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: isLoading
                  ? null
                  : () => _loadRemoteOptions(field, append: true),
              child: const Text('Load more options'),
            ),
          ),
      ],
    );
  }

  Widget _buildAssetPicker(
    ShelfdColors c,
    PluginActionFormSpec spec,
    AssetPickerFieldSpec field,
    String label,
  ) {
    final chosen = _selectedAssets[field.key];
    final overrides = _entryOverrides[field.key] ?? const {};
    return Container(
      padding: const EdgeInsets.all(AppTokens.space3),
      decoration: BoxDecoration(
        color: c.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: ShelfdTypography.sans(
                        13,
                        color: c.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      chosen?.label ?? 'None selected',
                      style: ShelfdTypography.sans(12, color: c.mutedInk),
                    ),
                  ],
                ),
              ),
              ShelfdSecondaryButton(
                label: chosen == null ? 'Choose' : 'Change',
                onPressed: () async {
                  final picked = await PluginAssetPickerDialog.show(
                    context,
                    pluginName: widget.plugin.name,
                    actionName: widget.action.name,
                    spec: field,
                  );
                  if (picked != null && mounted) {
                    setState(() {
                      _selectedAssets[field.key] = picked;
                      _values[field.key] = picked.value;
                    });
                  }
                },
              ),
            ],
          ),
          if (field.perEntryOverride && spec.entries.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space2),
            TextButton.icon(
              onPressed: () =>
                  setState(() => _overridesExpanded = !_overridesExpanded),
              icon: Icon(
                _overridesExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18,
              ),
              label: Text(
                '${field.overrideLabel ?? 'Per-item overrides'} (${overrides.length})',
              ),
            ),
            if (_overridesExpanded)
              for (final entry in spec.entries)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    entry.title,
                    style: ShelfdTypography.sans(13, color: c.ink),
                  ),
                  subtitle: Text(
                    overrides[entry.id] ?? 'Uses default',
                    style: ShelfdTypography.sans(11, color: c.mutedInk),
                  ),
                  trailing: TextButton(
                    onPressed: () async {
                      final picked = await PluginAssetPickerDialog.show(
                        context,
                        pluginName: widget.plugin.name,
                        actionName: widget.action.name,
                        spec: field,
                      );
                      if (picked != null && mounted) {
                        setState(() {
                          final map = Map<String, String>.of(
                            _entryOverrides[field.key] ?? const {},
                          );
                          map[entry.id] = picked.value;
                          _entryOverrides[field.key] = map;
                        });
                      }
                    },
                    child: const Text('Set'),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

class PluginJobsBanner extends ConsumerStatefulWidget {
  const PluginJobsBanner({super.key});

  @override
  ConsumerState<PluginJobsBanner> createState() => _PluginJobsBannerState();
}

class _PluginJobsBannerState extends ConsumerState<PluginJobsBanner> {
  List<PluginJob> _jobs = const [];
  Timer? _pollTimer;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadJobs);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  bool _isActive(PluginJob job) =>
      job.status == 'queued' || job.status == 'running';

  Future<void> _loadJobs() async {
    if (_fetching || !mounted) return;
    _fetching = true;
    try {
      final jobs = await ref.read(pluginsApiProvider).listPluginJobs();
      if (!mounted) return;
      setState(() => _jobs = jobs);
      if (jobs.any(_isActive)) {
        _pollTimer ??= Timer.periodic(
          const Duration(seconds: 3),
          (_) => _loadJobs(),
        );
      } else {
        _pollTimer?.cancel();
        _pollTimer = null;
      }
    } catch (_) {
      _pollTimer?.cancel();
      _pollTimer = null;
    } finally {
      _fetching = false;
    }
  }

  Future<void> _dismiss(String jobId) async {
    setState(() => _jobs = _jobs.where((j) => j.id != jobId).toList());
    try {
      await ref.read(pluginsApiProvider).dismissPluginJob(jobId);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_jobs.isEmpty) return const SizedBox.shrink();
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTokens.space4),
      child: ShelfdSectionCard(
        title: 'Plugin Jobs',
        icon: Icons.extension_outlined,
        padding: const EdgeInsets.all(AppTokens.space4),
        child: Column(
          children: [
            for (var i = 0; i < _jobs.length; i++) ...[
              if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space3),
              _PluginJobRow(
                job: _jobs[i],
                isActive: _isActive(_jobs[i]),
                onDismiss: () => _dismiss(_jobs[i].id),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PluginJobRow extends StatelessWidget {
  final PluginJob job;
  final bool isActive;
  final VoidCallback onDismiss;

  const _PluginJobRow({
    required this.job,
    required this.isActive,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fraction = job.total > 1
        ? (job.current / job.total).clamp(0.0, 1.0)
        : (job.itemProgressPct > 0
            ? (job.itemProgressPct / 100.0).clamp(0.0, 1.0)
            : null);
    final badgeKind = job.status == 'failed'
        ? ShelfdBannerKind.error
        : job.status == 'completed'
            ? ShelfdBannerKind.success
            : ShelfdBannerKind.info;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      job.title.isNotEmpty ? job.title : job.action,
                      style: ShelfdTypography.sans(
                        13,
                        color: c.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space2),
                  StatusBadge(label: job.status.toUpperCase(), kind: badgeKind),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                job.error ?? job.message ?? job.itemTitle ?? job.plugin,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ShelfdTypography.sans(12, color: c.mutedInk),
              ),
              if (isActive) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: fraction, color: c.accentPrimary),
              ],
            ],
          ),
        ),
        if (!isActive)
          IconButton(
            tooltip: 'Dismiss plugin job',
            icon: Icon(Icons.close_rounded, size: 18, color: c.mutedInk),
            onPressed: onDismiss,
          ),
      ],
    );
  }
}
