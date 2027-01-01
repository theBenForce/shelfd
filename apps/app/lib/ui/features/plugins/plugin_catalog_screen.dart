import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/plugin_forms.dart';
import '../../../domain/plugins.dart';
import '../../../state/plugins_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'plugin_action_dialog.dart';

class PluginCatalogScreen extends ConsumerStatefulWidget {
  const PluginCatalogScreen({super.key});

  @override
  ConsumerState<PluginCatalogScreen> createState() =>
      _PluginCatalogScreenState();
}

class _PluginCatalogScreenState extends ConsumerState<PluginCatalogScreen> {
  final _searchCtrl = TextEditingController();
  bool _autoSelecting = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _ensurePluginSelected(
    List<PluginSummary> catalogPlugins,
    StorefrontState sf,
  ) {
    if (catalogPlugins.isEmpty || _autoSelecting) return;
    final stillValid =
        catalogPlugins.any((p) => p.name == sf.activePlugin);
    if (stillValid) return;
    _autoSelecting = true;
    Future.microtask(() async {
      if (!mounted) return;
      await ref
          .read(storefrontControllerProvider.notifier)
          .selectPlugin(catalogPlugins.first);
      _autoSelecting = false;
    });
  }

  Future<void> _stageSingle(CatalogItem item) async {
    await ref.read(storefrontControllerProvider.notifier).stageItems([
      CatalogStageItemRequest(
        externalId: item.externalId,
        title: item.title,
        preferredFormat:
            item.formats.isNotEmpty ? item.formats.first.format : null,
      ),
    ]);
  }

