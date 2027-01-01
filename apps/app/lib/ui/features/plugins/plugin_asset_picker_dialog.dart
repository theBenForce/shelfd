import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/plugin_forms.dart';
import '../../../platform/files/book_file_picker.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class PluginAssetPickerDialog extends ConsumerStatefulWidget {
  final String pluginName;
  final String actionName;
  final AssetPickerFieldSpec spec;

  const PluginAssetPickerDialog({
    super.key,
    required this.pluginName,
    required this.actionName,
    required this.spec,
  });

  static Future<PluginOptionItem?> show(
    BuildContext context, {
    required String pluginName,
    required String actionName,
    required AssetPickerFieldSpec spec,
  }) {
    return showDialog<PluginOptionItem>(
      context: context,
      builder: (_) => PluginAssetPickerDialog(
        pluginName: pluginName,
        actionName: actionName,
        spec: spec,
      ),
    );
  }

  @override
  ConsumerState<PluginAssetPickerDialog> createState() =>
      _PluginAssetPickerDialogState();
}

class _PluginAssetPickerDialogState
    extends ConsumerState<PluginAssetPickerDialog> {
  final _searchCtrl = TextEditingController();
  String? _activeTab;
  List<PluginOptionItem> _items = const [];
  String? _nextCursor;
  bool _loading = false;
  bool _loadingMore = false;
  bool _uploading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.spec.tabs.isNotEmpty ? widget.spec.tabs.first.id : null;
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _isSearchable {
    if (widget.spec.tabs.isNotEmpty && _activeTab != null) {
      final tab = widget.spec.tabs.where((t) => t.id == _activeTab).firstOrNull;
      if (tab != null) return tab.searchable || widget.spec.searchable;
    }
    return widget.spec.searchable;
  }

  Future<void> _load({bool append = false}) async {
    final source = widget.spec.optionsSource;
    if (source == null || source.isEmpty) {
      setState(() {
        _items = widget.spec.options;
        _nextCursor = null;
      });
      return;
    }

    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
      }
      _error = null;
    });

    try {
      final res = await ref.read(pluginsApiProvider).getActionOptions(
            widget.pluginName,
            widget.actionName,
            source: source,
            query: _searchCtrl.text.trim(),
            cursor: append ? _nextCursor : null,
            tab: _activeTab,
          );
      if (!mounted) return;
      setState(() {
        _items = append ? [..._items, ...res.items] : res.items;
        _nextCursor = res.nextCursor;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _uploadCustomAsset() async {
    try {
      List<int>? bytes;
      String? filename;
      if (kIsWeb) {
        final file = await FilePicker.pickFile();
        if (file == null) return;
        filename = file.name;
        bytes = await file.readAsBytes();
      } else {
        final file = await pickSingleFile();
        if (file == null) return;
        filename = file.name;
        bytes = file.bytes ??
            (file.readBytes != null ? await file.readBytes!() : null);
      }
      if (bytes == null || bytes.isEmpty) {
        setState(() => _error = 'Could not read bytes from selected file.');
        return;
      }
      setState(() {
        _uploading = true;
        _error = null;
      });
      final uploaded = await ref.read(pluginsApiProvider).uploadActionAsset(
            widget.pluginName,
            widget.actionName,
            bytes: bytes,
            filename: filename,
            fields: {'field': widget.spec.key},
          );
      if (!mounted) return;
      Navigator.pop(context, uploaded);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _uploading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.spec.title,
                      style: ShelfdTypography.serif(20, color: c.ink),
                    ),
                  ),
                  if (widget.spec.allowUpload) ...[
                    ShelfdSecondaryButton(
                      label: _uploading ? 'Uploading...' : 'Upload File',
                      icon: Icons.upload_rounded,
                      onPressed: _uploading ? null : _uploadCustomAsset,
                    ),
                    const SizedBox(width: AppTokens.space2),
                  ],
                  IconButton(
                    tooltip: 'Close picker',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              if (widget.spec.tabs.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space3),
                FilterPillsRow<String>(
                  options: [
                    for (final tab in widget.spec.tabs)
                      FilterPillOption(value: tab.id, label: tab.label),
                  ],
                  selected: _activeTab ?? widget.spec.tabs.first.id,
                  onSelected: (next) {
                    setState(() => _activeTab = next);
                    _load();
                  },
                ),
              ],
              if (_isSearchable) ...[
                const SizedBox(height: AppTokens.space3),
                TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search ${widget.spec.title.toLowerCase()}...',
                    suffixIcon: IconButton(
                      tooltip: 'Search options',
                      icon: Icon(Icons.search_rounded, color: c.accentPrimary),
                      onPressed: _loading ? null : () => _load(),
                    ),
                  ),
                  onSubmitted: (_) => _load(),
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
              Expanded(
                child: _loading
                    ? Center(
                        child: CircularProgressIndicator(color: c.accentPrimary),
                      )
                    : _items.isEmpty
                        ? ShelfdEmptyState(
                            icon: Icons.image_search_rounded,
                            title: 'No Assets Found',
                            message: widget.spec.emptyMessage ??
                                'Try another tab or upload a custom asset.',
                          )
                        : ListView.separated(
                            itemCount: _items.length + (_nextCursor != null ? 1 : 0),
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: AppTokens.space2),
                            itemBuilder: (ctx, i) {
                              if (i >= _items.length) {
                                return Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: AppTokens.space2,
                                    ),
                                    child: ShelfdSecondaryButton(
                                      label: _loadingMore
                                          ? 'Loading...'
                                          : 'Load More',
                                      onPressed: _loadingMore
                                          ? null
                                          : () => _load(append: true),
                                    ),
                                  ),
                                );
                              }
                              final item = _items[i];
                              return _OptionTile(
                                item: item,
                                onTap: () => Navigator.pop(context, item),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  final PluginOptionItem item;
  final VoidCallback onTap;

  const _OptionTile({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.containerLow,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              if (item.imageUrl != null && item.imageUrl!.isNotEmpty) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                  child: ShelfdAuthenticatedImage(
                    url: item.imageUrl,
                    width: 44,
                    height: 44,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(width: AppTokens.space3),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ShelfdTypography.sans(
                        14,
                        color: c.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (item.subtitle != null && item.subtitle!.isNotEmpty)
                      Text(
                        item.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(12, color: c.mutedInk),
                      ),
                  ],
                ),
              ),
              if (item.badge != null && item.badge!.isNotEmpty) ...[
                const SizedBox(width: AppTokens.space2),
                StatusBadge(label: item.badge!),
              ] else if (item.count != null) ...[
                const SizedBox(width: AppTokens.space2),
                StatusBadge(label: '${item.count}'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
