import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/data/http/sse_client.dart';
import 'package:shelf/domain/activity.dart';

void main() {
  test('buffers multi-line data frames and decodes all 9 ServerEvent subtypes', () async {
    final raw = [
      ': keep-alive',
      'event: queue_status',
      'data: {"total_chapters": 10,',
      'data: "indexed_chapters": 4, "is_active": true}',
      '',
      'event: job_updated',
      'data: {"id":"j1","kind":"plugin","title":"Send","status":"running"}',
      '',
      'event: job_removed',
      'data: {"job_id":"j1","user_id":"u1"}',
      '',
      'event: jobs_cleared',
      'data: {"user_id":"u1"}',
      '',
      'event: scan_status',
      'data: {"is_scanning":true,"message":"Scanning"}',
      '',
      'event: book_updated',
      'data: {"book_id":"b1","title":"Dune"}',
      '',
      'event: book_added',
      'data: {"id":"b2","title":"Dune Messiah"}',
      '',
      'event: upload_job',
      'data: {"job_id":"up1","status":"staged","filename":"dune.epub","metadata":{"title":"Dune"}}',
      '',
      'event: custom_ping',
      'data: {"hello":"world"}',
      '',
    ].join('\n');

    final frames = await parseSseByteStream(
      Stream<List<int>>.fromIterable([
        utf8.encode(raw.substring(0, 30)),
        utf8.encode(raw.substring(30)),
      ]),
    ).toList();

    expect(frames, hasLength(9));
    final events = frames
        .map((f) => decodeServerEvent(f.event, f.data, baseUrl: 'https://s.test'))
        .toList();

    expect(events[0], isA<QueueStatusEvent>());
    expect((events[0] as QueueStatusEvent).status.indexedChapters, 4);
    expect(events[1], isA<JobUpdatedEvent>());
    expect((events[1] as JobUpdatedEvent).job.id, 'j1');
    expect(events[2], isA<JobRemovedEvent>());
    expect((events[2] as JobRemovedEvent).jobId, 'j1');
    expect(events[3], isA<JobClearedEvent>());
    expect((events[3] as JobClearedEvent).userId, 'u1');
    expect(events[4], isA<ScanStatusEvent>());
    expect((events[4] as ScanStatusEvent).isScanning, isTrue);
    expect(events[5], isA<BookUpdatedEvent>());
    expect((events[5] as BookUpdatedEvent).bookId, 'b1');
    expect(events[6], isA<BookAddedEvent>());
    expect((events[6] as BookAddedEvent).book?.title, 'Dune Messiah');
    expect(events[7], isA<UploadJobEvent>());
    expect((events[7] as UploadJobEvent).job?.jobId, 'up1');
    expect(events[8], isA<UnknownEvent>());
    expect((events[8] as UnknownEvent).name, 'custom_ping');
  });
}
