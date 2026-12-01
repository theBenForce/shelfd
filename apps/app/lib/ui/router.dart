import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../data/services/storage_service.dart';
import '../data/utils/url_normalizer.dart';
import 'core/app_shell.dart';
import 'features/audiobook/audiobook_player_view.dart';
import 'features/authors/author_detail_view.dart';
import 'features/book_detail/book_detail_view.dart';
import 'features/connect/connect_view.dart';
import 'features/genres/genre_detail_view.dart';
import 'features/library/library_view.dart';
import 'features/plugins/catalog_browser_view.dart';
import 'features/reader/shared/book_reader_dispatcher.dart';
import 'features/search/search_view.dart';
import 'features/series/series_detail_view.dart';
import 'features/settings/settings_view.dart';
import 'features/topics/topic_detail_view.dart';
import 'features/upload/uploads_view.dart';
import 'features/utilities/utilities_view.dart';

GoRouter createRouter({
  required String initialLocation,
  StorageService? storageService,
  Listenable? refreshListenable,
}) {
  return GoRouter(
    initialLocation: initialLocation,
    refreshListenable: refreshListenable,
    redirect: (context, state) {
      if (storageService == null) return null;
      final token = storageService.getAuthToken();
      final hasToken = token != null && token.isNotEmpty;
      final isConnect = state.matchedLocation == '/connect';

      if (!hasToken && !isConnect) {
        final safeRedirect = UrlNormalizer.sanitizeSameOriginRedirect(
          state.uri.toString(),
        );
        if (safeRedirect != null &&
            safeRedirect != '/' &&
            safeRedirect != '/books') {
          return '/connect?redirect=${Uri.encodeComponent(safeRedirect)}';
        }
        return '/connect';
      }
      if (hasToken && isConnect) {
        final safeRedirect = UrlNormalizer.sanitizeSameOriginRedirect(
          state.uri.queryParameters['redirect'],
        );
        return safeRedirect ?? '/books';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/connect',
        builder: (context, state) => const ConnectView(),
      ),
      GoRoute(
        path: '/library',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books$query';
        },
      ),

      // ShellRoute: wraps primary tabs and detail pages in persistent AppShell
      ShellRoute(
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          GoRoute(
            path: '/books',
            builder: (context, state) {
              final filter = state.uri.queryParameters['filter'];
              return LibraryView(
                mode: LibraryViewMode.books,
                initialFilter: filter,
              );
            },
            routes: [
              GoRoute(
                path: ':bookId',
                builder: (context, state) {
                  final bookId = state.pathParameters['bookId'] ?? '';
                  return BookDetailView(
                    bookId: bookId,
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: '/series',
            builder: (context, state) => const LibraryView(
              mode: LibraryViewMode.series,
            ),
            routes: [
              GoRoute(
                path: ':seriesId',
                builder: (context, state) {
                  final seriesId = state.pathParameters['seriesId'] ?? '';
                  final seriesName = state.uri.queryParameters['name'];
                  return SeriesDetailView(
                    seriesId: seriesId,
                    seriesName: seriesName,
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: '/authors',
            builder: (context, state) => const LibraryView(
              mode: LibraryViewMode.authors,
            ),
            routes: [
              GoRoute(
                path: ':authorId',
                builder: (context, state) {
                  final authorId = state.pathParameters['authorId'] ?? '';
                  final authorName = state.uri.queryParameters['name'];
                  return AuthorDetailView(
                    authorId: authorId,
                    authorName: authorName,
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: '/genres',
            builder: (context, state) => const LibraryView(
              mode: LibraryViewMode.genres,
            ),
            routes: [
              GoRoute(
                path: ':genreId',
                builder: (context, state) {
                  final genreId = state.pathParameters['genreId'] ?? '';
                  final genreName = state.uri.queryParameters['name'];
                  return GenreDetailView(
                    genreId: genreId,
                    genreName: genreName,
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: '/topics',
            builder: (context, state) => const LibraryView(
              mode: LibraryViewMode.topics,
            ),
            routes: [
              GoRoute(
                path: ':topicId',
                builder: (context, state) {
                  final topicId = state.pathParameters['topicId'] ?? '';
                  final topicName = state.uri.queryParameters['name'];
                  return TopicDetailView(
                    topicId: topicId,
                    topicName: topicName,
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: '/search',
            builder: (context, state) => const SearchView(),
          ),
          GoRoute(
            path: '/settings',
            builder: (context, state) => SettingsView(
              initialPluginName: state.uri.queryParameters['plugin'],
            ),
          ),
          GoRoute(
            path: '/utilities',
            builder: (context, state) => const UtilitiesView(),
          ),
          GoRoute(
            path: '/uploads',
            builder: (context, state) => const UploadsView(),
          ),
          GoRoute(
            path: '/plugins/catalog',
            builder: (context, state) => CatalogBrowserView(
              initialPlugin: state.uri.queryParameters['plugin'],
            ),
          ),
        ],
      ),

      // Reader fullscreen routes (outside ShellRoute for distraction-free reading)
      GoRoute(
        path: '/books/:bookId/listen',
        builder: (context, state) {
          final bookId = state.pathParameters['bookId'] ?? '';
          return AudiobookPlayerView(
            bookId: bookId,
          );
        },
      ),
      GoRoute(
        path: '/books/:bookId/read',
        builder: (context, state) {
          final bookId = state.pathParameters['bookId'] ?? '';
          final q = state.uri.queryParameters;
          return BookReaderDispatcher(
            bookId: bookId,
            format: q['format'],
            fileId: q['fileId'],
            page: int.tryParse(q['page'] ?? ''),
            chapter: int.tryParse(q['chapter'] ?? ''),
          );
        },
        routes: [
          GoRoute(
            path: ':chapterIdentifier',
            builder: (context, state) {
              final bookId = state.pathParameters['bookId'] ?? '';
              final chapterIdentifier = state.pathParameters['chapterIdentifier'];
              final q = state.uri.queryParameters;
              return BookReaderDispatcher(
                bookId: bookId,
                chapterIdentifier: chapterIdentifier,
                format: q['format'],
                fileId: q['fileId'],
                page: int.tryParse(q['page'] ?? ''),
                chapter: int.tryParse(q['chapter'] ?? ''),
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: '/books/:bookId/:chapterIdentifier',
        builder: (context, state) {
          final bookId = state.pathParameters['bookId'] ?? '';
          final chapterIdentifier = state.pathParameters['chapterIdentifier'];
          final q = state.uri.queryParameters;
          return BookReaderDispatcher(
            bookId: bookId,
            chapterIdentifier: chapterIdentifier == 'read' ? null : chapterIdentifier,
            format: q['format'],
            fileId: q['fileId'],
            page: int.tryParse(q['page'] ?? ''),
            chapter: int.tryParse(q['chapter'] ?? ''),
          );
        },
      ),

      // Author hierarchy with subroutes and redirects
      GoRoute(
        path: '/author',
        redirect: (context, state) => '/authors',
      ),
      GoRoute(
        path: '/author/:authorId',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/authors/${state.pathParameters['authorId']}$query';
        },
      ),

      // Backwards compatibility redirects for legacy /book routes
      GoRoute(
        path: '/book/:bookId',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}$query';
        },
      ),
      GoRoute(
        path: '/book/:bookId/read',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/read$query';
        },
      ),
      GoRoute(
        path: '/book/:bookId/read/:chapterIdentifier',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/read/${state.pathParameters['chapterIdentifier']}$query';
        },
      ),
      GoRoute(
        path: '/book/:bookId/:chapterIdentifier',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/${state.pathParameters['chapterIdentifier']}$query';
        },
      ),

      // Backwards compatibility redirects for legacy /reader routes
      GoRoute(
        path: '/reader/:bookId',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}$query';
        },
      ),
      GoRoute(
        path: '/reader/:bookId/read',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/read$query';
        },
      ),
      GoRoute(
        path: '/reader/:bookId/read/:chapterIdentifier',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/read/${state.pathParameters['chapterIdentifier']}$query';
        },
      ),
      GoRoute(
        path: '/reader/:bookId/:chapterIdentifier',
        redirect: (context, state) {
          final query = state.uri.hasQuery ? '?${state.uri.query}' : '';
          return '/books/${state.pathParameters['bookId']}/${state.pathParameters['chapterIdentifier']}$query';
        },
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Text('Page not found: ${state.uri}'),
      ),
    ),
  );
}
