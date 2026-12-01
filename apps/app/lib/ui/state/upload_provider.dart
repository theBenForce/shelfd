import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/models/book.dart';
import '../../data/models/upload_job.dart';
import '../../data/services/api_service.dart';
import 'providers.dart';

class PickedEpubFile {
  final String name;
  final String? path;
  final List<int>? bytes;
  final Future<List<int>> Function()? readBytes;
  final Stream<List<int>> Function()? openRead;
  final Future<int> Function()? length;
  final Object? webBlob;
  final String? coverName;
  final List<int>? coverBytes;
  final Future<List<int>> Function()? readCoverBytes;
  final Object? coverWebBlob;

  const PickedEpubFile({
    required this.name,
    this.path,
    this.bytes,
    this.readBytes,
    this.openRead,
    this.length,
    this.webBlob,
    this.coverName,
    this.coverBytes,
    this.readCoverBytes,
    this.coverWebBlob,
  });

  bool get hasStreamSource =>
      (openRead != null && length != null) || webBlob != null;

  Future<List<int>> getBytes() async {
    if (bytes != null && bytes!.isNotEmpty) return bytes!;
    if (readBytes != null) return await readBytes!();
    return const [];
  }

  Future<List<int>?> getCoverBytes() async {
    if (coverBytes != null && coverBytes!.isNotEmpty) return coverBytes!;
    if (readCoverBytes != null) return await readCoverBytes!();
    return null;
  }
}

typedef PickedUploadFile = PickedEpubFile;

class UploadState {
  final bool isUploading;
  final double? uploadProgress; // 0.0 to 1.0
  final String? currentBatchStatus;
  final List<StagedUploadJob> stagedJobs;
  final String? selectedJobId;
  final bool isLoadingJobs;
  final bool autoCommit;
  final String? error;
  final Map<String, int> coverVersions;

  const UploadState({
    this.isUploading = false,
    this.uploadProgress,
    this.currentBatchStatus,
    this.stagedJobs = const [],
    this.selectedJobId,
    this.isLoadingJobs = false,
    this.autoCommit = false,
    this.error,
    this.coverVersions = const {},
  });

  StagedUploadJob? get selectedJob {
    if (stagedJobs.isEmpty) return null;
    if (selectedJobId == null) return stagedJobs.first;
    return stagedJobs.firstWhere(
      (j) => j.jobId == selectedJobId,
      orElse: () => stagedJobs.first,
    );
  }

  static bool _isJobIncomplete(StagedUploadJob j) {
    if (j.warnings.isNotEmpty) return true;
    if (j.metadata.authors.isEmpty ||
        (j.metadata.authors.length == 1 &&
            j.metadata.authors.first.trim().toLowerCase() == 'unknown')) {
      return true;
    }
    final t = j.metadata.title.trim();
    if (t.isEmpty || t.toLowerCase() == 'untitled') {
      return true;
    }
    return false;
  }

  List<StagedUploadJob> get readyJobs =>
      stagedJobs.where((j) => !_isJobIncomplete(j)).toList();

  List<StagedUploadJob> get incompleteJobs =>
      stagedJobs.where(_isJobIncomplete).toList();

  int get readyCount => readyJobs.length;
  int get warningsCount => incompleteJobs.length;

  UploadState copyWith({
    bool? isUploading,
    double? uploadProgress,
    bool clearUploadProgress = false,
    String? currentBatchStatus,
    bool clearCurrentBatchStatus = false,
    List<StagedUploadJob>? stagedJobs,
    String? selectedJobId,
    bool clearSelectedJobId = false,
    bool? isLoadingJobs,
    bool? autoCommit,
    String? error,
    bool clearError = false,
    Map<String, int>? coverVersions,
  }) {
    return UploadState(
      isUploading: isUploading ?? this.isUploading,
      uploadProgress: clearUploadProgress ? null : (uploadProgress ?? this.uploadProgress),
      currentBatchStatus: clearCurrentBatchStatus ? null : (currentBatchStatus ?? this.currentBatchStatus),
      stagedJobs: stagedJobs ?? this.stagedJobs,
      selectedJobId: clearSelectedJobId ? null : (selectedJobId ?? this.selectedJobId),
      isLoadingJobs: isLoadingJobs ?? this.isLoadingJobs,
      autoCommit: autoCommit ?? this.autoCommit,
      error: clearError ? null : (error ?? this.error),
      coverVersions: coverVersions ?? this.coverVersions,
    );
  }
}

