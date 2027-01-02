import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/book.dart';
import '../domain/catalog.dart';
import 'activity_controller.dart';
import 'book_store.dart';
import 'session_controller.dart';

class CatalogState {
  final CatalogFilterTab activeTab;
  final String searchQuery;
  final List<Book> books;
  final int totalBooks;
  final int currentPage;
  final bool hasMore;
  final bool isLoading;
  final bool isLoadingMore;
  final List<Author> authors;
  final List<Series> series;
  final List<Genre> genres;
  final List<Topic> topics;
  final String? errorMessage;

  const CatalogState({
    this.activeTab = CatalogFilterTab.all,
    this.searchQuery = '',
    this.books = const [],
    this.totalBooks = 0,
    this.currentPage = 1,
    this.hasMore = false,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.authors = const [],
    this.series = const [],
    this.genres = const [],
    this.topics = const [],
    this.errorMessage,
  });

  List<Book> get filteredBooks {
    final parsed = ParsedLibraryQuery.parse(searchQuery);
    final byQuery =
        parsed.hasFilter ? books.where(parsed.matchesBook).toList() : books;
    if (activeTab == CatalogFilterTab.unread) {
      return byQuery.where((b) => b.readingProgress < 0.99).toList();
    }
    return byQuery;
  }

  CatalogState copyWith({
    CatalogFilterTab? activeTab,
    String? searchQuery,
    List<Book>? books,
    int? totalBooks,
    int? currentPage,
    bool? hasMore,
    bool? isLoading,
    bool? isLoadingMore,
    List<Author>? authors,
    List<Series>? series,
    List<Genre>? genres,
    List<Topic>? topics,
    String? errorMessage,
    bool clearError = false,
  }) {
    return CatalogState(
      activeTab: activeTab ?? this.activeTab,
      searchQuery: searchQuery ?? this.searchQuery,
      books: books ?? this.books,
      totalBooks: totalBooks ?? this.totalBooks,
      currentPage: currentPage ?? this.currentPage,
      hasMore: hasMore ?? this.hasMore,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      authors: authors ?? this.authors,
      series: series ?? this.series,
      genres: genres ?? this.genres,
      topics: topics ?? this.topics,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class CatalogController extends Notifier<CatalogState> {
  static const int pageSize = 24;
  int _requestSeq = 0;

  @override
  CatalogState build() {
    ref.watch(activeScopeKeyProvider);
    final isAuth =
        ref.watch(authSessionProvider.select((s) => s.isAuthenticated));
    ref.listen<int>(
      activityControllerProvider.select((s) => s.catalogRevision),
      (prev, next) {
        if (prev != null && next != prev && isAuth) unawaited(refresh());
      },
    );
    if (!isAuth) return const CatalogState();
    ref.onDispose(() => ++_requestSeq);
    Future.microtask(() {
      if (ref.mounted) unawaited(refresh());
    });
    return const CatalogState(isLoading: true);
  }

  Future<void> refresh({bool includeFacets = true}) async {
    if (!ref.mounted) return;
    final seq = ++_requestSeq;
    final api = ref.read(catalogApiProvider);
    final parsed = ParsedLibraryQuery.parse(state.searchQuery);
    state = state.copyWith(isLoading: true, clearError: true);

    try {
      final booksFuture = api.listBooks(
        page: 1,
        perPage: pageSize,
        authorName: parsed.authorQuery,
        genreName: parsed.genreQuery,
        topicName: parsed.topicQuery,
        search: parsed.titleQuery.isNotEmpty ? parsed.titleQuery : null,
      );
      final facetsFuture = includeFacets
          ? Future.wait([
              api.listAuthors().catchError((_) => state.authors),
              api.listSeries().catchError((_) => state.series),
              api.listGenres().catchError((_) => state.genres),
              api.listTopics().catchError((_) => state.topics),
            ])
          : null;

      final page = await booksFuture;
      final facets = facetsFuture != null ? await facetsFuture : null;
      if (!ref.mounted || seq != _requestSeq) return;
      ref.read(bookStoreProvider.notifier).upsertAll(page.books);

      state = state.copyWith(
        books: page.books,
        totalBooks: page.total,
        currentPage: page.page,
        hasMore: page.hasMore,
        isLoading: false,
        authors: facets != null ? facets[0] as List<Author> : state.authors,
        series: facets != null ? facets[1] as List<Series> : state.series,
        genres: facets != null ? facets[2] as List<Genre> : state.genres,
        topics: facets != null ? facets[3] as List<Topic> : state.topics,
      );

      if (state.activeTab == CatalogFilterTab.unread) {
        await _ensureUnreadFilled(seq);
      }
    } catch (e) {
      if (!ref.mounted || seq != _requestSeq) return;
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  Future<void> _ensureUnreadFilled(int seq) async {
    var safety = 0;
    while (ref.mounted &&
        seq == _requestSeq &&
        state.hasMore &&
        state.filteredBooks.length < 12 &&
        safety < 5) {
      safety++;
      await loadMore();
    }
  }

  Future<void> loadMore() async {
    if (!ref.mounted || state.isLoading || state.isLoadingMore || !state.hasMore) return;
    final seq = _requestSeq;
    final api = ref.read(catalogApiProvider);
    final parsed = ParsedLibraryQuery.parse(state.searchQuery);
    state = state.copyWith(isLoadingMore: true);
    try {
      final next = await api.listBooks(
        page: state.currentPage + 1,
        perPage: pageSize,
        authorName: parsed.authorQuery,
        genreName: parsed.genreQuery,
        topicName: parsed.topicQuery,
        search: parsed.titleQuery.isNotEmpty ? parsed.titleQuery : null,
      );
      if (!ref.mounted || seq != _requestSeq) return;
      ref.read(bookStoreProvider.notifier).upsertAll(next.books);
      final seen = <String>{for (final b in state.books) b.id};
      final merged = [
        ...state.books,
        for (final b in next.books)
          if (seen.add(b.id)) b,
      ];
      state = state.copyWith(
        books: merged,
        totalBooks: next.total,
        currentPage: next.page,
        hasMore: next.hasMore,
        isLoadingMore: false,
      );
    } catch (_) {
      if (!ref.mounted || seq != _requestSeq) return;
      state = state.copyWith(isLoadingMore: false);
    }
  }

  Future<void> setTab(CatalogFilterTab tab) async {
    state = state.copyWith(activeTab: tab);
    if (tab == CatalogFilterTab.unread) {
      await _ensureUnreadFilled(_requestSeq);
    }
  }

  Future<void> setSearchQuery(String query) async {
    state = state.copyWith(searchQuery: query);
    await refresh(includeFacets: false);
  }
}

final catalogControllerProvider =
    NotifierProvider<CatalogController, CatalogState>(CatalogController.new);

class FacetDetailData {
  final CatalogFacet facet;
  final List<Book> books;

  const FacetDetailData({required this.facet, required this.books});
}

typedef FacetDetailArgs = ({FacetKind kind, String id});

final facetDetailProvider = FutureProvider.autoDispose
    .family<FacetDetailData, FacetDetailArgs>((ref, args) async {
  final api = ref.watch(catalogApiProvider);
  final books = <Book>[];
  var page = 1;
  var hasMore = true;

  CatalogFacet? facet;
  if (args.kind == FacetKind.series) {
    final s = await api.getSeries(args.id);
    facet = CatalogFacet.fromSeries(s);
  } else if (args.kind == FacetKind.author) {
    final list = await api.listAuthors();
    final match = list.where((a) => a.id == args.id).firstOrNull;
    if (match != null) facet = CatalogFacet.fromAuthor(match);
  } else if (args.kind == FacetKind.genre) {
    final list = await api.listGenres();
    final match = list.where((g) => g.id == args.id).firstOrNull;
    if (match != null) facet = CatalogFacet.fromGenre(match);
  } else {
    final list = await api.listTopics();
    final match = list.where((t) => t.id == args.id).firstOrNull;
    if (match != null) facet = CatalogFacet.fromTopic(match);
  }

  while (hasMore && page <= 20) {
    final res = await api.listBooks(
      page: page,
      perPage: 100,
      seriesId: args.kind == FacetKind.series ? args.id : null,
      authorId: args.kind == FacetKind.author ? args.id : null,
      genreId: args.kind == FacetKind.genre ? args.id : null,
      topicId: args.kind == FacetKind.topic ? args.id : null,
    );
    books.addAll(res.books);
    hasMore = res.hasMore;
    page++;
  }

  ref.read(bookStoreProvider.notifier).upsertAll(books);
  if (args.kind == FacetKind.series) books.sort(compareSeriesBooks);

  return FacetDetailData(
    facet: facet ??
        CatalogFacet(
          kind: args.kind,
          id: args.id,
          name: args.id,
          bookCount: books.length,
        ),
    books: books,
  );
});
