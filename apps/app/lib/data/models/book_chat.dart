class BookCitation {
  final String chapterId;
  final int chapterIndex;
  final String? chapterTitle;
  final int? startParagraph;
  final int? endParagraph;
  final String sourceFormat;
  final String? bookFileId;
  final int? startPage;
  final int? endPage;
  final String? excerpt;
  final String summary;

  const BookCitation({
    this.chapterId = '',
    required this.chapterIndex,
    this.chapterTitle,
    this.startParagraph,
    this.endParagraph,
    this.sourceFormat = 'epub',
    this.bookFileId,
    this.startPage,
    this.endPage,
    this.excerpt,
    required this.summary,
  });

  bool get isPdf => sourceFormat.toLowerCase() == 'pdf';

  String? get pageLabel {
    if (startPage == null || startPage! <= 0) return null;
    if (endPage == null || endPage! <= startPage!) return 'p. $startPage';
    return 'pp. $startPage–$endPage';
  }

  BookCitation copyWith({
    String? chapterId,
    int? chapterIndex,
    String? chapterTitle,
    int? startParagraph,
    int? endParagraph,
    String? sourceFormat,
    String? bookFileId,
    int? startPage,
    int? endPage,
    String? excerpt,
    String? summary,
  }) {
    return BookCitation(
      chapterId: chapterId ?? this.chapterId,
      chapterIndex: chapterIndex ?? this.chapterIndex,
      chapterTitle: chapterTitle ?? this.chapterTitle,
      startParagraph: startParagraph ?? this.startParagraph,
      endParagraph: endParagraph ?? this.endParagraph,
      sourceFormat: sourceFormat ?? this.sourceFormat,
      bookFileId: bookFileId ?? this.bookFileId,
      startPage: startPage ?? this.startPage,
      endPage: endPage ?? this.endPage,
      excerpt: excerpt ?? this.excerpt,
      summary: summary ?? this.summary,
    );
  }

  factory BookCitation.fromJson(Map<String, dynamic> json) {
    return BookCitation(
      chapterId: json['chapter_id'] as String? ?? '',
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      chapterTitle: json['chapter_title'] as String?,
      startParagraph: (json['start_paragraph'] as num?)?.toInt(),
      endParagraph: (json['end_paragraph'] as num?)?.toInt(),
      sourceFormat: (json['source_format'] as String? ?? 'epub').toLowerCase(),
      bookFileId: json['book_file_id'] as String?,
      startPage: (json['start_page'] as num?)?.toInt(),
      endPage: (json['end_page'] as num?)?.toInt(),
      excerpt: json['excerpt'] as String?,
      summary: json['summary'] as String? ?? json['excerpt'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'chapter_id': chapterId,
      'chapter_index': chapterIndex,
      if (chapterTitle != null) 'chapter_title': chapterTitle,
      if (startParagraph != null) 'start_paragraph': startParagraph,
      if (endParagraph != null) 'end_paragraph': endParagraph,
      if (sourceFormat.isNotEmpty && sourceFormat != 'epub')
        'source_format': sourceFormat,
      if (bookFileId != null) 'book_file_id': bookFileId,
      if (startPage != null) 'start_page': startPage,
      if (endPage != null) 'end_page': endPage,
      if (excerpt != null) 'excerpt': excerpt,
      'summary': summary,
    };
  }
}

class BookChatMessage {
  final String role; // 'user', 'assistant', 'system'
  final String content;
  final List<BookCitation> citations;
  final DateTime timestamp;

  BookChatMessage({
    required this.role,
    required this.content,
    this.citations = const [],
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  factory BookChatMessage.fromJson(Map<String, dynamic> json) {
    return BookChatMessage(
      role: json['role'] as String? ?? 'user',
      content: json['content'] as String? ?? '',
      citations: (json['citations'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map((c) => BookCitation.fromJson(c))
          .toList(),
      timestamp: json['timestamp'] != null
          ? DateTime.tryParse(json['timestamp'] as String) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'role': role,
      'content': content,
      if (citations.isNotEmpty) 'citations': citations.map((c) => c.toJson()).toList(),
      'timestamp': timestamp.toIso8601String(),
    };
  }
}

class BookChatResponse {
  final String reply;
  final List<BookCitation> citations;

  const BookChatResponse({
    required this.reply,
    this.citations = const [],
  });

  factory BookChatResponse.fromJson(Map<String, dynamic> json) {
    return BookChatResponse(
      reply: json['reply'] as String? ?? json['response'] as String? ?? '',
      citations: (json['citations'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map((c) => BookCitation.fromJson(c))
          .toList(),
    );
  }
}