class UploadNotifier extends Notifier<UploadState> {
  @override
  UploadState build() {
    final storage = ref.watch(storageServiceProvider);
    final autoCommit = storage.getAutoCommitUploads();

    // Listen to queueProvider for staged count changes
    ref.listen(queueProvider, (previous, next) {
      final prevStaged = previous?.status?.stagedUploads ?? 0;
      final nextStaged = next.status?.stagedUploads ?? 0;
      if (prevStaged != nextStaged && !state.isUploading && !state.isLoadingJobs) {
        loadStagedJobs();
      }
    });

    ref.listen(authProvider, (previous, next) {
      if (previous?.user != next.user && next.user != null) {
        loadStagedJobs();
      }
    });

    Future.microtask(() => loadStagedJobs());

    return UploadState(autoCommit: autoCommit);
  }

  Future<void> loadStagedJobs() => _loadStagedJobs();

  Future<void> _loadStagedJobs({bool preserveError = false}) async {
    state = state.copyWith(
      isLoadingJobs: true,
      clearError: !preserveError,
    );
    final bookRepo = ref.read(bookRepositoryProvider);
    try {
      final jobs = await bookRepo.getStagedUploadJobs();
      if (!ref.mounted) return;
      final currentSelected = state.selectedJobId;
      String? nextSelected = currentSelected;
      if (jobs.isNotEmpty) {
        if (currentSelected == null || !jobs.any((j) => j.jobId == currentSelected)) {
          nextSelected = jobs.first.jobId;
        }
      } else {
        nextSelected = null;
      }
      state = state.copyWith(
        stagedJobs: jobs,
        selectedJobId: nextSelected,
        isLoadingJobs: false,
      );
    } catch (e) {
      if (e is ApiException && e.statusCode == 401) {
        await ref.read(storageServiceProvider).clearAuthToken();
        ref.read(apiServiceProvider).updateConnection(newToken: '');
      }
      if (!ref.mounted) return;
      state = state.copyWith(
        isLoadingJobs: false,
        error: e.toString(),
      );
    }
  }

  void selectJob(String? jobId) {
    state = state.copyWith(selectedJobId: jobId);
  }

  void updateStagedMetadata(String jobId, StagedMetadata metadata) {
    final index = state.stagedJobs.indexWhere((j) => j.jobId == jobId);
    if (index >= 0) {
      final updatedJobs = List<StagedUploadJob>.from(state.stagedJobs);
      final current = updatedJobs[index];
      final newWarnings = <String>[];
      final formatLabel = metadata.bookType == 'audiobook'
          ? 'audiobook'
          : (metadata.bookType == 'pdf' ? 'PDF' : 'EPUB');
      if (metadata.authors.isEmpty ||
          (metadata.authors.length == 1 && metadata.authors[0].toLowerCase() == 'unknown')) {
        newWarnings.add('No author found in $formatLabel metadata');
      }
      if (metadata.title == 'Untitled' || metadata.title.isEmpty) {
        newWarnings.add('No title found in $formatLabel metadata');
      }

      // Check duplicate against library state
      final libraryBooks = ref.read(libraryProvider).books;
      final targetTitle = metadata.title.trim().toLowerCase();
      final targetAuthor = metadata.primaryAuthor.trim().toLowerCase();
      final isDuplicate = libraryBooks.any((b) =>
          b.title.trim().toLowerCase() == targetTitle &&
          (b.authors.isEmpty
              ? targetAuthor == 'unknown'
              : b.authors.any((a) => a.name.trim().toLowerCase() == targetAuthor)));

      if (isDuplicate) {
        newWarnings.add('Book already exists in library');
      }

      updatedJobs[index] = current.copyWith(
        metadata: metadata.copyWith(isDuplicate: isDuplicate),
        warnings: newWarnings,
        isDuplicate: isDuplicate,
      );
      state = state.copyWith(stagedJobs: updatedJobs);
    }
  }

