import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/plugin_forms.dart';
import '../domain/plugins.dart';
import 'session_controller.dart';

class PluginsState {
  final List<PluginSummary> plugins;
  final bool isLoading;
  final bool isBusy;
  final String? errorMessage;
  final String? lastNotice;

  const PluginsState({
    this.plugins = const [],
    this.isLoading = false,
    this.isBusy = false,
    this.errorMessage,
    this.lastNotice,
  });

  List<PluginSummary> get enabledCatalogPlugins =>
      plugins.where((p) => p.enabled && p.hasCatalog).toList(growable: false);

  List<PluginSummary> get enabledActionPlugins =>
      plugins.where((p) => p.enabled && p.hasActions).toList(growable: false);

  PluginsState copyWith({
    List<PluginSummary>? plugins,
    bool? isLoading,
    bool? isBusy,
    String? errorMessage,
    bool clearError = false,
    String? lastNotice,
    bool clearNotice = false,
  }) {
    return PluginsState(
      plugins: plugins ?? this.plugins,
      isLoading: isLoading ?? this.isLoading,
      isBusy: isBusy ?? this.isBusy,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastNotice: clearNotice ? null : (lastNotice ?? this.lastNotice),
    );
  }
}

class PluginsController extends Notifier<PluginsState> {
  @override
  PluginsState build() {
    ref.watch(activeScopeKeyProvider);
    final isAuth =
        ref.watch(authSessionProvider.select((s) => s.isAuthenticated));
    if (!isAuth) return const PluginsState();
    Future.microtask(() {
      if (ref.mounted) unawaited(refresh());
    });
    return const PluginsState(isLoading: true);
  }

  Future<void> refresh() async {
    if (!ref.mounted) return;
    try {
      final list = await ref.read(pluginsApiProvider).listPlugins();
      if (!ref.mounted) return;
      state = state.copyWith(plugins: list, isLoading: false, clearError: true);
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  Future<void> discover() async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final list = await ref.read(pluginsApiProvider).discoverPlugins();
      if (!ref.mounted) return;
      state = state.copyWith(plugins: list, isBusy: false, lastNotice: 'Plugins refreshed.');
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(isBusy: false, errorMessage: e.toString());
    }
  }

  Future<PluginInstallResult> installZip(List<int> bytes, String filename) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final res = await ref
          .read(pluginsApiProvider)
          .installPluginZip(bytes: bytes, filename: filename);
      if (!ref.mounted) return res;
      await refresh();
      if (!ref.mounted) return res;
      state = state.copyWith(
        isBusy: false,
        lastNotice: 'Installed ${res.plugin.displayName} ${res.plugin.version}.',
      );
      return res;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false, errorMessage: e.toString());
      }
      rethrow;
    }
  }

  Future<PluginInstallResult> updateZip(
    String name,
    List<int> bytes,
    String filename,
  ) async {
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final res = await ref
          .read(pluginsApiProvider)
          .updatePluginZip(name, bytes: bytes, filename: filename);
      if (!ref.mounted) return res;
      await refresh();
      if (!ref.mounted) return res;
      state = state.copyWith(
        isBusy: false,
        lastNotice: 'Updated ${res.plugin.displayName} to ${res.plugin.version}.',
      );
      return res;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false, errorMessage: e.toString());
      }
      rethrow;
    }
  }

  Future<void> setEnabled(String name, bool enabled) async {
    final updated =
        await ref.read(pluginsApiProvider).setPluginEnabled(name, enabled);
    if (!ref.mounted) return;
    state = state.copyWith(
      plugins: [
        for (final p in state.plugins)
          if (p.name == name) updated else p,
      ],
    );
  }
}

final pluginsControllerProvider =
    NotifierProvider<PluginsController, PluginsState>(PluginsController.new);

class StorefrontState {
  final String? activePlugin;
  final String mode;
  final String query;
  final String? activeGroup;
  final List<CatalogGroup> groups;
  final List<CatalogItem> items;
  final String? nextCursor;
  final bool isLoading;
  final bool isLoadingMore;
  final Set<String> selectedIds;
  final String? errorMessage;
  final String? lastNotice;

  const StorefrontState({
    this.activePlugin,
    this.mode = 'browse',
    this.query = '',
    this.activeGroup,
    this.groups = const [],
    this.items = const [],
    this.nextCursor,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.selectedIds = const {},
    this.errorMessage,
    this.lastNotice,
  });

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;

