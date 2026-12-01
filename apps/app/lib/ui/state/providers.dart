import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/author.dart';
import '../../data/models/book.dart';
import '../../data/models/book_chat.dart';
import '../../data/models/genre.dart';
import '../../data/models/highlight.dart';
import '../../data/models/queue_status.dart';
import '../../data/models/recap.dart';
import '../../data/models/search_result.dart';
import '../../data/models/series.dart';
import '../../data/models/synoptic.dart';
import '../../data/models/topic.dart';
import '../../data/models/user.dart';
import '../../data/repositories/auth_repository.dart';
import '../../data/repositories/audio_repository.dart';
import '../../data/repositories/book_repository.dart';
import '../../data/repositories/reader_repository.dart';
import '../../data/services/api_service.dart';
import '../../data/services/storage_service.dart';
import '../../data/utils/connect_diagnostics.dart';
import '../../platform/pdf_cache.dart';
import '../../platform/qr_scanner_service.dart';
import '../core/theme.dart';
import '../features/library/library_query_parser.dart';
import '../features/reader/html_view.dart';
import 'audio_player_provider.dart';
import 'audio_player_state.dart';
import 'background_jobs_provider.dart';
import 'cast_provider.dart';
import 'plugins_provider.dart';
export 'audio_player_provider.dart';
export 'audio_player_state.dart';
export 'background_jobs_provider.dart';
export 'cast_provider.dart';
export 'duplicate_books_provider.dart';
export 'plugins_provider.dart';
export 'readalong_pip_provider.dart';
export 'upload_provider.dart';

String resolveDefaultServerUrl() {
  if (kIsWeb) {
    if ((Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1') && Uri.base.port != 8080) {
      return 'http://localhost:8080';
    }
    return Uri.base.origin;
  }
  if (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS) {
    return '';
  }
  return 'http://localhost:8080';
}

// Service & Repository Providers
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('Must override sharedPreferencesProvider');
});

final storageServiceProvider = Provider<StorageService>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return StorageService(prefs);
});

final qrScannerServiceProvider = Provider<QrScannerService>((ref) {
  final service = QrScannerService();
  ref.onDispose(service.dispose);
  return service;
});

final authRefreshListenableProvider = Provider<ValueNotifier<int>>((ref) {
  final notifier = ValueNotifier<int>(0);
  ref.onDispose(notifier.dispose);
  return notifier;
});

final unauthorizedSignalProvider = Provider<ValueNotifier<int>>((ref) {
  final signal = ValueNotifier<int>(0);
  ref.onDispose(signal.dispose);
  return signal;
});

class SessionCredentialsNotifier
    extends Notifier<({String serverUrl, String? token})> {
  @override
  ({String serverUrl, String? token}) build() {
    final storage = ref.watch(storageServiceProvider);
    return (
      serverUrl: storage.getServerUrl() ?? resolveDefaultServerUrl(),
      token: storage.getAuthToken(),
    );
  }

  void update({
    String? serverUrl,
    String? token,
    bool clearToken = false,
  }) {
    state = (
      serverUrl: serverUrl ?? state.serverUrl,
      token: clearToken ? null : (token ?? state.token),
    );
  }
}

final sessionCredentialsProvider = NotifierProvider<
    SessionCredentialsNotifier, ({String serverUrl, String? token})>(
  SessionCredentialsNotifier.new,
);

final apiServiceProvider = Provider<ApiService>((ref) {
  final storage = ref.watch(storageServiceProvider);
  final creds = ref.watch(sessionCredentialsProvider);
  final unauthorizedSignal = ref.watch(unauthorizedSignalProvider);
  final serverUrl = creds.serverUrl.isNotEmpty
      ? creds.serverUrl
      : (storage.getServerUrl() ?? resolveDefaultServerUrl());
  final token = creds.token ?? storage.getAuthToken();
  return ApiService(
    baseUrl: serverUrl,
    token: token,
    onUnauthorized: () {
      unauthorizedSignal.value++;
    },
  );
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    apiService: ref.watch(apiServiceProvider),
    storageService: ref.watch(storageServiceProvider),
  );
});

final bookRepositoryProvider = Provider<BookRepository>((ref) {
  return BookRepository(
    apiService: ref.watch(apiServiceProvider),
    storageService: ref.watch(storageServiceProvider),
  );
});

final readerRepositoryProvider = Provider<ReaderRepository>((ref) {
  return ReaderRepository(
    apiService: ref.watch(apiServiceProvider),
    storageService: ref.watch(storageServiceProvider),
  );
});

final audioRepositoryProvider = Provider<AudioRepository>((ref) {
  return AudioRepository(
    apiService: ref.watch(apiServiceProvider),
    storageService: ref.watch(storageServiceProvider),
  );
});

// Auth State
class AuthState {
  final User? user;
  final bool isLoading;
  final String? error;
  final ConnectDiagnostic? diagnostic;
  final String? serverUrl;
  final String? token;

  const AuthState({
    this.user,
    this.isLoading = false,
    this.error,
    this.diagnostic,
    this.serverUrl,
    this.token,
  });

  bool get isAuthenticated => user != null;

