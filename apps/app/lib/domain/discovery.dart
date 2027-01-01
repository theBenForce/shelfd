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
    final rawScore = (json['score'] as num?)?.toDouble();
    final rawDistance = (json['distance'] as num?)?.toDouble();
    final resolvedScore = rawScore ??
        (rawDistance != null ? (1.0 - rawDistance).clamp(0.0, 1.0) : 0.0);
    return SemanticSearchHit(
      bookId: json['book_id'] as String? ?? '',
      bookTitle: json['book_title'] as String? ?? '',
      authorName: json['author_name'] as String? ?? '',
      chapterId: json['chapter_id'] as String?,
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      chapterTitle: json['chapter_title'] as String? ?? '',
      summary: rawSummary.isNotEmpty ? rawSummary : rawContent,
      score: resolvedScore,
      sourceFormat: (json['source_format'] as String? ?? 'epub').toLowerCase(),
      bookFileId: json['book_file_id'] as String?,
      startPage: (json['start_page'] as num?)?.toInt(),
      endPage: (json['end_page'] as num?)?.toInt(),
    );
  }
}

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

  factory BookCitation.fromJson(Map<String, dynamic> json) => BookCitation(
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

  Map<String, dynamic> toJson() => {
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

class BookChatMessage {
  final String role;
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
    final rawTs = json['timestamp'] as String?;
    return BookChatMessage(
      role: json['role'] as String? ?? 'user',
      content: json['content'] as String? ?? '',
      citations: (json['citations'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(BookCitation.fromJson)
          .toList(),
      timestamp: rawTs != null ? (DateTime.tryParse(rawTs) ?? DateTime.now()) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        if (citations.isNotEmpty)
          'citations': citations.map((c) => c.toJson()).toList(),
        'timestamp': timestamp.toIso8601String(),
      };
}

class BookChatResponse {
  final String reply;
  final List<BookCitation> citations;

  const BookChatResponse({required this.reply, this.citations = const []});

  factory BookChatResponse.fromJson(Map<String, dynamic> json) => BookChatResponse(
        reply: json['reply'] as String? ?? json['response'] as String? ?? '',
        citations: (json['citations'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BookCitation.fromJson)
            .toList(),
      );
}

class BookRecap {
  final String bookId;
  final String bookTitle;
  final int chapterIndex;
  final int paragraphOffset;
  final String recap;
  final bool cached;
  final int chaptersIncluded;
  final DateTime? createdAt;

  const BookRecap({
    required this.bookId,
    required this.bookTitle,
    required this.chapterIndex,
    this.paragraphOffset = 0,
    required this.recap,
    this.cached = false,
    this.chaptersIncluded = 0,
    this.createdAt,
  });

  factory BookRecap.fromJson(Map<String, dynamic> json) {
    final rawCreated = json['created_at'] as String?;
    return BookRecap(
      bookId: json['book_id'] as String? ?? '',
      bookTitle: json['book_title'] as String? ?? '',
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      paragraphOffset: (json['paragraph_offset'] as num?)?.toInt() ?? 0,
      recap: json['recap'] as String? ?? '',
      cached: json['cached'] as bool? ?? false,
      chaptersIncluded: (json['chapters_included'] as num?)?.toInt() ?? 0,
      createdAt: rawCreated != null ? DateTime.tryParse(rawCreated) : null,
    );
  }
}

class SynopticCitation {
  final String bookId;
  final String bookTitle;
  final String authorName;
  final String chapterId;
  final String chapterTitle;
  final int chapterIndex;
  final int startParagraph;
  final int endParagraph;
  final String sourceFormat;
  final String? bookFileId;
  final int? startPage;
  final int? endPage;
  final String excerpt;
  final double? cosineDistance;

  const SynopticCitation({
    required this.bookId,
    required this.bookTitle,
    this.authorName = '',
    this.chapterId = '',
    this.chapterTitle = '',
    required this.chapterIndex,
    this.startParagraph = 0,
    this.endParagraph = 0,
    this.sourceFormat = 'epub',
    this.bookFileId,
    this.startPage,
    this.endPage,
    this.excerpt = '',
    this.cosineDistance,
  });

  bool get isPdf => sourceFormat.toLowerCase() == 'pdf';

  String? get pageLabel {
    if (startPage == null || startPage! <= 0) return null;
    if (endPage == null || endPage! <= startPage!) return 'p. $startPage';
    return 'pp. $startPage–$endPage';
  }

  String get chipLabel {
    final pLabel = pageLabel;
    if (isPdf && pLabel != null) return '$bookTitle · $pLabel';
    return '$bookTitle · Ch. $chapterIndex';
  }

  factory SynopticCitation.fromJson(Map<String, dynamic> json) =>
      SynopticCitation(
        bookId: json['book_id'] as String? ?? '',
        bookTitle: json['book_title'] as String? ?? '',
        authorName: json['author_name'] as String? ?? '',
        chapterId: json['chapter_id'] as String? ?? '',
        chapterTitle: json['chapter_title'] as String? ?? '',
        chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
        startParagraph: (json['start_paragraph'] as num?)?.toInt() ?? 0,
        endParagraph: (json['end_paragraph'] as num?)?.toInt() ?? 0,
        sourceFormat: (json['source_format'] as String? ?? 'epub').toLowerCase(),
        bookFileId: json['book_file_id'] as String?,
        startPage: (json['start_page'] as num?)?.toInt(),
        endPage: (json['end_page'] as num?)?.toInt(),
        excerpt: json['excerpt'] as String? ?? '',
        cosineDistance: (json['cosine_distance'] as num?)?.toDouble(),
      );
}

class SynopticPoint {
  final String topic;
  final String description;
  final List<int> citationIndices;

  const SynopticPoint({
    required this.topic,
    required this.description,
    this.citationIndices = const [],
  });

  factory SynopticPoint.fromJson(Map<String, dynamic> json) => SynopticPoint(
        topic: json['topic'] as String? ?? '',
        description: json['description'] as String? ?? '',
        citationIndices: (json['citation_indices'] as List<dynamic>? ?? const [])
            .whereType<num>()
            .map((e) => e.toInt())
            .toList(),
      );
}

class SynopticResult {
  final String summary;
  final List<SynopticPoint> consensusPoints;
  final List<SynopticPoint> divergencePoints;
  final List<SynopticCitation> citations;
  final int booksCovered;

  const SynopticResult({
    required this.summary,
    this.consensusPoints = const [],
    this.divergencePoints = const [],
    this.citations = const [],
    this.booksCovered = 0,
  });

  factory SynopticResult.fromJson(Map<String, dynamic> json) => SynopticResult(
        summary: json['summary'] as String? ?? '',
        consensusPoints: (json['consensus_points'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => SynopticPoint.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        divergencePoints:
            (json['divergence_points'] as List<dynamic>? ?? const [])
                .whereType<Map>()
                .map((e) => SynopticPoint.fromJson(Map<String, dynamic>.from(e)))
                .toList(),
        citations: (json['citations'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => SynopticCitation.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        booksCovered: (json['books_covered'] as num?)?.toInt() ?? 0,
      );
}

class MetadataSearchResult {
  final String id;
  final String title;
  final String author;
  final String? description;
  final String? publisher;
  final int? publishedYear;
  final String? isbn;
  final String? language;
  final List<String> genres;
  final String? series;
  final String? seriesSequence;
  final String? coverUrl;
  final String provider;

  const MetadataSearchResult({
    required this.id,
    required this.title,
    required this.author,
    this.description,
    this.publisher,
    this.publishedYear,
    this.isbn,
    this.language,
    this.genres = const [],
    this.series,
    this.seriesSequence,
    this.coverUrl,
    required this.provider,
  });

  factory MetadataSearchResult.fromJson(Map<String, dynamic> json) =>
      MetadataSearchResult(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? '',
        author: json['author'] as String? ?? '',
        description: json['description'] as String?,
        publisher: json['publisher'] as String?,
        publishedYear: (json['published_year'] as num?)?.toInt(),
        isbn: json['isbn'] as String?,
        language: json['language'] as String?,
        genres: (json['genres'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        series: json['series'] as String?,
        seriesSequence: json['series_sequence']?.toString(),
        coverUrl: json['cover_url'] as String?,
        provider: json['provider'] as String? ?? 'unknown',
      );
}
