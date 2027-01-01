import 'book.dart';
import 'ingestion.dart';

class BackgroundJobKind {
  static const String plugin = 'plugin';
  static const String libraryScan = 'library_scan';
  static const String aiIndexing = 'ai_indexing';
  static const String uploadIngest = 'upload_ingest';
  static const String readalongSync = 'readalong_sync';
}

class BackgroundJob {
  final String id;
  final String kind;
  final String userId;
  final String title;
  final String? subtitle;
  final String status;
  final int current;
  final int total;
  final String? itemTitle;
  final double itemProgressPct;
  final String? message;
  final String? error;
  final Map<String, dynamic>? metadata;
  final DateTime? startedAt;
  final DateTime? updatedAt;
  final DateTime? completedAt;

  const BackgroundJob({
    required this.id,
    required this.kind,
    this.userId = '',
    required this.title,
    this.subtitle,
    this.status = 'running',
    this.current = 0,
    this.total = 0,
    this.itemTitle,
    this.itemProgressPct = 0,
    this.message,
    this.error,
    this.metadata,
    this.startedAt,
    this.updatedAt,
    this.completedAt,
  });

  bool get isQueued => status == 'queued';
  bool get isRunning => status == 'running';
  bool get isActive => isQueued || isRunning;
  bool get isCompleted => status == 'completed';
  bool get isFailed => status == 'failed';
  bool get isFinished => isCompleted || isFailed;

  bool get isIndeterminate {
    if (!isActive) return false;
    if (kind == BackgroundJobKind.plugin && total <= 1 && itemProgressPct <= 0) {
      return true;
    }
    return total <= 0 && itemProgressPct <= 0;
  }

  double get progressFraction {
    if (isCompleted) return 1.0;
    if (total > 1) {
      if (itemProgressPct > 0 && kind == BackgroundJobKind.plugin) {
        final done = (current > 0 ? current - 1 : 0).clamp(0, total);
        return ((done + (itemProgressPct / 100.0).clamp(0.0, 1.0)) / total)
            .clamp(0.0, 1.0);
      }
      return (current / total).clamp(0.0, 1.0);
    }
    if (itemProgressPct > 0) return (itemProgressPct / 100.0).clamp(0.0, 1.0);
    if (kind == BackgroundJobKind.plugin) return 0.0;
    if (total == 1 && current >= 1) return 1.0;
    return 0.0;
  }

  String get kindLabel => switch (kind) {
        BackgroundJobKind.plugin =>
          (metadata?['plugin']?.toString().trim().isNotEmpty ?? false)
              ? metadata!['plugin'].toString().trim()
              : 'Plugin',
        BackgroundJobKind.libraryScan => 'Library Scan',
        BackgroundJobKind.aiIndexing => 'AI Indexing',
        BackgroundJobKind.uploadIngest => 'Upload',
        BackgroundJobKind.readalongSync => 'Read-Along Sync',
        _ => 'Task',
      };

  String get displayTitle => title.trim().isNotEmpty ? title.trim() : kindLabel;

  String get displayStatusMessage {
    if (isFailed) {
      if (error != null && error!.trim().isNotEmpty) return error!.trim();
      if (message != null && message!.trim().isNotEmpty) return message!.trim();
      return 'Task failed';
    }
    if (message != null && message!.trim().isNotEmpty) return message!.trim();
    if (isCompleted) return 'Completed';
    if (isQueued) return 'Queued';
    return 'Processing...';
  }

  factory BackgroundJob.fromJson(Map<String, dynamic> json) => BackgroundJob(
        id: json['id']?.toString() ?? '',
        kind: json['kind']?.toString() ?? BackgroundJobKind.plugin,
        userId: json['user_id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        subtitle: json['subtitle'] as String?,
        status: json['status']?.toString() ?? 'running',
        current: (json['current'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        itemTitle: json['item_title'] as String?,
        itemProgressPct: (json['item_progress_pct'] as num?)?.toDouble() ?? 0,
        message: json['message'] as String?,
        error: json['error'] as String?,
        metadata: json['metadata'] is Map
            ? Map<String, dynamic>.from(json['metadata'] as Map)
            : null,
        startedAt: json['started_at'] != null
            ? DateTime.tryParse(json['started_at'].toString())
            : null,
        updatedAt: json['updated_at'] != null
            ? DateTime.tryParse(json['updated_at'].toString())
            : null,
        completedAt: json['completed_at'] != null
            ? DateTime.tryParse(json['completed_at'].toString())
            : null,
      );
}

class QueueStatus {
  final int totalChapters;
  final int indexedChapters;
  final int pendingChapters;
  final int pendingUploads;
  final int stagedUploads;
  final double progressPercent;
  final bool isActive;
  final String? currentBook;
  final String? currentChapter;
  final String? currentTask;

  const QueueStatus({
    this.totalChapters = 0,
    this.indexedChapters = 0,
    this.pendingChapters = 0,
    this.pendingUploads = 0,
    this.stagedUploads = 0,
    this.progressPercent = 0.0,
    this.isActive = false,
    this.currentBook,
    this.currentChapter,
    this.currentTask,
  });

  factory QueueStatus.fromJson(Map<String, dynamic> json) => QueueStatus(
        totalChapters: (json['total_chapters'] as num?)?.toInt() ?? 0,
        indexedChapters: (json['indexed_chapters'] as num?)?.toInt() ?? 0,
        pendingChapters: (json['pending_chapters'] as num?)?.toInt() ?? 0,
        pendingUploads: (json['pending_uploads'] as num?)?.toInt() ?? 0,
        stagedUploads: (json['staged_uploads'] as num?)?.toInt() ?? 0,
        progressPercent: (json['progress_percent'] as num?)?.toDouble() ?? 0.0,
        isActive: json['is_active'] as bool? ?? false,
        currentBook: json['current_book'] as String?,
        currentChapter: json['current_chapter'] as String?,
        currentTask: json['current_task'] as String?,
      );
}

sealed class ServerEvent {
  const ServerEvent();
}

final class QueueStatusEvent extends ServerEvent {
  final QueueStatus status;
  const QueueStatusEvent(this.status);
}

final class JobUpdatedEvent extends ServerEvent {
  final BackgroundJob job;
  const JobUpdatedEvent(this.job);
}

final class JobRemovedEvent extends ServerEvent {
  final String jobId;
  final String userId;
  const JobRemovedEvent({required this.jobId, this.userId = ''});
}

final class JobClearedEvent extends ServerEvent {
  final String userId;
  const JobClearedEvent({this.userId = ''});
}

final class ScanStatusEvent extends ServerEvent {
  final bool isScanning;
  final String? message;
  const ScanStatusEvent({required this.isScanning, this.message});
}

final class BookUpdatedEvent extends ServerEvent {
  final String bookId;
  final Book? book;
  const BookUpdatedEvent({required this.bookId, this.book});
}

final class BookAddedEvent extends ServerEvent {
  final Book? book;
  const BookAddedEvent({this.book});
}

final class UploadJobEvent extends ServerEvent {
  final String? jobId;
  final String? status;
  final StagedUploadJob? job;
  const UploadJobEvent({this.jobId, this.status, this.job});
}

final class UnknownEvent extends ServerEvent {
  final String name;
  final Map<String, dynamic> payload;
  const UnknownEvent(this.name, this.payload);
}