  StorefrontState copyWith({
    String? activePlugin,
    String? mode,
    String? query,
    String? activeGroup,
    bool clearGroup = false,
    List<CatalogGroup>? groups,
    List<CatalogItem>? items,
    String? nextCursor,
    bool clearCursor = false,
    bool? isLoading,
    bool? isLoadingMore,
    Set<String>? selectedIds,
    String? errorMessage,
    bool clearError = false,
    String? lastNotice,
    bool clearNotice = false,
  }) {
    return StorefrontState(
      activePlugin: activePlugin ?? this.activePlugin,
      mode: mode ?? this.mode,
      query: query ?? this.query,
      activeGroup: clearGroup ? null : (activeGroup ?? this.activeGroup),
      groups: groups ?? this.groups,
      items: items ?? this.items,
      nextCursor: clearCursor ? null : (nextCursor ?? this.nextCursor),
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      selectedIds: selectedIds ?? this.selectedIds,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastNotice: clearNotice ? null : (lastNotice ?? this.lastNotice),
    );
  }
}

class StorefrontController extends Notifier<StorefrontState> {
  int _seq = 0;

  @override
  StorefrontState build() {
    ref.watch(activeScopeKeyProvider);
    ref.onDispose(() => ++_seq);
    return const StorefrontState();
  }

  Future<void> selectPlugin(PluginSummary plugin) async {
    final modes = plugin.resolvedCatalogModes;
    state = StorefrontState(
      activePlugin: plugin.name,
      mode: modes.isNotEmpty ? modes.first : 'browse',
    );
    await load();
  }

  Future<void> load({String? mode, String? query, String? group, bool clearGroup = false}) async {
    final plugin = state.activePlugin;
    if (plugin == null || plugin.isEmpty) return;
    final nextMode = mode ?? state.mode;
    final nextQuery = query ?? state.query;
    final nextGroup = clearGroup ? null : (group ?? state.activeGroup);
    final seq = ++_seq;

    state = state.copyWith(
      mode: nextMode,
      query: nextQuery,
      activeGroup: nextGroup,
      clearGroup: clearGroup,
      isLoading: true,
      clearError: true,
      clearNotice: true,
      selectedIds: const {},
    );
    try {
      final page = await ref.read(pluginsApiProvider).getCatalog(
            plugin,
            mode: nextMode,
            query: nextQuery,
            group: nextGroup,
          );
      if (!ref.mounted || seq != _seq) return;
      state = state.copyWith(
        groups: page.groups.isNotEmpty ? page.groups : state.groups,
        items: page.items,
        nextCursor: page.nextCursor,
        clearCursor: page.nextCursor == null,
        isLoading: false,
      );
    } catch (e) {
      if (!ref.mounted || seq != _seq) return;
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  Future<void> loadMore() async {
    final plugin = state.activePlugin;
    final cursor = state.nextCursor;
    if (plugin == null || cursor == null || state.isLoading || state.isLoadingMore) {
      return;
    }
    final seq = _seq;
    state = state.copyWith(isLoadingMore: true);
    try {
      final page = await ref.read(pluginsApiProvider).getCatalog(
            plugin,
            mode: state.mode,
            query: state.query,
            group: state.activeGroup,
            cursor: cursor,
          );
      if (!ref.mounted || seq != _seq) return;
      state = state.copyWith(
        items: [...state.items, ...page.items],
        nextCursor: page.nextCursor,
        clearCursor: page.nextCursor == null,
        isLoadingMore: false,
      );
    } catch (_) {
      if (!ref.mounted || seq != _seq) return;
      state = state.copyWith(isLoadingMore: false);
    }
  }

  void toggleSelected(String externalId) {
    final next = Set<String>.of(state.selectedIds);
    if (!next.add(externalId)) next.remove(externalId);
    state = state.copyWith(selectedIds: next);
  }

  Future<CatalogStageResult?> stageItems(List<CatalogStageItemRequest> items) async {
    final plugin = state.activePlugin;
    if (plugin == null || items.isEmpty) return null;
    try {
      final res =
          await ref.read(pluginsApiProvider).stageCatalogItems(plugin, items);
      if (!ref.mounted) return res;
      final stagedByExt = {
        for (final r in res.results)
          if (!r.isFailed) r.externalId: r,
      };
      state = state.copyWith(
        selectedIds: const {},
        items: [
          for (final item in state.items)
            if (stagedByExt.containsKey(item.externalId))
              item.copyWith(
                status: 'staged',
                uploadJobId: stagedByExt[item.externalId]!.uploadJobId,
              )
            else
              item,
        ],
        lastNotice: res.message ??
            (res.isAsync
                ? 'Queued ${items.length} item(s) for staging.'
                : 'Staged ${stagedByExt.length} item(s) in Uploads.'),
      );
      return res;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: e.toString());
      }
      return null;
    }
  }
}

final storefrontControllerProvider =
    NotifierProvider<StorefrontController, StorefrontState>(
  StorefrontController.new,
);