  AuthState copyWith({
    User? user,
    bool? isLoading,
    String? error,
    ConnectDiagnostic? diagnostic,
    String? serverUrl,
    String? token,
    bool clearUser = false,
    bool clearError = false,
    bool clearDiagnostic = false,
    bool clearToken = false,
  }) {
    return AuthState(
      user: clearUser ? null : (user ?? this.user),
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : error,
      diagnostic: clearDiagnostic ? null : (diagnostic ?? this.diagnostic),
      serverUrl: serverUrl ?? this.serverUrl,
      token: clearToken ? null : (token ?? this.token),
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  bool _handlingUnauthorized = false;

  @override
  AuthState build() {
    final storage = ref.watch(storageServiceProvider);
    final unauthorizedSignal = ref.watch(unauthorizedSignalProvider);
    void onUnauthorizedSignal() {
      Future.microtask(handleUnauthorized);
    }

    unauthorizedSignal.addListener(onUnauthorizedSignal);
    ref.onDispose(() {
      unauthorizedSignal.removeListener(onUnauthorizedSignal);
    });

    final url = storage.getServerUrl() ?? resolveDefaultServerUrl();
    final token = storage.getAuthToken();
    return AuthState(serverUrl: url, token: token);
  }

  Future<void> checkAuth() async {
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      clearDiagnostic: true,
    );
    final authRepo = ref.read(authRepositoryProvider);
    final storage = ref.read(storageServiceProvider);
    try {
      final isAuthed = await authRepo.checkInitialAuth();
      if (isAuthed) {
        final savedUsername = storage.getSavedUsername() ?? 'Connected';
        final savedUserId = storage.getSavedUserId();
        final savedUrl = storage.getServerUrl() ?? state.serverUrl ?? '';
        final savedToken = storage.getAuthToken();
        ref.read(sessionCredentialsProvider.notifier).update(
              serverUrl: savedUrl,
              token: savedToken,
            );
        state = state.copyWith(
          user: User(
            id: (savedUserId != null && savedUserId.isNotEmpty)
                ? savedUserId
                : 'current',
            username: savedUsername,
            role: 'user',
          ),
          isLoading: false,
          serverUrl: savedUrl,
          token: savedToken,
          clearError: true,
          clearDiagnostic: true,
        );
      } else {
        final savedUrl = storage.getServerUrl() ?? state.serverUrl ?? '';
        ref.read(sessionCredentialsProvider.notifier).update(
              serverUrl: savedUrl,
              clearToken: true,
            );
        state = state.copyWith(
          clearUser: true,
          clearToken: true,
          isLoading: false,
          serverUrl: savedUrl,
        );
        ref.read(authRefreshListenableProvider).value++;
      }
    } catch (e) {
      final diag = ConnectDiagnostics.fromError(e, serverUrl: state.serverUrl);
      state = state.copyWith(
        clearUser: true,
        isLoading: false,
        error: diag.message,
        diagnostic: diag,
      );
    }
  }

  Future<bool> login(String serverUrl, String username, String password) async {
    final storage = ref.read(storageServiceProvider);
    final fallbackUrl = storage.getServerUrl() ?? resolveDefaultServerUrl();
    final effectiveUrl = serverUrl.trim().isNotEmpty ? serverUrl.trim() : fallbackUrl;
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      clearDiagnostic: true,
      serverUrl: effectiveUrl,
    );
    final authRepo = ref.read(authRepositoryProvider);
    try {
      String? deviceName;
      if (!kIsWeb) {
        deviceName = await ref.read(qrScannerServiceProvider).getDeviceTokenLabel();
      }
      final user = await authRepo.login(
        effectiveUrl,
        username,
        password,
        deviceName: deviceName,
      );
      final normalizedSavedUrl = storage.getServerUrl() ?? effectiveUrl;
      final savedToken = storage.getAuthToken();
      ref.read(sessionCredentialsProvider.notifier).update(
            serverUrl: normalizedSavedUrl,
            token: savedToken,
          );
      state = state.copyWith(
        user: user,
        isLoading: false,
        serverUrl: normalizedSavedUrl,
        token: savedToken,
        clearError: true,
        clearDiagnostic: true,
      );
      ref.read(authRefreshListenableProvider).value++;
      ref.invalidate(queueProvider);
      return true;
    } catch (e) {
      final diag = ConnectDiagnostics.fromError(e, serverUrl: effectiveUrl);
      state = state.copyWith(
        clearUser: true,
        isLoading: false,
        error: diag.message,
        diagnostic: diag,
      );
      return false;
    }
  }

  Future<bool> pairWithQrUri(
    String rawUri, {
    bool rejectLoopback = true,
  }) async {
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      clearDiagnostic: true,
    );
    final authRepo = ref.read(authRepositoryProvider);
    final qrService = ref.read(qrScannerServiceProvider);
    final storage = ref.read(storageServiceProvider);
    try {
      final deviceLabel = await qrService.getDeviceTokenLabel();
      final user = await authRepo.pairWithUri(
        rawUri,
        deviceName: deviceLabel,
        rejectLoopback: rejectLoopback,
      );
      final savedUrl = storage.getServerUrl() ?? state.serverUrl ?? '';
      final savedToken = storage.getAuthToken();
      ref.read(sessionCredentialsProvider.notifier).update(
            serverUrl: savedUrl,
            token: savedToken,
          );
      state = state.copyWith(
        user: user,
        isLoading: false,
        serverUrl: savedUrl,
        token: savedToken,
        clearError: true,
        clearDiagnostic: true,
      );
      ref.read(authRefreshListenableProvider).value++;
      ref.invalidate(queueProvider);
      return true;
    } catch (e) {
      final diag = ConnectDiagnostics.fromError(e, serverUrl: state.serverUrl);
      state = state.copyWith(
        clearUser: true,
        isLoading: false,
        error: diag.message,
        diagnostic: diag,
      );
      return false;
    }
  }

  Future<void> changePassword(String currentPassword, String newPassword) async {
    final authRepo = ref.read(authRepositoryProvider);
    await authRepo.changePassword(currentPassword, newPassword);
  }

  Future<void> handleUnauthorized() async {
    if (_handlingUnauthorized) return;
    final storage = ref.read(storageServiceProvider);
    final currentToken = state.token ?? storage.getAuthToken();
    if (currentToken == null || currentToken.isEmpty) {
      return;
    }
    _handlingUnauthorized = true;
    try {
      try {
        if (ref.read(audioPlayerProvider).status != AudioPlaybackStatus.idle) {
          await ref.read(audioPlayerProvider.notifier).stop();
        }
      } catch (_) {}
      try {
        await clearHtmlAuthCookies();
      } catch (_) {}
      await storage.clearAuthToken();
      try {
        await purgePdfDiskCache();
      } catch (_) {}
      ref.read(apiServiceProvider).updateConnection(newToken: '');
      ref.read(sessionCredentialsProvider.notifier).update(clearToken: true);
      state = state.copyWith(
        clearUser: true,
        clearToken: true,
        isLoading: false,
        error: 'Session expired or revoked. Sign in again.',
      );
      ref.read(authRefreshListenableProvider).value++;
    } finally {
      _handlingUnauthorized = false;
    }
  }

  Future<void> logout({bool clearServerUrl = false}) async {
    try {
      if (ref.read(audioPlayerProvider).status != AudioPlaybackStatus.idle) {
        await ref.read(audioPlayerProvider.notifier).stop();
      }
    } catch (_) {}
    final authRepo = ref.read(authRepositoryProvider);
    await authRepo.logout(clearServerUrl: clearServerUrl);
    try {
      await purgePdfDiskCache();
    } catch (_) {}
    final storage = ref.read(storageServiceProvider);
    final nextServerUrl = clearServerUrl
        ? resolveDefaultServerUrl()
        : (storage.getServerUrl() ?? state.serverUrl ?? resolveDefaultServerUrl());
    ref.read(sessionCredentialsProvider.notifier).update(
          serverUrl: nextServerUrl,
          clearToken: true,
        );
    state = AuthState(
      user: null,
      isLoading: false,
      serverUrl: nextServerUrl,
      token: null,
    );
    ref.read(authRefreshListenableProvider).value++;
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);

