import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/http/sse_client.dart';
import '../domain/activity.dart';
import 'book_store.dart';
import 'session_controller.dart';

/// Override to `false` in widget tests so SSE timers never block `pumpAndSettle`.
final enableLiveSseProvider = Provider<bool>((ref) => true);

class ActivityState {
  final QueueStatus queue;
  final List<BackgroundJob> jobs;
  final bool isScanning;
  final bool sseConnected;
  final int uploadRevision;
  final int catalogRevision;

  const ActivityState({
    this.queue = const QueueStatus(),
    this.jobs = const [],
    this.isScanning = false,
    this.sseConnected = false,
    this.uploadRevision = 0,
    this.catalogRevision = 0,
  });

  List<BackgroundJob> get activeJobs =>
      jobs.where((j) => j.isActive).toList(growable: false);

  bool get hasActiveTasks => isScanning || queue.isActive || activeJobs.isNotEmpty;

  ActivityState copyWith({
    QueueStatus? queue,
    List<BackgroundJob>? jobs,
    bool? isScanning,
    bool? sseConnected,
    int? uploadRevision,
    int? catalogRevision,
  }) {
    return ActivityState(
      queue: queue ?? this.queue,
      jobs: jobs ?? this.jobs,
      isScanning: isScanning ?? this.isScanning,
      sseConnected: sseConnected ?? this.sseConnected,
      uploadRevision: uploadRevision ?? this.uploadRevision,
      catalogRevision: catalogRevision ?? this.catalogRevision,
    );
  }
}

class ActivityController extends Notifier<ActivityState> {
  @override
  ActivityState build() {
    final isAuthenticated =
        ref.watch(authSessionProvider.select((s) => s.isAuthenticated));
    final enableSse = ref.watch(enableLiveSseProvider);
    final userId = ref.watch(authSessionProvider.select((s) => s.user?.id ?? ''));
    final http = ref.watch(shelfdHttpClientProvider);

    if (!isAuthenticated || http.baseUrl.isEmpty) {
      return const ActivityState();
    }

    // Per-build local cancellation token ensures ref.invalidate restarts SSE cleanly.
    final cancelToken = SseCancellationToken();
    StreamSubscription<ServerEvent>? sub;
    ref.onDispose(() {
      cancelToken.cancel();
      sub?.cancel();
    });

    Future.microtask(() {
      if (ref.mounted && !cancelToken.isCancelled) {
        unawaited(_bootstrap(cancelToken, userId));
      }
    });

    if (enableSse) {
      final sseClient = SseClient(http);
      sub = sseClient
          .connectEvents(
            cancelToken: cancelToken,
            onConnectionChanged: (connected) {
              if (ref.mounted &&
                  !cancelToken.isCancelled &&
                  state.sseConnected != connected) {
                state = state.copyWith(sseConnected: connected);
              }
            },
          )
          .listen((event) {
        if (ref.mounted && !cancelToken.isCancelled) _handleEvent(event, userId);
      });
    }

    return const ActivityState();
  }

  bool _visibleToUser(String jobUserId, String activeUserId) {
    if (jobUserId.isEmpty) return true;
    return activeUserId.isNotEmpty && jobUserId == activeUserId;
  }

  Future<void> _bootstrap(SseCancellationToken token, String userId) async {
    if (!ref.mounted || token.isCancelled) return;
    final api = ref.read(activityApiProvider);
    try {
      final results = await Future.wait([
        api.getQueueStatus().catchError((_) => const QueueStatus()),
        api.listJobs().catchError((_) => const <BackgroundJob>[]),
      ]);
      if (!ref.mounted || token.isCancelled) return;
      final queue = results[0] as QueueStatus;
      final jobs = (results[1] as List<BackgroundJob>)
          .where((j) => _visibleToUser(j.userId, userId))
          .toList();
      final scanRunning = jobs.any(
        (j) => j.kind == BackgroundJobKind.libraryScan && j.isActive,
      );
      state = state.copyWith(
        queue: queue,
        jobs: jobs,
        isScanning: scanRunning,
      );
    } catch (_) {}
  }

  void _handleEvent(ServerEvent event, String userId) {
    switch (event) {
      case QueueStatusEvent(:final status):
        state = state.copyWith(queue: status);
      case JobUpdatedEvent(:final job):
        if (!_visibleToUser(job.userId, userId)) return;
        final next = List<BackgroundJob>.of(state.jobs);
        final idx = next.indexWhere((j) => j.id == job.id);
        if (idx >= 0) {
          next[idx] = job;
        } else {
          next.insert(0, job);
        }
        final scanning = next.any(
          (j) => j.kind == BackgroundJobKind.libraryScan && j.isActive,
        );
        state = state.copyWith(jobs: next, isScanning: scanning);
      case JobRemovedEvent(:final jobId):
        state = state.copyWith(
          jobs: state.jobs.where((j) => j.id != jobId).toList(),
        );
      case JobClearedEvent():
        state = state.copyWith(
          jobs: state.jobs.where((j) => j.isActive).toList(),
        );
      case ScanStatusEvent(:final isScanning):
        state = state.copyWith(
          isScanning: isScanning,
          catalogRevision:
              !isScanning ? state.catalogRevision + 1 : state.catalogRevision,
        );
      case BookUpdatedEvent(:final book):
        if (book != null) ref.read(bookStoreProvider.notifier).upsert(book);
        state = state.copyWith(catalogRevision: state.catalogRevision + 1);
      case BookAddedEvent(:final book):
        if (book != null) ref.read(bookStoreProvider.notifier).upsert(book);
        state = state.copyWith(catalogRevision: state.catalogRevision + 1);
      case UploadJobEvent():
        state = state.copyWith(uploadRevision: state.uploadRevision + 1);
      case UnknownEvent():
        break;
    }
  }

  Future<void> triggerScan() async {
    state = state.copyWith(isScanning: true);
    try {
      await ref.read(activityApiProvider).triggerLibraryScan();
    } catch (_) {
      if (ref.mounted) state = state.copyWith(isScanning: false);
      rethrow;
    }
  }

  Future<void> dismissJob(String jobId) async {
    state = state.copyWith(
      jobs: state.jobs.where((j) => j.id != jobId).toList(),
    );
    await ref.read(activityApiProvider).dismissJob(jobId);
  }

  Future<void> clearFinishedJobs() async {
    state = state.copyWith(
      jobs: state.jobs.where((j) => j.isActive).toList(),
    );
    await ref.read(activityApiProvider).clearFinishedJobs();
  }
}

final activityControllerProvider =
    NotifierProvider<ActivityController, ActivityState>(ActivityController.new);
