import '../../domain/discovery.dart';
import '../http/shelfd_http_client.dart';

class SearchApi {
  final ShelfdHttpClient _http;

  const SearchApi(this._http);

  Future<List<SemanticSearchHit>> semanticSearch(
    String query, {
    int limit = 20,
  }) async {
    final res = await _http.get(
      '/api/v1/search',
      query: {'q': query.trim(), 'limit': '$limit'},
      timeout: const Duration(seconds: 60),
    );
    final items = _http.decodeJsonList(res, listKey: 'results');
    return items
        .whereType<Map>()
        .map((e) => SemanticSearchHit.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<SynopticResult> querySynoptic({
    required String query,
    required List<String> bookIds,
  }) async {
    final res = await _http.postJson(
      '/api/v1/synoptic/query',
      body: {'query': query.trim(), 'book_ids': bookIds},
      timeout: const Duration(seconds: 60),
    );
    return SynopticResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Synoptic query failed.'),
    );
  }

  Future<BookChatResponse> chatWithBook(
    String bookId, {
    required String message,
    List<BookChatMessage> history = const [],
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/chat',
      body: {
        'message': message,
        'history': history.map((m) => m.toJson()).toList(),
      },
      timeout: const Duration(seconds: 60),
    );
    return BookChatResponse.fromJson(
      _http.decodeJsonMap(res, fallback: 'Book chat failed.'),
    );
  }

  Future<BookRecap> generateRecap(
    String bookId, {
    required int chapterIndex,
    int paragraphOffset = 0,
    bool forceRefresh = false,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/recap',
      body: {
        'chapter_index': chapterIndex,
        'paragraph_offset': paragraphOffset,
        if (forceRefresh) 'force_refresh': true,
      },
      timeout: const Duration(seconds: 60),
    );
    return BookRecap.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to generate recap.'),
    );
  }
}
