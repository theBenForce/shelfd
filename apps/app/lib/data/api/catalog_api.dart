import '../../domain/book.dart';
import '../../domain/catalog.dart';
import '../../domain/discovery.dart';
import '../http/shelfd_http_client.dart';

class CatalogApi {
  final ShelfdHttpClient _http;

  const CatalogApi(this._http);

  Future<PaginatedBooks> listBooks({
    int page = 1,
    int perPage = 24,
    String? authorId,
    String? authorName,
    String? genreId,
    String? genreName,
    String? topicId,
    String? topicName,
    String? seriesId,
    String? search,
  }) async {
    final params = <String, String>{
      'page': '$page',
      'per_page': '$perPage',
      if (authorId != null && authorId.isNotEmpty) 'author_id': authorId,
      if (authorName != null && authorName.isNotEmpty) 'author': authorName,
      if (genreId != null && genreId.isNotEmpty) 'genre_id': genreId,
      if (genreName != null && genreName.isNotEmpty) 'genre': genreName,
      if (topicId != null && topicId.isNotEmpty) 'topic_id': topicId,
      if (topicName != null && topicName.isNotEmpty) 'topic': topicName,
      if (seriesId != null && seriesId.isNotEmpty) 'series_id': seriesId,
      if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
    };
    final res = await _http.get('/api/v1/books', query: params);
    final json = _http.decodeJsonMap(res, fallback: 'Failed to load books.');
    final rawBooks = json['books'] as List<dynamic>? ??
        json['items'] as List<dynamic>? ??
        const [];
    final books = rawBooks
        .whereType<Map>()
        .map(
          (e) => Book.fromJson(
            Map<String, dynamic>.from(e),
            baseUrl: _http.baseUrl,
          ),
        )
        .toList();
    final total = (json['total'] as num?)?.toInt() ?? books.length;
    final resolvedPage = (json['page'] as num?)?.toInt() ?? page;
    final resolvedPerPage = (json['per_page'] as num?)?.toInt() ?? perPage;
    final limit = (json['limit'] as num?)?.toInt() ?? resolvedPerPage;
    final offset =
        (json['offset'] as num?)?.toInt() ?? (resolvedPage - 1) * limit;
    return PaginatedBooks(
      books: books,
      total: total,
      page: resolvedPage,
      perPage: resolvedPerPage,
      limit: limit,
      offset: offset,
    );
  }

  Future<Book> getBook(String bookId) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/books/$encoded');
    return Book.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load book details.'),
      baseUrl: _http.baseUrl,
    );
  }

  Future<Book> updateBookMetadata(
    String bookId,
    Map<String, dynamic> metadata,
  ) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.putJson('/api/v1/books/$encoded/metadata', body: metadata);
    return Book.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to update metadata.'),
      baseUrl: _http.baseUrl,
    );
  }

  Future<Book> uploadBookCover(
    String bookId, {
    required List<int> bytes,
    required String filename,
  }) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.postMultipartBytes(
      '/api/v1/books/$encoded/cover',
      fieldName: 'cover',
      bytes: bytes,
      filename: filename,
    );
    return Book.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to upload cover.'),
      baseUrl: _http.baseUrl,
    );
  }

  Future<Book> fetchBookCover(String bookId, String coverUrl) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$encoded/cover/fetch',
      body: {'cover_url': coverUrl},
    );
    return Book.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to fetch cover.'),
      baseUrl: _http.baseUrl,
    );
  }

  Future<void> deleteBookFile(String bookId, String fileId) async {
    final eb = _http.encodePathSegment(bookId);
    final ef = _http.encodePathSegment(fileId);
    final res = await _http.delete('/api/v1/books/$eb/files/$ef');
    _http.throwIfError(res, fallback: 'Failed to delete file.');
  }

  Future<void> reparseBook(String bookId) async {
    final encoded = _http.encodePathSegment(bookId);
    final res = await _http.postJson('/api/v1/books/$encoded/reparse');
    _http.throwIfError(res, fallback: 'Failed to reparse book.');
  }

  Future<List<Author>> listAuthors() async {
    final res = await _http.get('/api/v1/authors');
    final items = _http.decodeJsonList(res, listKey: 'authors');
    return items
        .whereType<Map>()
        .map(
          (e) => Author.fromJson(
            Map<String, dynamic>.from(e),
            baseUrl: _http.baseUrl,
          ),
        )
        .toList();
  }

  Future<void> uploadAuthorPhoto(
    String authorId, {
    required List<int> bytes,
    required String filename,
  }) async {
    final encoded = _http.encodePathSegment(authorId);
    final res = await _http.postMultipartBytes(
      '/api/v1/authors/$encoded/photo',
      fieldName: 'photo',
      bytes: bytes,
      filename: filename,
    );
    _http.throwIfError(res, fallback: 'Failed to upload author photo.');
  }

  Future<List<Series>> listSeries() async {
    final res = await _http.get('/api/v1/series');
    final items = _http.decodeJsonList(res, listKey: 'series');
    return items
        .whereType<Map>()
        .map(
          (e) => Series.fromJson(
            Map<String, dynamic>.from(e),
            baseUrl: _http.baseUrl,
          ),
        )
        .toList();
  }

  Future<Series> getSeries(String seriesId) async {
    final encoded = _http.encodePathSegment(seriesId);
    final res = await _http.get('/api/v1/series/$encoded');
    return Series.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load series.'),
      baseUrl: _http.baseUrl,
    );
  }

  Future<List<Genre>> listGenres() async {
    final res = await _http.get('/api/v1/genres');
    final items = _http.decodeJsonList(res, listKey: 'genres');
    return items
        .whereType<Map>()
        .map((e) => Genre.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<Topic>> listTopics() async {
    final res = await _http.get('/api/v1/topics');
    final items = _http.decodeJsonList(res, listKey: 'topics');
    return items
        .whereType<Map>()
        .map((e) => Topic.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<MetadataSearchResult>> searchExternalMetadata({
    String? title,
    String? author,
    String? isbn,
  }) async {
    final params = <String, String>{
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      if (author != null && author.trim().isNotEmpty) 'author': author.trim(),
      if (isbn != null && isbn.trim().isNotEmpty) 'isbn': isbn.trim(),
    };
    final res = await _http.get('/api/v1/metadata/search', query: params);
    final items = _http.decodeJsonList(res, listKey: 'results');
    return items
        .whereType<Map>()
        .map((e) => MetadataSearchResult.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}
