class Bookmark {
  final String id;
  final String bookId;
  final String? chapterId;
  final String format;
  final String? bookFileId;
  final int? pageNumber;
  final String? location;
  final String title;
  final double progress;
  final DateTime? createdAt;

  const Bookmark({
    required this.id,
    required this.bookId,
    this.chapterId,
    this.format = 'epub',
    this.bookFileId,
    this.pageNumber,
    this.location,
    required this.title,
    this.progress = 0.0,
    this.createdAt,
  });

  bool get isPdf => format.toLowerCase() == 'pdf';

  factory Bookmark.fromJson(Map<String, dynamic> json) {
    return Bookmark(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      chapterId: json['chapter_id'] as String?,
      format: (json['format'] as String? ?? 'epub').toLowerCase(),
      bookFileId: json['book_file_id'] as String?,
      pageNumber: (json['page_number'] as num?)?.toInt(),
      location: json['location'] as String?,
      title: json['title'] as String? ?? 'Bookmark',
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      createdAt: json['created_at'] != null ? DateTime.tryParse(json['created_at'] as String) : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'book_id': bookId,
      if (chapterId != null) 'chapter_id': chapterId,
      'format': format,
      if (bookFileId != null) 'book_file_id': bookFileId,
      if (pageNumber != null) 'page_number': pageNumber,
      if (location != null) 'location': location,
      'title': title,
      'progress': progress,
      if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
    };
  }

  Bookmark copyWith({
    String? id,
    String? bookId,
    String? chapterId,
    String? format,
    String? bookFileId,
    int? pageNumber,
    String? location,
    String? title,
    double? progress,
    DateTime? createdAt,
  }) {
    return Bookmark(
      id: id ?? this.id,
      bookId: bookId ?? this.bookId,
      chapterId: chapterId ?? this.chapterId,
      format: format ?? this.format,
      bookFileId: bookFileId ?? this.bookFileId,
      pageNumber: pageNumber ?? this.pageNumber,
      location: location ?? this.location,
      title: title ?? this.title,
      progress: progress ?? this.progress,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