  Future<void> toggleAutoCommit(bool enabled) async {
    final storage = ref.read(storageServiceProvider);
    await storage.saveAutoCommitUploads(enabled);
    state = state.copyWith(autoCommit: enabled);
  }

  Future<int> uploadFiles(List<PickedUploadFile> files) => uploadEpubFiles(files);

  Future<int> uploadEpubFiles(List<PickedEpubFile> files) async {
    if (files.isEmpty) return 0;

    state = state.copyWith(
      isUploading: true,
      uploadProgress: 0.0,
      clearError: true,
    );

    final bookRepo = ref.read(bookRepositoryProvider);
    final autoCommit = state.autoCommit;
    int successCount = 0;
    String? lastError;

    for (int i = 0; i < files.length; i++) {
      final file = files[i];
      final currentNum = i + 1;
      final total = files.length;
      final baseProgress = i / total;

      state = state.copyWith(
        uploadProgress: baseProgress,
        currentBatchStatus: 'Staging $currentNum of $total: ${file.name}',
      );

      try {
        final StagedUploadJob staged;
        if (file.hasStreamSource) {
          final coverBytes = file.coverWebBlob == null
              ? await file.getCoverBytes()
              : null;
          staged = await bookRepo.stageUploadStream(
            filename: file.name,
            openRead: file.openRead,
            length: file.length,
            webBlob: file.webBlob,
            coverFilename: file.coverName,
            coverBytes: coverBytes,
            coverWebBlob: file.coverWebBlob,
            onProgress: (sent, totalBytes) {
              if (!ref.mounted || totalBytes <= 0) return;
              final fileFrac = (sent / totalBytes).clamp(0.0, 1.0);
              state = state.copyWith(
                uploadProgress: (i + fileFrac) / total,
              );
            },
          );
        } else {
          final bytes = await file.getBytes();
          if (bytes.isEmpty) continue;
          final coverBytes = await file.getCoverBytes();

          staged = await bookRepo.stageUpload(
            filename: file.name,
            bytes: bytes,
            coverFilename: file.coverName,
            coverBytes: coverBytes,
          );
        }
        successCount++;

        final isDup = staged.isDuplicate ||
            staged.warnings.any((w) => w.toLowerCase().contains('already exists'));

        if (autoCommit && !isDup) {
          state = state.copyWith(
            currentBatchStatus: 'Auto-committing $currentNum of $total: ${staged.metadata.title}',
          );
          final book = await bookRepo.commitUpload(staged.jobId, staged.metadata);
          if (book != null && ref.mounted) {
            ref.read(libraryProvider.notifier).addBook(book);
          }
        }
      } catch (e) {
        debugPrint('Error uploading ${file.name}: $e');
        lastError = e is ApiException
            ? '${file.name}: ${e.message}'
            : 'Failed to upload ${file.name}: $e';
      }
    }

    if (!ref.mounted) return successCount;
    state = state.copyWith(
      isUploading: false,
      clearUploadProgress: true,
      clearCurrentBatchStatus: true,
      error: lastError,
    );

    await _loadStagedJobs(preserveError: lastError != null);
    if (ref.mounted) {
      ref.read(queueProvider.notifier).refresh();
    }
    return successCount;
  }

