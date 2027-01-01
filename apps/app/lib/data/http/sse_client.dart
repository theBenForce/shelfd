import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../domain/activity.dart';
import '../../domain/book.dart';
import '../../domain/ingestion.dart';
import 'shelfd_http_client.dart';

class SseCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

/// Decodes a single WHATWG SSE chunk stream into `(event, data)` frames,
/// buffering multi-line `data:` lines until the terminating blank line.
Stream<({String event, String data})> parseSseByteStream(
  Stream<List<int>> byteStream,
) async* {
  String eventName = 'message';
  final dataLines = <String>[];

  final lines =
      byteStream.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.isEmpty) {
      if (dataLines.isNotEmpty) {
        yield (event: eventName, data: dataLines.join('\n'));
        dataLines.clear();
      }
      eventName = 'message';
      continue;
    }
    if (line.startsWith(':')) continue;
    final colonIdx = line.indexOf(':');
    final field = colonIdx >= 0 ? line.substring(0, colonIdx) : line;
    var value = colonIdx >= 0 ? line.substring(colonIdx + 1) : '';
    if (value.startsWith(' ')) value = value.substring(1);

    if (field == 'event') {
      eventName = value.trim().isEmpty ? 'message' : value.trim();
    } else if (field == 'data') {
      dataLines.add(value);
    }
  }

  if (dataLines.isNotEmpty) {
    yield (event: eventName, data: dataLines.join('\n'));
  }
}

ServerEvent decodeServerEvent(
  String eventName,
  String rawData, {
  String? baseUrl,
}) {
  Map<String, dynamic> payload = const {};
  try {
    final decoded = jsonDecode(rawData);
    if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
  } catch (_) {
    return UnknownEvent(eventName, {'raw': rawData});
  }

  final kind = eventName == 'message'
      ? (payload['type']?.toString() ?? eventName)
      : eventName;

  return switch (kind) {
    'queue_status' || 'status' =>
      QueueStatusEvent(QueueStatus.fromJson(payload)),
    'job_updated' => JobUpdatedEvent(BackgroundJob.fromJson(payload)),
    'job_removed' => JobRemovedEvent(
        jobId: (payload['job_id'] ?? payload['id'])?.toString() ?? '',
        userId: payload['user_id']?.toString() ?? '',
      ),
    'jobs_cleared' =>
      JobClearedEvent(userId: payload['user_id']?.toString() ?? ''),
    'scan_status' => ScanStatusEvent(
        isScanning: payload['is_scanning'] as bool? ??
            (payload['scanning'] as bool?) ??
            (payload['status'] == 'started' ||
                payload['status'] == 'scanning' ||
                payload['status'] == 'running'),
        message: (payload['message'] ?? payload['error']) as String?,
      ),
    'book_updated' => BookUpdatedEvent(
        bookId: (payload['book_id'] ?? payload['id'])?.toString() ?? '',
        book: payload['book'] is Map
            ? Book.fromJson(
                Map<String, dynamic>.from(payload['book'] as Map),
                baseUrl: baseUrl,
              )
            : (payload.containsKey('title')
                ? Book.fromJson(payload, baseUrl: baseUrl)
                : null),
      ),
    'book_added' => BookAddedEvent(
        book: payload['book'] is Map
            ? Book.fromJson(
                Map<String, dynamic>.from(payload['book'] as Map),
                baseUrl: baseUrl,
              )
            : (payload.containsKey('title')
                ? Book.fromJson(payload, baseUrl: baseUrl)
                : null),
      ),
    'upload_job' || 'upload_job_updated' => UploadJobEvent(
        jobId: (payload['job_id'] ?? payload['id'])?.toString(),
        status: payload['status']?.toString(),
        job: payload.containsKey('filename') || payload.containsKey('metadata')
            ? StagedUploadJob.fromJson(payload)
            : null,
      ),
    _ => UnknownEvent(kind, payload),
  };
}

class SseClient {
  final ShelfdHttpClient _http;
  final List<Duration> backoffSchedule;

  const SseClient(
    this._http, {
    this.backoffSchedule = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
    ],
  });

  Stream<ServerEvent> connectEvents({
    required SseCancellationToken cancelToken,
    void Function(bool connected)? onConnectionChanged,
  }) async* {
    var attempt = 0;
    while (!cancelToken.isCancelled) {
      StreamSubscription<({String event, String data})>? sub;
      try {
        final request = http.Request('GET', _http.buildUri('/api/v1/queue/events'))
          ..headers['Accept'] = 'text/event-stream'
          ..headers['Cache-Control'] = 'no-cache';
        final response = await _http.sendStream(request);
        if (response.statusCode == 401) {
          onConnectionChanged?.call(false);
          _http.onUnauthorized?.call();
          return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw StateError('SSE HTTP ${response.statusCode}');
        }
        attempt = 0;
        onConnectionChanged?.call(true);

        final controller = StreamController<ServerEvent>();
        cancelToken.onCancel(() {
          sub?.cancel();
          if (!controller.isClosed) controller.close();
        });
        sub = parseSseByteStream(response.stream).listen(
          (frame) {
            if (!controller.isClosed && !cancelToken.isCancelled) {
              controller.add(
                decodeServerEvent(
                  frame.event,
                  frame.data,
                  baseUrl: _http.baseUrl,
                ),
              );
            }
          },
          onError: (_) {
            if (!controller.isClosed) controller.close();
          },
          onDone: () {
            if (!controller.isClosed) controller.close();
          },
          cancelOnError: true,
        );

        yield* controller.stream;
      } catch (_) {
        // Reconnect with bounded backoff unless cancelled.
      } finally {
        await sub?.cancel();
        onConnectionChanged?.call(false);
      }

      if (cancelToken.isCancelled) return;
      final delay = backoffSchedule[
          attempt < backoffSchedule.length ? attempt : backoffSchedule.length - 1];
      attempt++;
      final waiter = Completer<void>();
      final timer = Timer(delay, () {
        if (!waiter.isCompleted) waiter.complete();
      });
      cancelToken.onCancel(() {
        timer.cancel();
        if (!waiter.isCompleted) waiter.complete();
      });
      await waiter.future;
    }
  }
}