// Polymorphic Library Grid Item Hierarchy
sealed class LibraryGridItem {
  String get id;
  String get displayName;
  String? get subtitle;
  String? get imageUrl;
  int? get bookCount;
}

class BookGridItem extends LibraryGridItem {
  final Book book;

  BookGridItem(this.book);

  @override
  String get id => book.id;

  @override
  String get displayName => book.title;

  @override
  String? get subtitle => book.authorDisplay;

  @override
  String? get imageUrl => book.coverUrl;

  @override
  int? get bookCount => null;
}

class SeriesGridItem extends LibraryGridItem {
  final Series series;

  SeriesGridItem(this.series);

  @override
  String get id => series.id;

  @override
  String get displayName => series.name;

  @override
  String? get subtitle => 'Series';

  @override
  String? get imageUrl => series.coverUrl;

  @override
  int? get bookCount => series.bookCount;
}

class AuthorGridItem extends LibraryGridItem {
  final Author author;

  AuthorGridItem(this.author);

  @override
  String get id => author.id;

  @override
  String get displayName => author.name;

  @override
  String? get subtitle => 'Author';

  @override
  String? get imageUrl => author.photoUrl;

  @override
  int? get bookCount => author.bookCount;
}

class GenreGridItem extends LibraryGridItem {
  final Genre genre;

  GenreGridItem(this.genre);

  @override
  String get id => genre.id;

  @override
  String get displayName => genre.name;

  @override
  String? get subtitle => 'Genre';

  @override
  String? get imageUrl => null;

  @override
  int? get bookCount => genre.bookCount > 0 ? genre.bookCount : null;
}

class TopicGridItem extends LibraryGridItem {
  final Topic topic;

  TopicGridItem(this.topic);

  @override
  String get id => topic.id;

  @override
  String get displayName => topic.name;

  @override
  String? get subtitle => 'Topic';

  @override
  String? get imageUrl => null;

  @override
  int? get bookCount => topic.bookCount > 0 ? topic.bookCount : null;
}

// Library State
class LibraryState {
  final List<Book> books;
  final List<Author> authors;
  final List<Genre> genres;
  final List<Topic> topics;
  final List<Series> series;
  final String activeFilter; // 'all', 'series', 'authors', 'genres', 'topics', 'unread'
  final String searchQuery;
  final bool isLoading;
  final bool isLoadingMore;
  final bool hasMore;
  final int currentPage;
  final int totalBooks;
  final String? error;

  const LibraryState({
    this.books = const [],
    this.authors = const [],
    this.genres = const [],
    this.topics = const [],
    this.series = const [],
    this.activeFilter = 'all',
    this.searchQuery = '',
    this.isLoading = false,
    this.isLoadingMore = false,
    this.hasMore = true,
    this.currentPage = 1,
    this.totalBooks = 0,
    this.error,
  });

  List<LibraryGridItem> get groupedBookItems {
    // If a search query is active, return individual matching books directly so results are not hidden in series cards
    if (searchQuery.trim().isNotEmpty) {
      final items = filteredBooks.map((b) => BookGridItem(b)).toList();
      items.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
      return items;
    }

    final List<LibraryGridItem> items = [];
    final Map<String, List<Book>> seriesBooksMap = {};
    final List<Book> standaloneBooks = [];

    for (final book in filteredBooks) {
      if (book.series != null && book.series!.id.isNotEmpty) {
        seriesBooksMap.putIfAbsent(book.series!.id, () => []).add(book);
      } else {
        standaloneBooks.add(book);
      }
    }

    for (final book in standaloneBooks) {
      items.add(BookGridItem(book));
    }

    final seriesById = {for (final s in series) s.id: s};

    for (final entry in seriesBooksMap.entries) {
      final sId = entry.key;
      final bList = entry.value;
      final existingSeries = seriesById[sId];
      final firstCover = bList.where((b) => b.coverUrl != null && b.coverUrl!.isNotEmpty).firstOrNull?.coverUrl;
      final seriesObj = Series(
        id: sId,
        name: existingSeries?.name ?? bList.first.series!.name,
        coverUrl: (existingSeries?.coverUrl != null && existingSeries!.coverUrl!.isNotEmpty)
            ? existingSeries.coverUrl
            : firstCover,
        bookCount: existingSeries != null && existingSeries.bookCount > 0 ? existingSeries.bookCount : bList.length,
      );
      items.add(SeriesGridItem(seriesObj));
    }

    items.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    return items;
  }

