import '../../domain/activity.dart';
import '../../domain/ingestion.dart';
import '../http/shelfd_http_client.dart';

class ActivityApi {
  final ShelfdHttpClient _http;

  const ActivityApi(this._http);

  Future<QueueStatus> getQueueStatus() async {
    final res = await _http.get('/api/v1/queue/status');
    return QueueStatus.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to load queue status.'),
    );
  }

  Future<void> triggerLibraryScan() async {
    final res = await _http.postJson('/api/v1/library/scan');
    _http.throwIfError(res, fallback: 'Failed to trigger library scan.');
  }

  Future<List<BackgroundJob>> listJobs() async {
    final res = await _http.get('/api/v1/jobs');
    final items = _http.decodeJsonList(res, listKey: 'jobs');
    return items
        .whereType<Map>()
        .map((e) => BackgroundJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> dismissJob(String jobId) async {
    final ej = _http.encodePathSegment(jobId);
    final res = await _http.delete('/api/v1/jobs/$ej');
    _http.throwIfError(res, fallback: 'Failed to dismiss job.');
  }

  Future<void> clearFinishedJobs() async {
    final res = await _http.delete('/api/v1/jobs');
    _http.throwIfError(res, fallback: 'Failed to clear finished jobs.');
  }

  Future<DuplicateScanResult> findDuplicates() async {
    final res = await _http.get('/api/v1/utilities/duplicates');
    return DuplicateScanResult.fromJson(
      _http.decodeJsonMap(res, fallback: 'Failed to scan duplicates.'),
    );
  }

  Future<void> mergeBooks({
    required String primaryBookId,
    required List<String> duplicateBookIds,
    required MergeOptions options,
  }) async {
    final res = await _http.postJson(
      '/api/v1/utilities/merge-books',
      body: {
        'primary_book_id': primaryBookId,
        'duplicate_book_ids': duplicateBookIds,
        ...options.toJson(),
      },
    );
    _http.throwIfError(res, fallback: 'Failed to merge duplicate books.');
  }
}