  Future<void> _stageSelected(StorefrontState sf) async {
    final chosen = sf.items
        .where((item) => sf.selectedIds.contains(item.externalId))
        .map(
          (item) => CatalogStageItemRequest(
            externalId: item.externalId,
            title: item.title,
            preferredFormat:
                item.formats.isNotEmpty ? item.formats.first.format : null,
          ),
        )
        .toList();
    if (chosen.isEmpty) return;
    await ref.read(storefrontControllerProvider.notifier).stageItems(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pluginsState = ref.watch(pluginsControllerProvider);
    final sf = ref.watch(storefrontControllerProvider);
    final catalogPlugins = pluginsState.enabledCatalogPlugins;
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);

    _ensurePluginSelected(catalogPlugins, sf);

    final activePlugin = catalogPlugins
        .where((p) => p.name == sf.activePlugin)
        .firstOrNull;

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop
          ? null
          : ShelfdTopBar(
              title: 'Free Books',
              actions: [
                IconButton(
                  tooltip: 'Refresh catalog',
                  icon: Icon(Icons.refresh_rounded, color: c.secondaryInk),
                  onPressed: activePlugin == null || sf.isLoading
                      ? null
                      : () => ref
                          .read(storefrontControllerProvider.notifier)
                          .load(),
                ),
              ],
            ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Center(
            child: ConstrainedBox(
              constraints:
                  const BoxConstraints(maxWidth: AppTokens.maxLibraryWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (desktop) ...[
                    ShelfdPageHeader(
                      title: 'Free Books',
                      subtitle:
                          'Discover books from enabled storefront and public-domain plugins.',
                      trailing: ShelfdSecondaryButton(
                        label: 'Refresh',
                        icon: Icons.refresh_rounded,
                        onPressed: activePlugin == null || sf.isLoading
                            ? null
                            : () => ref
                                .read(storefrontControllerProvider.notifier)
                                .load(),
                      ),
                    ),
                    const SizedBox(height: AppTokens.space6),
                  ],
                  const PluginJobsBanner(),
                  if (pluginsState.isLoading)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppTokens.space12,
                      ),
                      child: Center(
                        child:
                            CircularProgressIndicator(color: c.accentPrimary),
                      ),
                    )
                  else if (catalogPlugins.isEmpty)
                    ShelfdEmptyState(
                      icon: Icons.explore_outlined,
                      title: 'No Storefronts Enabled',
                      message:
                          'Enable a catalog plugin in Settings to browse and stage free books.',
                      action: ShelfdPrimaryButton(
                        label: 'Open Settings',
                        icon: Icons.settings_outlined,
                        onPressed: () => context.go('/settings'),
                      ),
                    )
                  else ...[
                    _buildControlsCard(c, catalogPlugins, activePlugin, sf),
                    if (sf.errorMessage != null) ...[
                      const SizedBox(height: AppTokens.space4),
                      ShelfdInlineBanner(
                        kind: ShelfdBannerKind.error,
                        message: sf.errorMessage!,
                      ),
                    ],
                    if (sf.lastNotice != null) ...[
                      const SizedBox(height: AppTokens.space4),
                      ShelfdInlineBanner(
                        kind: ShelfdBannerKind.success,
                        message: sf.lastNotice!,
                        action: TextButton(
                          onPressed: () => context.go('/uploads'),
                          child: const Text('View Uploads'),
                        ),
                      ),
                    ],
                    if (sf.selectedIds.isNotEmpty) ...[
                      const SizedBox(height: AppTokens.space4),
                      _buildSelectionBar(c, sf),
                    ],
                    const SizedBox(height: AppTokens.space5),
                    if (sf.isLoading)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppTokens.space12,
                        ),
                        child: Center(
                          child:
                              CircularProgressIndicator(color: c.accentPrimary),
                        ),
                      )
                    else if (sf.items.isEmpty)
                      const ShelfdEmptyState(
                        icon: Icons.menu_book_outlined,
                        title: 'No Catalog Items',
                        message: 'Try a different group, mode, or search term.',
                      )
                    else ...[
                      _buildCatalogGrid(sf.items, sf.selectedIds),
                      if (sf.hasMore) ...[
                        const SizedBox(height: AppTokens.space6),
                        Center(
                          child: ShelfdSecondaryButton(
                            label:
                                sf.isLoadingMore ? 'Loading...' : 'Load More',
                            onPressed: sf.isLoadingMore
                                ? null
                                : () => ref
                                    .read(storefrontControllerProvider.notifier)
                                    .loadMore(),
                          ),
                        ),
                      ],
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildControlsCard(
    ShelfdColors c,
    List<PluginSummary> catalogPlugins,
    PluginSummary? activePlugin,
    StorefrontState sf,
  ) {
    final modes = activePlugin?.resolvedCatalogModes ?? const ['browse'];
    return ShelfdSectionCard(
      padding: const EdgeInsets.all(AppTokens.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (catalogPlugins.length > 1) ...[
            FilterPillsRow<String>(
              options: [
                for (final p in catalogPlugins)
                  FilterPillOption(value: p.name, label: p.displayName),
              ],
              selected: activePlugin?.name ?? catalogPlugins.first.name,
              onSelected: (name) {
                final plugin =
                    catalogPlugins.firstWhere((p) => p.name == name);
                _searchCtrl.clear();
                ref
                    .read(storefrontControllerProvider.notifier)
                    .selectPlugin(plugin);
              },
            ),
            const SizedBox(height: AppTokens.space3),
          ],
          Wrap(
            spacing: AppTokens.space3,
            runSpacing: AppTokens.space3,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (modes.length > 1)
                FilterPillsRow<String>(
                  options: [
                    for (final m in modes)
                      FilterPillOption(
                        value: m,
                        label: m[0].toUpperCase() + m.substring(1),
                      ),
                  ],
                  selected: modes.contains(sf.mode) ? sf.mode : modes.first,
                  onSelected: (mode) => ref
                      .read(storefrontControllerProvider.notifier)
                      .load(mode: mode, clearGroup: true),
                ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: activePlugin?.catalog?.searchHint ??
                        'Search catalog...',
                    suffixIcon: IconButton(
                      tooltip: 'Search catalog',
                      icon: Icon(Icons.search_rounded, color: c.accentPrimary),
                      onPressed: () => ref
                          .read(storefrontControllerProvider.notifier)
                          .load(query: _searchCtrl.text.trim()),
                    ),
                  ),
                  onSubmitted: (q) => ref
                      .read(storefrontControllerProvider.notifier)
                      .load(query: q.trim()),
                ),
              ),
            ],
          ),
          if (sf.groups.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space3),
            FilterPillsRow<String>(
              options: [
                const FilterPillOption(value: '', label: 'All'),
                for (final g in sf.groups)
                  FilterPillOption(
                    value: g.id,
                    label: g.label,
                    count: g.count,
                  ),
              ],
              selected: sf.activeGroup ?? '',
              onSelected: (groupId) => ref
                  .read(storefrontControllerProvider.notifier)
                  .load(
                    group: groupId.isEmpty ? null : groupId,
                    clearGroup: groupId.isEmpty,
                  ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionBar(ShelfdColors c, StorefrontState sf) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space4,
        vertical: AppTokens.space3,
      ),
      decoration: BoxDecoration(
        color: c.accentContainer,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: c.accentPrimary.withValues(alpha: 0.4)),
      ),
      child: Wrap(
        spacing: AppTokens.space3,
        runSpacing: AppTokens.space2,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '${sf.selectedIds.length} book(s) selected',
            style: ShelfdTypography.sans(
              14,
              color: c.accentPrimary,
              weight: FontWeight.w600,
            ),
          ),
          ShelfdPrimaryButton(
            label: 'Stage Selected (${sf.selectedIds.length})',
            icon: Icons.download_rounded,
            onPressed: () => _stageSelected(sf),
          ),
        ],
      ),
    );
  }

  Widget _buildCatalogGrid(List<CatalogItem> items, Set<String> selectedIds) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 1200
            ? 3
            : width >= 720
                ? 2
                : 1;
        final gap = AppTokens.space4;
        final cardWidth = (width - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in items)
              SizedBox(
                width: cardWidth,
                child: _CatalogBookCard(
                  item: item,
                  selected: selectedIds.contains(item.externalId),
                  onToggleSelect: item.isAvailable
                      ? () => ref
                          .read(storefrontControllerProvider.notifier)
                          .toggleSelected(item.externalId)
                      : null,
                  onStage: () => _stageSingle(item),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CatalogBookCard extends StatelessWidget {
  final CatalogItem item;
  final bool selected;
  final VoidCallback? onToggleSelect;
  final VoidCallback onStage;

  const _CatalogBookCard({
    required this.item,
    required this.selected,
    required this.onToggleSelect,
    required this.onStage,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppTokens.space4),
      decoration: BoxDecoration(
        color: selected ? c.accentContainer : c.surface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(
          color: selected ? c.accentPrimary : c.border,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                child: SizedBox(
                  width: 60,
                  height: 90,
                  child: ShelfdAuthenticatedImage(url: item.coverUrl),
                ),
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ShelfdTypography.serif(16, color: c.ink),
                    ),
                    if (item.authors.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.authors.join(', '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(12, color: c.secondaryInk),
                      ),
                    ],
                    const SizedBox(height: AppTokens.space2),
                    Wrap(
                      spacing: AppTokens.space1,
                      runSpacing: AppTokens.space1,
                      children: [
                        for (final fmt in item.formats)
                          FormatBadge(label: fmt.displayLabel),
                      ],
                    ),
                  ],
                ),
              ),
              if (onToggleSelect != null)
                Checkbox(
                  value: selected,
                  activeColor: c.accentPrimary,
                  onChanged: (_) => onToggleSelect?.call(),
                ),
            ],
          ),
          if (item.summary != null && item.summary!.isNotEmpty) ...[
            const SizedBox(height: AppTokens.space3),
            Text(
              item.summary!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: ShelfdTypography.sans(13, color: c.mutedInk),
            ),
          ],
          const SizedBox(height: AppTokens.space3),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              if (item.isInLibrary)
                const StatusBadge(
                  label: 'In Library',
                  kind: ShelfdBannerKind.success,
                )
              else if (item.isStaged)
                const StatusBadge(
                  label: 'Staged',
                  kind: ShelfdBannerKind.warning,
                )
              else
                const SizedBox.shrink(),
              if (item.isInLibrary &&
                  item.bookId != null &&
                  item.bookId!.isNotEmpty)
                ShelfdSecondaryButton(
                  label: 'Open',
                  onPressed: () => context.push('/books/${item.bookId}'),
                )
              else if (item.isStaged)
                ShelfdSecondaryButton(
                  label: 'View Uploads',
                  onPressed: () => context.go('/uploads'),
                )
              else
                ShelfdPrimaryButton(
                  label: 'Stage to Uploads',
                  icon: Icons.add_rounded,
                  onPressed: onStage,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
