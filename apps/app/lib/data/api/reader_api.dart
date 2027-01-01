import 'dart:typed_data';
import '../../domain/annotations.dart';
import '../../domain/book.dart';
import '../../domain/reader.dart';
import '../http/shelfd_http_client.dart';

class ReaderApi {
  final ShelfdHttpClient _http;

  const ReaderApi(this._http);

  String get baseUrl => _http.baseUrl;
  String? get token => _http.token;

  Future<Chapter> getChapter(String bookId, dynamic chapterIdentifier) async {
    final eb = _http.encodePathSegment(bookId);
    final ec = _http.encodePathSegment(chapterIdentifier.toString());
    final res = await _http.get('/api/v1/books/$eb/chapters/$ec');
    return Chapter.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load chapter.'),
    );
  }

  /// Builds fixed-layout HTML URL using same-origin HttpOnly cookie auth (no query tokens).
  String buildChapterHtmlUrl(String bookId, dynamic chapterIdentifier) {
    final eb = _http.encodePathSegment(bookId);
    final ec = _http.encodePathSegment(chapterIdentifier.toString());
    return _http
        .buildUri('/api/v1/books/$eb/chapters/$ec/html', const {'fit': 'scale'})
        .toString();
  }

  Future<BookReadingProgress?> getReadingProgress(
    String bookId, {
    required String format,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get(
      '/api/v1/books/$eb/progress',
      query: {'format': format},
    );
    if (res.statusCode == 404) return null;
    final json = _http.decodeJsonMap(res, fallback: 'Failed to load progress.');
    final byFormat = json['progress_by_format'];
    if (byFormat is Map) {
      final entry = byFormat[format.toLowerCase()] ?? byFormat[format];
      if (entry is Map) {
        return BookReadingProgress.fromJson(Map<String, dynamic>.from(entry));
      }
      return null;
    }
    if (json.containsKey('progress')) {
      return BookReadingProgress.fromJson(json);
    }
    return null;
  }

  Future<BookReadingProgress> saveReadingProgress(
    String bookId, {
    required String format,
    String? fileId,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
    required double progress,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/progress',
      body: {
        'format': format,
        'file_id': ?fileId,
        'chapter_index': ?chapterIndex,
        'page_number': ?pageNumber,
        'total_pages': ?totalPages,
        'progress': progress.clamp(0.0, 1.0),
      },
    );
    return BookReadingProgress.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to save reading progress.'),
    );
  }

  Future<ReadalongManifest?> getBookReadalong(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/books/$eb/readalong');
    if (res.statusCode == 404) return null;
    final json = _http.decodeJsonMap(res, fallback: 'Failed to load read-along.');
    return ReadalongManifest.fromJson(json);
  }

  Future<ReadalongManifest?> regenerateBookReadalong(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson('/api/v1/books/$eb/readalong/regenerate');
    if (res.statusCode == 404) return null;
    final json =
        _http.decodeJsonMap(res, fallback: 'Failed to regenerate read-along.');
    return ReadalongManifest.fromJson(json);
  }

  Future<List<Bookmark>> listBookmarks(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/books/$eb/bookmarks');
    final items = _http.decodeJsonList(res, listKey: 'bookmarks');
    return items
        .whereType<Map>()
        .map((e) => Bookmark.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Bookmark> createBookmark(
    String bookId, {
    String? chapterId,
    String format = 'epub',
    String? bookFileId,
    int? pageNumber,
    String? location,
    required String title,
    double progress = 0.0,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/bookmarks',
      body: {
        'chapter_id': ?chapterId,
        'format': format,
        'book_file_id': ?bookFileId,
        'page_number': ?pageNumber,
        'location': ?location,
        'title': title,
        'progress': progress,
      },
    );
    return Bookmark.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to save bookmark.'),
    );
  }

  Future<void> deleteBookmark(String bookmarkId, {String? bookId}) async {
    final ek = _http.encodePathSegment(bookmarkId);
    final path = (bookId != null && bookId.isNotEmpty)
        ? '/api/v1/books/${_http.encodePathSegment(bookId)}/bookmarks/$ek'
        : '/api/v1/bookmarks/$ek';
    final res = await _http.delete(path);
    _http.throwIfError(res, fallback: 'Failed to delete bookmark.');
  }

  Future<List<Highlight>> listHighlights(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/books/$eb/highlights');
    final items = _http.decodeJsonList(res, listKey: 'highlights');
    return items
        .whereType<Map>()
        .map((e) => Highlight.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Highlight> createHighlight(
    String bookId, {
    String? chapterId,
    String format = 'epub',
    String? bookFileId,
    int? pageNumber,
    required String selectedText,
    String? note,
    String color = 'yellow',
    int? startOffset,
    int? endOffset,
    int? startParagraph,
    int? endParagraph,
    String? location,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/highlights',
      body: {
        'chapter_id': ?chapterId,
        'format': format,
        'book_file_id': ?bookFileId,
        'page_number': ?pageNumber,
        'selected_text': selectedText,
        if (note != null && note.isNotEmpty) 'note': note,
        'color': color,
        'start_offset': ?startOffset,
        'end_offset': ?endOffset,
        'start_paragraph': ?startParagraph,
        'end_paragraph': ?endParagraph,
        'location': ?location,
      },
    );
    return Highlight.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to save highlight.'),
    );
  }

  Future<void> deleteHighlight(String highlightId, {String? bookId}) async {
    final eh = _http.encodePathSegment(highlightId);
    final path = (bookId != null && bookId.isNotEmpty)
        ? '/api/v1/books/${_http.encodePathSegment(bookId)}/highlights/$eh'
        : '/api/v1/highlights/$eh';
    final res = await _http.delete(path);
    _http.throwIfError(res, fallback: 'Failed to delete highlight.');
  }

  Future<Uint8List> downloadBookBytes(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get(
      '/api/v1/books/$eb/download',
      timeout: const Duration(seconds: 60),
    );
    return _http.decodeBytes(res, fallback: 'Failed to download book.');
  }

  Future<Uint8List> downloadBookFileBytes(String bookId, String fileId) async {
    final eb = _http.encodePathSegment(bookId);
    final ef = _http.encodePathSegment(fileId);
    final res = await _http.get(
      '/api/v1/books/$eb/files/$ef/download',
      timeout: const Duration(seconds: 60),
    );
    return _http.decodeBytes(res, fallback: 'Failed to download file.');
  }

  String buildBookFileDownloadUrl(String bookId, String fileId) {
    final eb = _http.encodePathSegment(bookId);
    final ef = _http.encodePathSegment(fileId);
    return _http.buildUri('/api/v1/books/$eb/files/$ef/download').toString();
  }

  Future<Uint8List> exportMarkdownBytes(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get(
      '/api/v1/books/$eb/markdown',
      timeout: const Duration(seconds: 60),
    );
    return _http.decodeBytes(res, fallback: 'Failed to export Markdown.');
  }

  Future<({Uint8List bytes, String filename, String mimeType})>
      exportStudyDeckBytes(
    String bookId, {
    required String format,
    required bool includeHighlights,
    required bool includeAiCards,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/books/$eb/study-deck',
      body: {
        'format': format,
        'include_highlights': includeHighlights,
        'include_ai_cards': includeAiCards,
      },
      timeout: const Duration(seconds: 60),
    );
    final bytes = _http.decodeBytes(res, fallback: 'Failed to export study deck.');
    final contentType = res.headers['content-type'] ?? 'application/octet-stream';
    final disp = res.headers['content-disposition'] ?? '';
    final match = RegExp(r'filename="?([^";]+)"?').firstMatch(disp);
    final ext = switch (format.toLowerCase()) {
      'anki' || 'apkg' => 'apkg',
      'csv' => 'csv',
      _ => 'zip',
    };
    return (
      bytes: bytes,
      filename: match?.group(1) ?? 'study-deck.$ext',
      mimeType: contentType,
    );
  }

  Future<List<AudioChapter>> getAudiobookChapters(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/audiobooks/$eb/chapters');
    final items = _http.decodeJsonList(res, listKey: 'chapters');
    return items
        .whereType<Map>()
        .map((e) => AudioChapter.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AudiobookProgress?> getAudiobookProgress(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.get('/api/v1/audiobooks/$eb/progress');
    if (res.statusCode == 404) return null;
    return AudiobookProgress.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load audio progress.'),
    );
  }

  Future<void> saveAudiobookProgress(
    String bookId, {
    required double positionSeconds,
    required double speed,
    required bool isCompleted,
  }) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.postJson(
      '/api/v1/audiobooks/$eb/progress',
      body: {
        'position_seconds': positionSeconds,
        'speed': speed,
        'is_completed': isCompleted,
      },
    );
    _http.throwIfError(res, fallback: 'Failed to save audio progress.');
  }

  Future<void> deleteAudiobookProgress(String bookId) async {
    final eb = _http.encodePathSegment(bookId);
    final res = await _http.delete('/api/v1/audiobooks/$eb/progress');
    _http.throwIfError(res, fallback: 'Failed to clear audio progress.');
  }

  /// Resolves an audiobook or file stream URL without attaching primary auth tokens in query params.
  String buildAudioStreamUrl(
    String bookId, {
    String? fileId,
    String? mediaToken,
  }) {
    final eb = _http.encodePathSegment(bookId);
    final path = (fileId != null && fileId.isNotEmpty)
        ? '/api/v1/books/$eb/files/${_http.encodePathSegment(fileId)}/stream'
        : '/api/v1/audiobooks/$eb/stream';
    final params = (mediaToken != null && mediaToken.isNotEmpty)
        ? <String, String>{'token': mediaToken}
        : null;
    return _http.buildUri(path, params).toString();
  }

  String resolveMediaStreamUrl(String streamUrl, {String? mediaToken}) {
    final trimmed = streamUrl.trim();
    final uri = trimmed.startsWith('/')
        ? _http.buildUri(trimmed)
        : Uri.parse(trimmed);
    if (mediaToken != null && mediaToken.isNotEmpty) {
      return uri
          .replace(queryParameters: {...uri.queryParameters, 'token': mediaToken})
          .toString();
    }
    return uri.toString();
  }

  Future<Uint8List> getApiDownloadBytes(String apiPath) async {
    final uri = apiPath.startsWith('/') ? _http.buildUri(apiPath) : Uri.parse(apiPath);
    final res = await _http.send(
      method: 'GET',
      uri: uri,
      timeout: const Duration(seconds: 60),
    );
    return _http.decodeBytes(res, fallback: 'Failed to download plugin file.');
  }
}