  List<SeriesGridItem> get seriesGridItems {
    var list = filteredSeries;
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((s) => s.name.toLowerCase().contains(q)).toList();
    }
    return list.map((s) => SeriesGridItem(s)).toList();
  }

  List<AuthorGridItem> get authorGridItems {
    var list = filteredAuthors;
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((a) => a.name.toLowerCase().contains(q)).toList();
    }
    return list.map((a) => AuthorGridItem(a)).toList();
  }

  List<GenreGridItem> get genreGridItems {
    var list = filteredGenres;
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((g) => g.name.toLowerCase().contains(q)).toList();
    }
    return list.map((g) => GenreGridItem(g)).toList();
  }

  List<TopicGridItem> get topicGridItems {
    var list = filteredTopics;
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((t) => t.name.toLowerCase().contains(q)).toList();
    }
    return list.map((t) => TopicGridItem(t)).toList();
  }

  List<Book> get filteredBooks {
    List<Book> list;
    switch (activeFilter) {
      case 'unread':
        list = books.where((b) => b.readingProgress < 1.0).toList();
        break;
      case 'series':
        list = books.where((b) => b.series != null).toList();
        break;
      default:
        list = books.toList();
        break;
    }

    if (searchQuery.trim().isNotEmpty) {
      final parsed = ParsedLibraryQuery.parse(searchQuery);
      list = list.where((b) => parsed.matchesBook(b)).toList();
    }

    list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  List<Series> get filteredSeries {
    final withBooks = series.where((s) => s.bookCount > 0).toList();
    final list = withBooks.isNotEmpty ? withBooks : series.toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<Author> get filteredAuthors {
    final withBooks = authors.where((a) => a.bookCount > 0).toList();
    final list = withBooks.isNotEmpty ? withBooks : authors.toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<Genre> get filteredGenres {
    final withBooks = genres.where((g) => g.bookCount > 0).toList();
    final list = withBooks.isNotEmpty ? withBooks : genres.toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<Topic> get filteredTopics {
    final withBooks = topics.where((t) => t.bookCount > 0).toList();
    final list = withBooks.isNotEmpty ? withBooks : topics.toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  LibraryState copyWith({
    List<Book>? books,
    List<Author>? authors,
    List<Genre>? genres,
    List<Topic>? topics,
    List<Series>? series,
    String? activeFilter,
    String? searchQuery,
    bool? isLoading,
    bool? isLoadingMore,
    bool? hasMore,
    int? currentPage,
    int? totalBooks,
    String? error,
  }) {
    return LibraryState(
      books: books ?? this.books,
      authors: authors ?? this.authors,
      genres: genres ?? this.genres,
      topics: topics ?? this.topics,
      series: series ?? this.series,
      activeFilter: activeFilter ?? this.activeFilter,
      searchQuery: searchQuery ?? this.searchQuery,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
      currentPage: currentPage ?? this.currentPage,
      totalBooks: totalBooks ?? this.totalBooks,
      error: error,
    );
  }
}

class LibraryNotifier extends Notifier<LibraryState> {
  static const int pageSize = 24;
  Timer? _searchDebounceTimer;

  @override
  LibraryState build() {
    ref.onDispose(() {
      _searchDebounceTimer?.cancel();
    });
    return const LibraryState();
  }

  Future<void> loadLibrary({bool refresh = false}) async {
    state = state.copyWith(
      isLoading: true,
      error: null,
      currentPage: 1,
      hasMore: true,
      books: refresh ? const [] : state.books,
    );
    final bookRepo = ref.read(bookRepositoryProvider);
    try {
      final parsed = ParsedLibraryQuery.parse(state.searchQuery);
      final pageData = await bookRepo.getBooksPage(
        page: 1,
        perPage: pageSize,
        search: parsed.titleQuery.isNotEmpty ? parsed.titleQuery : null,
        authorName: parsed.authorQuery,
        genreName: parsed.genreQuery,
        topicName: parsed.topicQuery,
      );
      final authors = await bookRepo.getAuthors();
      final genres = await bookRepo.getGenres();
      final topics = await bookRepo.getTopics();
      final series = await bookRepo.getSeries();
      final hasMore = pageData.books.length < pageData.total;

      state = state.copyWith(
        books: pageData.books,
        authors: authors,
        genres: genres,
        topics: topics,
        series: series,
        totalBooks: pageData.total,
        currentPage: 1,
        hasMore: hasMore,
        isLoading: false,
      );
    } catch (e) {
      if (e is ApiException && e.statusCode == 401) {
        await ref.read(authProvider.notifier).handleUnauthorized();
      }
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> loadMoreBooks() async {
    if (state.isLoading || state.isLoadingMore || !state.hasMore) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    final bookRepo = ref.read(bookRepositoryProvider);
    final nextPage = state.currentPage + 1;
    try {
      final parsed = ParsedLibraryQuery.parse(state.searchQuery);
      final pageData = await bookRepo.getBooksPage(
        page: nextPage,
        perPage: pageSize,
        search: parsed.titleQuery.isNotEmpty ? parsed.titleQuery : null,
        authorName: parsed.authorQuery,
        genreName: parsed.genreQuery,
        topicName: parsed.topicQuery,
      );
      final seen = <String>{for (final b in state.books) b.id};
      final dedupedNew = pageData.books.where((b) => seen.add(b.id)).toList();
      final combinedBooks = [...state.books, ...dedupedNew];
      final hasMore = combinedBooks.length < pageData.total && pageData.books.isNotEmpty;

      state = state.copyWith(
        books: combinedBooks,
        totalBooks: pageData.total,
        currentPage: nextPage,
        hasMore: hasMore,
        isLoadingMore: false,
      );
    } catch (e) {
      state = state.copyWith(isLoadingMore: false, error: e.toString());
    }
  }

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query);
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () {
      loadLibrary();
    });
  }

  void setFilter(String filter) {
    state = state.copyWith(activeFilter: filter);
  }

  void addBook(Book book) {
    if (state.books.any((b) => b.id == book.id)) {
      updateBook(book);
      return;
    }

    final updatedBooks = [book, ...state.books];

    // Merge Authors
    final updatedAuthors = List<Author>.from(state.authors);
    for (final author in book.authors) {
      final index = updatedAuthors.indexWhere((a) => a.id == author.id || a.name.toLowerCase() == author.name.toLowerCase());
      if (index >= 0) {
        final existing = updatedAuthors[index];
        updatedAuthors[index] = Author(
          id: existing.id,
          name: existing.name,
          photoUrl: existing.photoUrl,
          bookCount: existing.bookCount + 1,
        );
      } else {
        updatedAuthors.add(Author(
          id: author.id,
          name: author.name,
          photoUrl: author.photoUrl,
          bookCount: 1,
        ));
      }
    }

    // Merge Series
    final updatedSeries = List<Series>.from(state.series);
    if (book.series != null) {
      final s = book.series!;
      final index = updatedSeries.indexWhere((existing) => existing.id == s.id || existing.name.toLowerCase() == s.name.toLowerCase());
      if (index >= 0) {
        final existing = updatedSeries[index];
        updatedSeries[index] = Series(
          id: existing.id,
          name: existing.name,
          coverUrl: existing.coverUrl ?? s.coverUrl,
          bookCount: existing.bookCount + 1,
        );
      } else {
        updatedSeries.add(Series(
          id: s.id,
          name: s.name,
          coverUrl: s.coverUrl ?? book.coverUrl,
          bookCount: 1,
        ));
      }
    }

    // Merge Genres
    final updatedGenres = List<Genre>.from(state.genres);
    for (final genre in book.genres) {
      if (!updatedGenres.any((g) => g.id == genre.id || g.name.toLowerCase() == genre.name.toLowerCase())) {
        updatedGenres.add(genre);
      }
    }

    // Merge Topics
    final updatedTopics = List<Topic>.from(state.topics);
    for (final topic in book.topics) {
      if (!updatedTopics.any((t) => t.id == topic.id || t.name.toLowerCase() == topic.name.toLowerCase())) {
        updatedTopics.add(topic);
      }
    }

    state = state.copyWith(
      books: updatedBooks,
      authors: updatedAuthors,
      series: updatedSeries,
      genres: updatedGenres,
      topics: updatedTopics,
      totalBooks: state.totalBooks + 1,
    );
  }

  void updateBook(Book book) {
    final index = state.books.indexWhere((b) => b.id == book.id);
    if (index < 0) {
      addBook(book);
      return;
    }
    final updatedBooks = List<Book>.from(state.books);
    updatedBooks[index] = book;
    state = state.copyWith(books: updatedBooks);
  }
}

final libraryProvider = NotifierProvider<LibraryNotifier, LibraryState>(LibraryNotifier.new);

// Reader Settings State
class ReaderSettings {
  final ReadingThemeMode themeMode;
  final double fontSize;
  final double lineHeight;
  final bool isSerif;

  const ReaderSettings({
    this.themeMode = ReadingThemeMode.bone,
    this.fontSize = 18.0,
    this.lineHeight = 1.6,
    this.isSerif = true,
  });

  ReaderSettings copyWith({
    ReadingThemeMode? themeMode,
    double? fontSize,
    double? lineHeight,
    bool? isSerif,
  }) {
    return ReaderSettings(
      themeMode: themeMode ?? this.themeMode,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      isSerif: isSerif ?? this.isSerif,
    );
  }
}

class ReaderSettingsNotifier extends Notifier<ReaderSettings> {
  @override
  ReaderSettings build() {
    final storage = ref.watch(storageServiceProvider);
    final modeStr = storage.getThemeMode();
    final mode = ReadingThemeMode.values.firstWhere(
      (m) => m.name == modeStr,
      orElse: () => ReadingThemeMode.bone,
    );
    final size = storage.getFontSize();
    final height = storage.getLineHeight();
    final family = storage.getFontFamily();

    return ReaderSettings(
      themeMode: mode,
      fontSize: size,
      lineHeight: height,
      isSerif: family == 'serif',
    );
  }

  void setThemeMode(ReadingThemeMode mode) {
    final storage = ref.read(storageServiceProvider);
    storage.saveThemeMode(mode.name);
    state = state.copyWith(themeMode: mode);
  }

  void setFontSize(double size) {
    final storage = ref.read(storageServiceProvider);
    storage.saveFontSize(size);
    state = state.copyWith(fontSize: size);
  }

  void setLineHeight(double height) {
    final storage = ref.read(storageServiceProvider);
    storage.saveLineHeight(height);
    state = state.copyWith(lineHeight: height);
  }

  void setFontFamily(bool isSerif) {
    final storage = ref.read(storageServiceProvider);
    storage.saveFontFamily(isSerif ? 'serif' : 'sans');
    state = state.copyWith(isSerif: isSerif);
  }
}

final readerSettingsProvider =
    NotifierProvider<ReaderSettingsNotifier, ReaderSettings>(ReaderSettingsNotifier.new);

// Semantic Search State
class SearchState {
  final String query;
  final List<SemanticSearchHit> results;
  final bool isLoading;
  final String? error;

  const SearchState({
    this.query = '',
    this.results = const [],
    this.isLoading = false,
    this.error,
  });

  SearchState copyWith({
    String? query,
    List<SemanticSearchHit>? results,
    bool? isLoading,
    String? error,
  }) {
    return SearchState(
      query: query ?? this.query,
      results: results ?? this.results,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class SearchNotifier extends Notifier<SearchState> {
  @override
  SearchState build() {
    return const SearchState();
  }

  Future<void> search(String query) async {
    if (query.trim().isEmpty) {
      state = state.copyWith(query: '', results: [], isLoading: false);
      return;
    }

    state = state.copyWith(query: query, isLoading: true, error: null);
    final apiService = ref.read(apiServiceProvider);
    try {
      final hits = await apiService.semanticSearch(query);
      state = state.copyWith(results: hits, isLoading: false);
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }
}

final searchProvider = NotifierProvider<SearchNotifier, SearchState>(SearchNotifier.new);

enum SearchViewMode { search, synoptic }

class SearchViewModeNotifier extends Notifier<SearchViewMode> {
  @override
  SearchViewMode build() => SearchViewMode.search;

  void setMode(SearchViewMode mode) {
    state = mode;
  }
}

final searchViewModeProvider =
    NotifierProvider<SearchViewModeNotifier, SearchViewMode>(
  SearchViewModeNotifier.new,
);

class SynopticState {
  final List<String> selectedBookIds;
  final String? selectedGenreId;
  final String query;
  final bool isLoading;
  final String? error;
  final SynopticResult? result;

  const SynopticState({
    this.selectedBookIds = const [],
    this.selectedGenreId,
    this.query = '',
    this.isLoading = false,
    this.error,
    this.result,
  });

  bool get hasValidScope =>
      selectedBookIds.length >= 2 ||
      (selectedGenreId != null && selectedGenreId!.trim().isNotEmpty);

  SynopticState copyWith({
    List<String>? selectedBookIds,
    String? selectedGenreId,
    bool clearGenre = false,
    String? query,
    bool? isLoading,
    String? error,
    bool clearError = false,
    SynopticResult? result,
    bool clearResult = false,
  }) {
    return SynopticState(
      selectedBookIds: selectedBookIds ?? this.selectedBookIds,
      selectedGenreId:
          clearGenre ? null : (selectedGenreId ?? this.selectedGenreId),
      query: query ?? this.query,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      result: clearResult ? null : (result ?? this.result),
    );
  }
}

class SynopticNotifier extends Notifier<SynopticState> {
  @override
  SynopticState build() => const SynopticState();

  void toggleBook(String bookId) {
    final current = List<String>.from(state.selectedBookIds);
    if (current.contains(bookId)) {
      current.remove(bookId);
    } else {
      current.add(bookId);
    }
    state = state.copyWith(
      selectedBookIds: current,
      clearError: true,
    );
  }

  void clearSelection() {
    state = state.copyWith(
      selectedBookIds: const [],
      clearGenre: true,
      clearError: true,
    );
  }

  void selectGenre(String? genreId) {
    final normalized = genreId?.trim();
    if (normalized == null ||
        normalized.isEmpty ||
        state.selectedGenreId == normalized) {
      state = state.copyWith(clearGenre: true, clearError: true);
    } else {
      state = state.copyWith(selectedGenreId: normalized, clearError: true);
    }
  }

  void setQuery(String query) {
    state = state.copyWith(query: query, clearError: true);
  }

  Future<void> runQuery([String? overrideQuery]) async {
    final activeQuery = (overrideQuery ?? state.query).trim();
    if (activeQuery.isEmpty) {
      state = state.copyWith(
        query: overrideQuery ?? state.query,
        error: 'Enter a comparative question to synthesize across books.',
      );
      return;
    }

    if (!state.hasValidScope) {
      state = state.copyWith(
        query: activeQuery,
        error: 'Select at least 2 books or choose a genre filter to compare.',
      );
      return;
    }

    state = state.copyWith(
      query: activeQuery,
      isLoading: true,
      clearError: true,
    );

    final apiService = ref.read(apiServiceProvider);
    try {
      final result = await apiService.runSynopticQuery(
        query: activeQuery,
        bookIds: state.selectedBookIds,
        genreId: state.selectedGenreId,
      );
      state = state.copyWith(
        isLoading: false,
        result: result,
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
      );
    }
  }
}

final synopticProvider =
    NotifierProvider<SynopticNotifier, SynopticState>(SynopticNotifier.new);

// Background Queue State & Notifier
class QueueState {
  final QueueStatus? status;
  final bool isLoading;
  final String? error;

  const QueueState({
    this.status,
    this.isLoading = false,
    this.error,
  });

  QueueState copyWith({
    QueueStatus? status,
    bool? isLoading,
    String? error,
  }) {
    return QueueState(
      status: status ?? this.status,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class QueueNotifier extends Notifier<QueueState> {
  StreamSubscription<ShelfdEvent>? _subscription;
  Timer? _reconnectTimer;
  bool _isDisposed = false;

  @override
  QueueState build() {
    ref.onDispose(() {
      _isDisposed = true;
      _subscription?.cancel();
      _reconnectTimer?.cancel();
    });

    Future.microtask(() => _connectStream());

    return const QueueState(isLoading: true);
  }

  void _connectStream() {
    if (_isDisposed) return;
    _subscription?.cancel();
    _reconnectTimer?.cancel();

    final apiService = ref.read(apiServiceProvider);
    final storage = ref.read(storageServiceProvider);
    final token = apiService.token ?? storage.getAuthToken();
    if (token == null || token.isEmpty) {
      state = const QueueState(isLoading: false);
      _scheduleReconnect(const Duration(seconds: 10));
      return;
    }

    if (apiService.token == null || apiService.token!.isEmpty) {
      apiService.updateConnection(newToken: token);
    }

    try {
      _subscription = apiService.streamEvents().listen(
        (event) {
          switch (event) {
            case QueueStatusEvent(:final status):
              state = QueueState(status: status, isLoading: false);
            case BookAddedEvent(:final book):
              ref.read(libraryProvider.notifier).addBook(book);
            case BookUpdatedEvent(:final book):
              ref.read(libraryProvider.notifier).updateBook(book);
            case ScanStatusEvent():
              break;
            case PluginEvent(:final data):
              ref.read(catalogBrowserProvider.notifier).handlePluginEvent(data);
              ref.read(pluginJobsProvider.notifier).handlePluginEvent(data);
            case JobUpdatedEvent(:final job):
              ref.read(backgroundJobsProvider.notifier).upsertJob(job);
            case JobRemovedEvent(:final jobId):
              ref.read(backgroundJobsProvider.notifier).removeJob(jobId);
            case CastStatusEvent(:final session):
              ref.read(castProvider.notifier).handleSessionEvent(session);
            case CastDevicesEvent(:final devices):
              ref.read(castProvider.notifier).handleDevicesEvent(devices);
          }
        },
        onError: (err) {
          debugPrint('Queue SSE stream error: $err');
          if (err is ApiException && err.statusCode == 401) {
            _handleUnauthorized(err);
            return;
          }
          refresh();
          ref.read(backgroundJobsProvider.notifier).loadJobs();
          _scheduleReconnect(const Duration(seconds: 5));
        },
        onDone: () {
          ref.read(backgroundJobsProvider.notifier).loadJobs();
          _scheduleReconnect(const Duration(seconds: 3));
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('Error initiating Queue SSE stream: $e');
      if (e is ApiException && e.statusCode == 401) {
        _handleUnauthorized(e);
        return;
      }
      refresh();
      ref.read(backgroundJobsProvider.notifier).loadJobs();
      _scheduleReconnect(const Duration(seconds: 5));
    }
  }

  Future<void> _handleUnauthorized(Object err) async {
    _subscription?.cancel();
    _reconnectTimer?.cancel();
    await ref.read(authProvider.notifier).handleUnauthorized();
    if (!_isDisposed) {
      state = state.copyWith(isLoading: false, error: err.toString());
    }
  }

  void _scheduleReconnect(Duration delay) {
    if (_isDisposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      if (!_isDisposed) {
        _connectStream();
      }
    });
  }

  Future<void> refresh() async {
    final apiService = ref.read(apiServiceProvider);
    try {
      final status = await apiService.getQueueStatus();
      if (!_isDisposed) {
        state = QueueState(status: status, isLoading: false);
      }
    } catch (e) {
      if (e is ApiException && e.statusCode == 401) {
        await _handleUnauthorized(e);
        return;
      }
      if (!_isDisposed) {
        state = state.copyWith(isLoading: false, error: e.toString());
      }
    }
  }
}

final queueProvider = NotifierProvider<QueueNotifier, QueueState>(QueueNotifier.new);

// Book Detail State
class BookDetailState {
  final Book? book;
  final bool isLoading;
  final String? error;

  const BookDetailState({
    this.book,
    this.isLoading = false,
    this.error,
  });

  BookDetailState copyWith({
    Book? book,
    bool? isLoading,
    String? error,
  }) {
    return BookDetailState(
      book: book ?? this.book,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class BookDetailNotifier extends Notifier<BookDetailState> {
  final String bookId;
  BookDetailNotifier(this.bookId);

  @override
  BookDetailState build() {
    Future.microtask(() => loadBook());
    return const BookDetailState(isLoading: true);
  }

  Future<void> loadBook() async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      final book = await repo.getBookDetail(bookId);
      final storage = ref.read(storageServiceProvider);
      await storage.cacheHighlights(bookId, book.highlights.map((h) => h.toJson()).toList());
      state = BookDetailState(book: book, isLoading: false);
    } catch (e) {
      final storage = ref.read(storageServiceProvider);
      final cachedHls = storage.getCachedHighlights(bookId);
      if (cachedHls != null && state.book != null) {
        final restoredHls = cachedHls.map((j) => Highlight.fromJson(j)).toList();
        state = state.copyWith(
          isLoading: false,
          book: state.book!.copyWith(highlights: restoredHls),
        );
      } else {
        state = BookDetailState(isLoading: false, error: e.toString());
      }
    }
  }

  Future<void> addBookmark({
    required String title,
    double progress = 0.0,
    String? chapterId,
  }) async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      final bm = await repo.createBookmark(
        bookId,
        title: title,
        progress: progress,
        chapterId: chapterId,
      );
      if (state.book != null) {
        final updatedBookmarks = [bm, ...state.book!.bookmarks];
        state = state.copyWith(book: state.book!.copyWith(bookmarks: updatedBookmarks));
      }
    } catch (e) {
      debugPrint('addBookmark error: $e');
    }
  }

  Future<void> removeBookmark(String bookmarkId) async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      await repo.deleteBookmark(bookmarkId, bookId: bookId);
      if (state.book != null) {
        final updatedBookmarks = state.book!.bookmarks.where((b) => b.id != bookmarkId).toList();
        state = state.copyWith(book: state.book!.copyWith(bookmarks: updatedBookmarks));
      }
    } catch (e) {
      debugPrint('removeBookmark error: $e');
    }
  }

  Future<void> addHighlight({
    required String selectedText,
    String color = 'yellow',
    String? note,
    String? chapterId,
    int? startOffset,
    int? endOffset,
    int? startParagraph,
    int? endParagraph,
    String? location,
  }) async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      final hl = await repo.createHighlight(
        bookId,
        selectedText: selectedText,
        color: color,
        note: note,
        chapterId: chapterId,
        startOffset: startOffset,
        endOffset: endOffset,
        startParagraph: startParagraph,
        endParagraph: endParagraph,
        location: location,
      );
      if (state.book != null) {
        final updatedHighlights = [hl, ...state.book!.highlights];
        state = state.copyWith(book: state.book!.copyWith(highlights: updatedHighlights));
        final storage = ref.read(storageServiceProvider);
        await storage.cacheHighlights(bookId, updatedHighlights.map((h) => h.toJson()).toList());
      }
    } catch (e) {
      debugPrint('addHighlight error: $e');
    }
  }

  Future<void> removeHighlight(String highlightId) async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      await repo.deleteHighlight(highlightId, bookId: bookId);
      if (state.book != null) {
        final updatedHighlights = state.book!.highlights.where((h) => h.id != highlightId).toList();
        state = state.copyWith(book: state.book!.copyWith(highlights: updatedHighlights));
        final storage = ref.read(storageServiceProvider);
        await storage.cacheHighlights(bookId, updatedHighlights.map((h) => h.toJson()).toList());
      }
    } catch (e) {
      debugPrint('removeHighlight error: $e');
    }
  }

  Future<Book> updateMetadata({
    required String title,
    List<String>? authors,
    String? series,
    double? sequenceNumber,
    String? description,
    String? publisher,
    String? language,
    List<String>? genres,
    List<String>? topics,
  }) async {
    final repo = ref.read(bookRepositoryProvider);
    final updated = await repo.updateBookMetadata(
      bookId,
      title: title,
      authors: authors,
      series: series,
      sequenceNumber: sequenceNumber,
      description: description,
      publisher: publisher,
      language: language,
      genres: genres,
      topics: topics,
    );
    state = state.copyWith(book: updated);
    ref.read(libraryProvider.notifier).updateBook(updated);
    return updated;
  }

  Future<void> uploadCover({
    required String filename,
    required List<int> bytes,
  }) async {
    final repo = ref.read(bookRepositoryProvider);
    await repo.uploadBookCover(
      bookId: bookId,
      filename: filename,
      bytes: bytes,
    );
    await loadBook();
  }

  Future<void> deleteBookFile(String fileId) async {
    final repo = ref.read(bookRepositoryProvider);
    await repo.deleteBookFile(bookId, fileId);
    await loadBook();
  }
}

final bookDetailProvider =
    NotifierProvider.family<BookDetailNotifier, BookDetailState, String>(
  BookDetailNotifier.new,
);

// Book Chat State
class BookChatState {
  final List<BookChatMessage> messages;
  final bool isSending;
  final String? error;

  const BookChatState({
    this.messages = const [],
    this.isSending = false,
    this.error,
  });

  BookChatState copyWith({
    List<BookChatMessage>? messages,
    bool? isSending,
    String? error,
  }) {
    return BookChatState(
      messages: messages ?? this.messages,
      isSending: isSending ?? this.isSending,
      error: error,
    );
  }
}

class BookChatNotifier extends Notifier<BookChatState> {
  final String bookId;
  BookChatNotifier(this.bookId);

  @override
  BookChatState build() {
    return const BookChatState();
  }

  Future<void> sendMessage(String text) async {
    final query = text.trim();
    if (query.isEmpty) return;

    final userMsg = BookChatMessage(
      role: 'user',
      content: query,
      timestamp: DateTime.now(),
    );

    final currentMessages = [...state.messages, userMsg];
    state = state.copyWith(
      messages: currentMessages,
      isSending: true,
      error: null,
    );

    try {
      final repo = ref.read(bookRepositoryProvider);
      final history = currentMessages
          .take(currentMessages.length - 1)
          .map((m) => {'role': m.role, 'content': m.content})
          .toList();

      final res = await repo.chatWithBook(bookId, query, history: history);
      final assistantMsg = BookChatMessage(
        role: 'assistant',
        content: res.reply,
        citations: res.citations,
        timestamp: DateTime.now(),
      );

      state = state.copyWith(
        messages: [...currentMessages, assistantMsg],
        isSending: false,
      );
    } catch (e) {
      state = state.copyWith(
        isSending: false,
        error: e.toString(),
      );
    }
  }

  void clearChat() {
    state = const BookChatState();
  }

  Future<void> retry() async {
    final lastUserIndex = state.messages.lastIndexWhere((m) => m.role == 'user');
    if (lastUserIndex == -1) return;
    final lastUserMsg = state.messages[lastUserIndex];
    state = state.copyWith(
      messages: state.messages.sublist(0, lastUserIndex),
      error: null,
    );
    await sendMessage(lastUserMsg.content);
  }
}

final bookChatProvider =
    NotifierProvider.family<BookChatNotifier, BookChatState, String>(
  BookChatNotifier.new,
);

// Book Recap ("Previously On") State
class BookRecapState {
  final BookRecap? recap;
  final int chapterIndex;
  final int paragraphOffset;
  final bool isLoading;
  final String? error;

  const BookRecapState({
    this.recap,
    this.chapterIndex = 0,
    this.paragraphOffset = 0,
    this.isLoading = false,
    this.error,
  });

  BookRecapState copyWith({
    BookRecap? recap,
    bool clearRecap = false,
    int? chapterIndex,
    int? paragraphOffset,
    bool? isLoading,
    String? error,
  }) {
    return BookRecapState(
      recap: clearRecap ? null : (recap ?? this.recap),
      chapterIndex: chapterIndex ?? this.chapterIndex,
      paragraphOffset: paragraphOffset ?? this.paragraphOffset,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class BookRecapNotifier extends Notifier<BookRecapState> {
  final String bookId;
  int _requestId = 0;

  BookRecapNotifier(this.bookId);

  @override
  BookRecapState build() {
    return const BookRecapState();
  }

  Future<void> loadRecap({
    required int chapterIndex,
    int paragraphOffset = 0,
    bool forceRefresh = false,
  }) async {
    final requestId = ++_requestId;
    final ceilingChanged =
        state.chapterIndex != chapterIndex || state.paragraphOffset != paragraphOffset;

    state = state.copyWith(
      chapterIndex: chapterIndex,
      paragraphOffset: paragraphOffset,
      clearRecap: ceilingChanged,
      isLoading: true,
      error: null,
    );

    try {
      final repo = ref.read(bookRepositoryProvider);
      final result = await repo.getBookRecap(
        bookId,
        chapterIndex: chapterIndex,
        paragraphOffset: paragraphOffset,
        forceRefresh: forceRefresh,
      );
      if (requestId != _requestId) return;
      state = state.copyWith(
        recap: result,
        chapterIndex: result.chapterIndex,
        paragraphOffset: result.paragraphOffset,
        isLoading: false,
        error: null,
      );
    } catch (e) {
      if (requestId != _requestId) return;
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
      );
    }
  }

  Future<void> regenerate() => loadRecap(
        chapterIndex: state.chapterIndex,
        paragraphOffset: state.paragraphOffset,
        forceRefresh: true,
      );

  Future<void> retry() => loadRecap(
        chapterIndex: state.chapterIndex,
        paragraphOffset: state.paragraphOffset,
        forceRefresh: false,
      );
}

final bookRecapProvider =
    NotifierProvider.family<BookRecapNotifier, BookRecapState, String>(
  BookRecapNotifier.new,
);


