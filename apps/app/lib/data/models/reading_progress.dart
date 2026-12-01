class BookReadingProgress {
  final String format; // 'epub' or 'pdf'
  final String? fileId;
  final int? chapterIndex;
  final int? pageNumber;
  final int? totalPages;
  final double progress;
  final DateTime? updatedAt;

  const BookReadingProgress({
    required this.format,
    this.fileId,
    this.chapterIndex,
    this.pageNumber,
    this.totalPages,
    this.progress = 0.0,
    this.updatedAt,
  });

  factory BookReadingProgress.fromJson(Map<String, dynamic> json) {
    return BookReadingProgress(
      format: (json['format'] as String? ?? 'epub').toLowerCase(),
      fileId: json['file_id'] as String?,
      chapterIndex: (json['chapter_index'] as num?)?.toInt(),
      pageNumber: (json['page_number'] as num?)?.toInt(),
      totalPages: (json['total_pages'] as num?)?.toInt(),
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'format': format,
      if (fileId != null) 'file_id': fileId,
      if (chapterIndex != null) 'chapter_index': chapterIndex,
      if (pageNumber != null) 'page_number': pageNumber,
      if (totalPages != null) 'total_pages': totalPages,
      'progress': progress,
      if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
    };
  }

  BookReadingProgress copyWith({
    String? format,
    String? fileId,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
    double? progress,
    DateTime? updatedAt,
  }) {
    return BookReadingProgress(
      format: format ?? this.format,
      fileId: fileId ?? this.fileId,
      chapterIndex: chapterIndex ?? this.chapterIndex,
      pageNumber: pageNumber ?? this.pageNumber,
      totalPages: totalPages ?? this.totalPages,
      progress: progress ?? this.progress,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
