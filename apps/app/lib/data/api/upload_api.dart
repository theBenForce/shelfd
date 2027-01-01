import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../domain/book.dart';
import '../../domain/ingestion.dart';
import '../../platform/files/book_file_picker.dart';
import '../../platform/files/multipart_stream_uploader.dart';
import '../http/shelfd_http_client.dart';

class UploadApi {
  final ShelfdHttpClient _http;

  const UploadApi(this._http);

  Future<StagedUploadJob> stageUpload(
    PickedBookFile file, {
    http.Client? client,
    void Function(int sent, int total)? onProgress,
  }) async {
    final coverBytes = file.coverBytes ??
        (file.readCoverBytes != null ? await file.readCoverBytes!() : null);
    final uri = _http.buildUri('/api/v1/books/upload/stage');
    final result = await uploadMultipartStream(
      uri: uri,
      filename: file.name,
      token: _http.token,
      openRead: file.openRead,
      length: file.length,
      webBlob: file.webBlob,
      bytes: file.bytes ??
          (file.readBytes != null && file.openRead == null
              ? await file.readBytes!()
              : null),
      coverFilename: file.coverName,
      coverBytes: coverBytes,
      coverWebBlob: file.coverWebBlob,
      client: client,
      onProgress: onProgress,
    );
    final synthetic = http.Response(result.body, result.statusCode);
    final json = _http.decodeJsonMap(synthetic, fallback: 'Upload failed.');
    return StagedUploadJob.fromJson(json);
  }

  Future<List<StagedUploadJob>> listStagedJobs() async {
    final res = await _http.get(
      '/api/v1/books/upload/jobs',
      query: const {'status': 'staged'},
    );
    final items = _http.decodeJsonList(res, listKey: 'jobs');
    return items
        .whereType<Map>()
        .map((e) => StagedUploadJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<StagedUploadJob>> listRecentJobs({int limit = 20}) async {
    final res = await _http.get(
      '/api/v1/books/upload/jobs',
      query: {'limit': '$limit'},
    );
    final items = _http.decodeJsonList(res, listKey: 'jobs');
    return items
        .whereType<Map>()
        .map((e) => StagedUploadJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<StagedUploadJob> getUploadJob(String jobId) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.get('/api/v1/books/upload/jobs/$ej');
    return StagedUploadJob.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load upload job.'),
    );
  }

  String buildJobCoverUrl(String jobId) {
    final ej = _http.encodePathSegment(jobId);
    return _http.buildUri('/api/v1/books/upload/jobs/$ej/cover').toString();
  }

  Future<StagedUploadJob> uploadJobCover(
    String jobId, {
    required List<int> bytes,
    required String filename,
  }) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.postMultipartBytes(
      '/api/v1/books/upload/jobs/$ej/cover',
      fieldName: 'cover',
      bytes: bytes,
      filename: filename,
    );
    return StagedUploadJob.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to upload cover.'),
    );
  }

  Future<StagedUploadJob> fetchJobCover(String jobId, String coverUrl) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.postJson(
      '/api/v1/books/upload/jobs/$ej/cover/fetch',
      body: {'cover_url': coverUrl},
    );
    return StagedUploadJob.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to fetch cover.'),
    );
  }

  /// Handles both synchronous HTTP 200 (returns Book) and async HTTP 202 (queued ingestion).
  Future<({Book? book, bool queuedAsync})> commitJob(
    String jobId,
    StagedMetadata metadata,
  ) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.postJson(
      '/api/v1/books/upload/jobs/$ej/commit',
      body: metadata.toJson(),
      timeout: const Duration(seconds: 60),
    );
    _http.throwIfError(res, fallback: 'Failed to commit upload.');
    if (res.statusCode == 202) {
      return (book: null, queuedAsync: true);
    }
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final bookMap = decoded['book'] is Map
            ? Map<String, dynamic>.from(decoded['book'] as Map)
            : Map<String, dynamic>.from(decoded);
        if (bookMap.containsKey('id')) {
          return (
            book: Book.fromJson(bookMap, baseUrl: _http.baseUrl),
            queuedAsync: false,
          );
        }
      }
    } catch (_) {}
    return (book: null, queuedAsync: false);
  }

  Future<void> deleteJob(String jobId) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.delete('/api/v1/books/upload/jobs/$ej');
    _http.throwIfError(res, fallback: 'Failed to discard upload.');
  }
}
