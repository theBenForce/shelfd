class SemanticSearchHit {
  final String bookId;
  final String bookTitle;
  final String authorName;
  final String? chapterId;
  final int chapterIndex;
  final String chapterTitle;
  final String summary;
  final double score;
  final String sourceFormat;
  final String? bookFileId;
  final int? startPage;
  final int? endPage;

  const SemanticSearchHit({
    required this.bookId,
    required this.bookTitle,
    required this.authorName,
    this.chapterId,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.summary,
    required this.score,
    this.sourceFormat = 'epub',
    this.bookFileId,
    this.startPage,
    this.endPage,
  });

  bool get isPdf => sourceFormat.toLowerCase() == 'pdf';
  int get matchPercentage => (score * 100).round();

  String? get pageLabel {
    if (startPage == null || startPage! <= 0) return null;
    if (endPage == null || endPage! <= startPage!) return 'p. $startPage';
    return 'pp. $startPage–$endPage';
  }

  factory SemanticSearchHit.fromJson(Map<String, dynamic> json) {
    final rawSummary = (json['summary'] as String? ?? '').trim();
    final rawContent = (json['content'] as String? ?? '').trim();
    return SemanticSearchHit(
      bookId: json['book_id'] as String? ?? '',
      bookTitle: json['book_title'] as String? ?? '',
      authorName: json['author_name'] as String? ?? '',
      chapterId: json['chapter_id'] as String?,
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      chapterTitle: json['chapter_title'] as String? ?? '',
      summary: rawSummary.isNotEmpty ? rawSummary : rawContent,
      score: (json['score'] as num?)?.toDouble() ?? 0.0,
      sourceFormat: (json['source_format'] as String? ?? 'epub').toLowerCase(),
      bookFileId: json['book_file_id'] as String?,
      startPage: (json['start_page'] as num?)?.toInt(),
      endPage: (json['end_page'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'book_id': bookId,
      'book_title': bookTitle,
      'author_name': authorName,
      if (chapterId != null) 'chapter_id': chapterId,
      'chapter_index': chapterIndex,
      'chapter_title': chapterTitle,
      'summary': summary,
      'score': score,
      if (sourceFormat.isNotEmpty && sourceFormat != 'epub')
        'source_format': sourceFormat,
      if (bookFileId != null) 'book_file_id': bookFileId,
      if (startPage != null) 'start_page': startPage,
      if (endPage != null) 'end_page': endPage,
    };
  }
}
