import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../domain/catalog.dart';
import '../domain/plugins.dart';
import '../platform/network/url_normalizer.dart';
import '../state/plugins_controller.dart';
import '../state/session_controller.dart';
import 'design/primitives.dart';
import 'design/shell.dart';
import 'features/audiobook/audiobook_player_screen.dart';
import 'features/audiobook/mini_player_bar.dart';
import 'features/book_detail/book_detail_screen.dart';
import 'features/catalog/catalog_screen.dart';
import 'features/catalog/facet_detail_screen.dart';
import 'features/connect/connect_screen.dart';
import 'features/plugins/plugin_action_dialog.dart';
import 'features/plugins/plugin_catalog_screen.dart';
import 'features/reader/reader_shell.dart';
import 'features/search/search_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/uploads/uploads_screen.dart';
import 'features/utilities/utilities_screen.dart';

final routerRefreshProvider = Provider<ValueNotifier<int>>((ref) {
  final notifier = ValueNotifier<int>(0);
  ref.listen(
    authSessionProvider.select((s) => (s.isAuthenticated, s.isLoading)),
    (_, _) => notifier.value++,
  );
  ref.onDispose(notifier.dispose);
  return notifier;
});

String _preserveQuery(String basePath, Uri uri) {
  if (uri.queryParameters.isEmpty) return basePath;
  return Uri(path: basePath, queryParameters: uri.queryParameters).toString();
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final refresh = ref.watch(routerRefreshProvider);

  return GoRouter(
    initialLocation: '/books',
    refreshListenable: refresh,
    redirect: (context, state) {
      final session = ref.read(authSessionProvider);
      final loc = state.matchedLocation;
      final isConnect = loc == '/connect';

      if (session.isLoading) return null;

      if (!session.isAuthenticated && !isConnect) {
        final next =
            UrlNormalizer.sanitizeSameOriginRedirect(state.uri.toString());
        if (next != null && next != '/connect') {
          return Uri(path: '/connect', queryParameters: {'next': next})
              .toString();
        }
        return '/connect';
      }

      if (session.isAuthenticated && isConnect) {
        final next = UrlNormalizer.sanitizeSameOriginRedirect(
          state.uri.queryParameters['next'],
        );
        return next ?? '/books';
      }

      if (loc == '/') return _preserveQuery('/books', state.uri);
      if (loc == '/library') return _preserveQuery('/books', state.uri);
      if (loc == '/free-books') {
        return _preserveQuery('/plugins/catalog', state.uri);
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/connect',
        builder: (_, _) => const ConnectScreen(),
      ),
      ShellRoute(
        builder: (context, state, child) => ShelfdAppShell(
          location: state.uri.toString(),
          miniPlayer: const MiniPlayerBar(),
          child: child,
        ),
        routes: [
          GoRoute(
            path: '/books',
            builder: (_, _) => const CatalogScreen(),
          ),
          GoRoute(
            path: '/series/:id',
            builder: (_, state) => _SeriesFacetRoute(
              seriesId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/authors/:id',
            builder: (_, state) => FacetDetailScreen(
              kind: FacetKind.author,
              facetId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/genres/:id',
            builder: (_, state) => FacetDetailScreen(
              kind: FacetKind.genre,
              facetId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/topics/:id',
            builder: (_, state) => FacetDetailScreen(
              kind: FacetKind.topic,
              facetId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/books/:id',
            builder: (_, state) => _BookDetailRoute(
              bookId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/search',
            builder: (_, _) => const SearchScreen(),
          ),
          GoRoute(
            path: '/uploads',
            builder: (_, _) => const UploadsScreen(),
          ),
          GoRoute(
            path: '/utilities',
            builder: (_, _) => const UtilitiesScreen(),
          ),
          GoRoute(
            path: '/plugins/catalog',
            builder: (_, _) => const PluginCatalogScreen(),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, _) => const SettingsScreen(),
          ),
        ],
      ),
      GoRoute(
        path: '/books/:id/read',
        builder: (_, state) => ReaderShell(
          bookId: state.pathParameters['id']!,
          formatParam: state.uri.queryParameters['format'],
          initialChapter:
              int.tryParse(state.uri.queryParameters['chapter'] ?? ''),
          initialPage: int.tryParse(state.uri.queryParameters['page'] ?? ''),
        ),
      ),
      GoRoute(
        path: '/books/:id/read/:chapterIdentifier',
        builder: (_, state) => ReaderShell(
          bookId: state.pathParameters['id']!,
          formatParam: state.uri.queryParameters['format'],
          initialChapter:
              int.tryParse(state.pathParameters['chapterIdentifier'] ?? ''),
          initialPage: int.tryParse(state.uri.queryParameters['page'] ?? ''),
        ),
      ),
      GoRoute(
        path: '/books/:id/listen',
        builder: (_, state) => AudiobookPlayerScreen(
          bookId: state.pathParameters['id']!,
        ),
      ),
    ],
  );
});

class _BookDetailRoute extends ConsumerWidget {
  final String bookId;

  const _BookDetailRoute({required this.bookId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plugins = ref.watch(
      pluginsControllerProvider.select((s) => s.enabledActionPlugins),
    );
    return BookDetailScreen(
      bookId: bookId,
      headerBanner: const PluginJobsBanner(),
      pluginActionsBuilder: (ctx, book) {
        final entries = <PopupMenuEntry<VoidCallback>>[];
        for (final plugin in plugins) {
          for (final action in plugin.actions) {
            if (!action.matchesTarget(
              'book',
              hasEpub: book.hasReadableEpub,
              hasAudio: book.hasAudio,
            )) {
              continue;
            }
            entries.add(
              PopupMenuItem<VoidCallback>(
                value: () => unawaited(
                  runPluginOutboundAction(
                    ctx,
                    ref,
                    plugin: plugin,
                    action: action,
                    target: PluginActionTarget(
                      type: 'book',
                      id: book.id,
                      title: book.title,
                    ),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.extension_outlined, size: 18),
                    const SizedBox(width: 10),
                    Text(action.title),
                  ],
                ),
              ),
            );
          }
        }
        return entries;
      },
    );
  }
}

class _SeriesFacetRoute extends ConsumerWidget {
  final String seriesId;

  const _SeriesFacetRoute({required this.seriesId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plugins = ref.watch(
      pluginsControllerProvider.select((s) => s.enabledActionPlugins),
    );
    return FacetDetailScreen(
      kind: FacetKind.series,
      facetId: seriesId,
      seriesActionsBuilder: (ctx, facet, books) {
        final hasEpub = books.any((b) => b.hasReadableEpub);
        final hasAudio = books.any((b) => b.hasAudio);
        final matching = <(PluginSummary, PluginActionDef)>[];
        for (final plugin in plugins) {
          for (final action in plugin.actions) {
            if (action.matchesTarget(
              'series',
              hasEpub: hasEpub,
              hasAudio: hasAudio,
            )) {
              matching.add((plugin, action));
            }
          }
        }
        if (matching.isEmpty) return const SizedBox.shrink();
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (plugin, action) in matching)
              ShelfdSecondaryButton(
                label: action.title,
                icon: Icons.extension_outlined,
                onPressed: () => unawaited(
                  runPluginOutboundAction(
                    ctx,
                    ref,
                    plugin: plugin,
                    action: action,
                    target: PluginActionTarget(
                      type: 'series',
                      id: facet.id,
                      title: facet.name,
                      bookIds: books.map((b) => b.id).toList(),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
