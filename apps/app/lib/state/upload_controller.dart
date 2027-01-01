import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/ingestion.dart';
import '../platform/files/book_file_picker.dart';
import 'activity_controller.dart';
import 'book_store.dart';
import 'session_controller.dart';

class PendingUploadItem {
  final String id;
  final String filename;
  final int bytesSent;
  final int bytesTotal;
  final bool isUploading;
  final String? errorMessage;

  const PendingUploadItem({
    required this.id,
    required this.filename,
    this.bytesSent = 0,
    this.bytesTotal = 0,
    this.isUploading = false,
    this.errorMessage,
  });

  double get progress =>
      bytesTotal > 0 ? (bytesSent / bytesTotal).clamp(0.0, 1.0) : 0.0;

  PendingUploadItem copyWith({
    int? bytesSent,
    int? bytesTotal,
    bool? isUploading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PendingUploadItem(
      id: id,
      filename: filename,
      bytesSent: bytesSent ?? this.bytesSent,
      bytesTotal: bytesTotal ?? this.bytesTotal,
      isUploading: isUploading ?? this.isUploading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class UploadState {
  final List<PendingUploadItem> pending;
  final List<StagedUploadJob> stagedJobs;
  final List<StagedUploadJob> recentJobs;
  final bool isLoading;
  final bool isCommitting;
  final String? errorMessage;
  final String? lastNotice;

  const UploadState({
    this.pending = const [],
    this.stagedJobs = const [],
    this.recentJobs = const [],
    this.isLoading = false,
    this.isCommitting = false,
    this.errorMessage,
    this.lastNotice,
  });

  List<StagedUploadJob> get readyJobs => stagedJobs
      .where((j) =>
          !j.isDuplicate &&
          j.metadata.title.trim().isNotEmpty &&
          j.metadata.title != 'Untitled')
      .toList(growable: false);

  UploadState copyWith({
    List<PendingUploadItem>? pending,
    List<StagedUploadJob>? stagedJobs,
    List<StagedUploadJob>? recentJobs,
    bool? isLoading,
    bool? isCommitting,
    String? errorMessage,
    bool clearError = false,
    String? lastNotice,
    bool clearNotice = false,
  }) {
    return UploadState(
      pending: pending ?? this.pending,
      stagedJobs: stagedJobs ?? this.stagedJobs,
      recentJobs: recentJobs ?? this.recentJobs,
      isLoading: isLoading ?? this.isLoading,
      isCommitting: isCommitting ?? this.isCommitting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastNotice: clearNotice ? null : (lastNotice ?? this.lastNotice),
    );
  }
}

class UploadController extends Notifier<UploadState> {
  int _itemSeq = 0;
  bool _disposed = false;

  @override
  UploadState build() {
    ref.watch(activeScopeKeyProvider);
    final isAuth =
        ref.watch(authSessionProvider.select((s) => s.isAuthenticated));
    _disposed = false;
    ref.onDispose(() => _disposed = true);

    ref.listen<int>(
      activityControllerProvider.select((s) => s.uploadRevision),
      (prev, next) {
        if (prev != null && next != prev && isAuth) {
          unawaited(refreshStagedJobs());
        }
      },
    );

    if (!isAuth) return const UploadState();
    Future.microtask(refreshStagedJobs);
    return const UploadState(isLoading: true);
  }

  Future<void> refreshStagedJobs() async {
    try {
      final api = ref.read(uploadApiProvider);
      final results = await Future.wait([
        api.listStagedJobs(),
        api.listRecentJobs().catchError((_) => const <StagedUploadJob>[]),
      ]);
      if (_disposed) return;
      final staged = results[0];
      final recent = results[1]
          .where((j) => j.status.toLowerCase() != 'staged')
          .toList(growable: false);
      state = state.copyWith(
        stagedJobs: staged,
        recentJobs: recent,
        isLoading: false,
        clearError: true,
      );
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  String buildJobCoverUrl(String jobId) =>
      ref.read(uploadApiProvider).buildJobCoverUrl(jobId);

  Future<void> enqueueFiles(List<PickedBookFile> files) async {
    if (files.isEmpty) return;
    final api = ref.read(uploadApiProvider);
    final autoCommit = ref.read(readerPreferencesProvider).autoCommitUploads;
    final added = <PendingUploadItem>[
      for (final f in files)
        PendingUploadItem(
          id: 'up_${++_itemSeq}',
          filename: f.name,
          bytesTotal: f.bytes?.length ?? 0,
        ),
    ];
    state = state.copyWith(
      pending: [...state.pending, ...added],
      clearError: true,
      clearNotice: true,
    );

    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final itemId = added[i].id;
      _patchPending(itemId, (p) => p.copyWith(isUploading: true));
      try {
        final staged = await api.stageUpload(
          file,
          onProgress: (sent, total) {
            if (_disposed) return;
            _patchPending(
              itemId,
              (p) => p.copyWith(bytesSent: sent, bytesTotal: total),
            );
          },
        );
        if (_disposed) return;
        state = state.copyWith(
          pending: state.pending.where((p) => p.id != itemId).toList(),
          stagedJobs: [
            staged,
            ...state.stagedJobs.where((j) => j.jobId != staged.jobId),
          ],
        );
        if (autoCommit &&
            !staged.isDuplicate &&
            staged.metadata.title != 'Untitled' &&
            staged.warnings.isEmpty) {
          await commitJob(staged.jobId);
        }
      } catch (e) {
        if (_disposed) return;
        _patchPending(
          itemId,
          (p) => p.copyWith(isUploading: false, errorMessage: e.toString()),
        );
      }
    }
  }

  void _patchPending(
    String id,
    PendingUploadItem Function(PendingUploadItem) update,
  ) {
    state = state.copyWith(
      pending: [
        for (final item in state.pending)
          if (item.id == id) update(item) else item,
      ],
    );
  }

  void dismissPending(String id) {
    state = state.copyWith(
      pending: state.pending.where((p) => p.id != id).toList(),
    );
  }

  void updateJobMetadata(String jobId, StagedMetadata metadata) {
    state = state.copyWith(
      stagedJobs: [
        for (final j in state.stagedJobs)
          if (j.jobId == jobId) j.copyWith(metadata: metadata) else j,
      ],
    );
  }

  Future<void> uploadJobCover(
    String jobId,
    List<int> bytes,
    String filename,
  ) async {
    final updated = await ref
        .read(uploadApiProvider)
        .uploadJobCover(jobId, bytes: bytes, filename: filename);
    if (_disposed) return;
    state = state.copyWith(
      stagedJobs: [
        for (final j in state.stagedJobs)
          if (j.jobId == jobId) updated else j,
      ],
    );
  }

  Future<void> fetchJobCover(String jobId, String coverUrl) async {
    final updated =
        await ref.read(uploadApiProvider).fetchJobCover(jobId, coverUrl);
    if (_disposed) return;
    state = state.copyWith(
      stagedJobs: [
        for (final j in state.stagedJobs)
          if (j.jobId == jobId) updated else j,
      ],
    );
  }

  Future<void> commitJob(String jobId, {StagedMetadata? override}) async {
    final job = state.stagedJobs.where((j) => j.jobId == jobId).firstOrNull;
    if (job == null) return;
    final metadata = override ?? job.metadata;
    state = state.copyWith(isCommitting: true, clearError: true);
    try {
      final result = await ref.read(uploadApiProvider).commitJob(jobId, metadata);
      if (_disposed) return;
      if (result.book != null) {
        ref.read(bookStoreProvider.notifier).upsert(result.book!);
      }
      state = state.copyWith(
        stagedJobs: state.stagedJobs.where((j) => j.jobId != jobId).toList(),
        isCommitting: false,
        lastNotice: result.queuedAsync
            ? 'Queued "${metadata.title}" for background ingestion.'
            : 'Added "${metadata.title}" to library.',
      );
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(isCommitting: false, errorMessage: e.toString());
    }
  }

  Future<int> approveAllReady() async {
    final targets = List<StagedUploadJob>.of(state.readyJobs);
    var committed = 0;
    for (final job in targets) {
      if (_disposed) break;
      await commitJob(job.jobId);
      committed++;
    }
    return committed;
  }

  Future<void> discardJob(String jobId) async {
    state = state.copyWith(
      stagedJobs: state.stagedJobs.where((j) => j.jobId != jobId).toList(),
    );
    await ref.read(uploadApiProvider).deleteJob(jobId);
  }
}

final uploadControllerProvider =
    NotifierProvider<UploadController, UploadState>(UploadController.new);