  Future<Book?> commitJob(String jobId, StagedMetadata metadata) async {
    final bookRepo = ref.read(bookRepositoryProvider);
    state = state.copyWith(clearError: true);
    try {
      final book = await bookRepo.commitUpload(jobId, metadata);
      if (!ref.mounted) return book;
      if (book != null) {
        ref.read(libraryProvider.notifier).addBook(book);
      }

      final updatedJobs = state.stagedJobs.where((j) => j.jobId != jobId).toList();
      String? nextSelected;
      if (updatedJobs.isNotEmpty) {
        nextSelected = updatedJobs.first.jobId;
      }
      state = state.copyWith(
        stagedJobs: updatedJobs,
        selectedJobId: nextSelected,
        clearError: true,
      );

      ref.read(queueProvider.notifier).refresh();
      return book;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(error: 'Failed to commit upload: $e');
      }
      return null;
    }
  }

  Future<int> commitAllReady() async {
    final readyJobs = state.readyJobs;
    if (readyJobs.isEmpty) return 0;

    state = state.copyWith(isUploading: true, clearError: true);
    final bookRepo = ref.read(bookRepositoryProvider);
    int committed = 0;

    for (int i = 0; i < readyJobs.length; i++) {
      final job = readyJobs[i];
      if (!ref.mounted) return committed;
      state = state.copyWith(
        uploadProgress: i / readyJobs.length,
        currentBatchStatus: 'Committing ${i + 1} of ${readyJobs.length}: ${job.metadata.title}',
      );

      try {
        final book = await bookRepo.commitUpload(job.jobId, job.metadata);
        if (book != null && ref.mounted) {
          ref.read(libraryProvider.notifier).addBook(book);
        }
        committed++;
      } catch (e) {
        debugPrint('Error batch committing ${job.jobId}: $e');
      }
    }

    if (!ref.mounted) return committed;
    state = state.copyWith(
      isUploading: false,
      clearUploadProgress: true,
      clearCurrentBatchStatus: true,
    );

    await loadStagedJobs();
    if (ref.mounted) {
      ref.read(queueProvider.notifier).refresh();
    }
    return committed;
  }

  Future<void> discardJob(String jobId) async {
    final bookRepo = ref.read(bookRepositoryProvider);
    try {
      await bookRepo.deleteUploadJob(jobId);
      if (!ref.mounted) return;
      final updatedJobs = state.stagedJobs.where((j) => j.jobId != jobId).toList();
      String? nextSelected;
      if (updatedJobs.isNotEmpty) {
        nextSelected = updatedJobs.first.jobId;
      }
      state = state.copyWith(
        stagedJobs: updatedJobs,
        selectedJobId: nextSelected,
      );
      ref.read(queueProvider.notifier).refresh();
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(error: 'Failed to discard upload: $e');
      }
    }
  }

  Future<void> replaceJobCover({
    required String jobId,
    required String filename,
    required List<int> bytes,
  }) async {
    final bookRepo = ref.read(bookRepositoryProvider);
    await bookRepo.uploadJobCover(
      jobId: jobId,
      filename: filename,
      bytes: bytes,
    );
    if (!ref.mounted) return;

    final updatedVersions = Map<String, int>.from(state.coverVersions);
    updatedVersions[jobId] = (updatedVersions[jobId] ?? 0) + 1;

    final index = state.stagedJobs.indexWhere((j) => j.jobId == jobId);
    if (index >= 0) {
      final updatedJobs = List<StagedUploadJob>.from(state.stagedJobs);
      updatedJobs[index] = updatedJobs[index].copyWith(hasCover: true);
      state = state.copyWith(
        stagedJobs: updatedJobs,
        coverVersions: updatedVersions,
      );
    } else {
      state = state.copyWith(coverVersions: updatedVersions);
    }
  }

  Future<void> clearAllStaged() async {
    final bookRepo = ref.read(bookRepositoryProvider);
    state = state.copyWith(isUploading: true);
    for (final job in state.stagedJobs) {
      try {
        await bookRepo.deleteUploadJob(job.jobId);
      } catch (_) {}
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      isUploading: false,
      stagedJobs: const [],
      clearSelectedJobId: true,
    );
    ref.read(queueProvider.notifier).refresh();
  }
}

final uploadProvider = NotifierProvider<UploadNotifier, UploadState>(UploadNotifier.new);
