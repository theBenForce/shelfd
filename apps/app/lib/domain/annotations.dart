import 'dart:convert';

enum HighlightTone {
  yellow('yellow', 'Yellow', 0xFFF9E88B, 0xFFFFF3CD, 0xFF8D7300),
  blue('blue', 'Blue', 0xFFBEE3F8, 0xFFCFE2FF, 0xFF1565C0),
  pink('pink', 'Pink', 0xFFFBB6CE, 0xFFF8D7DA, 0xFFC2185B),
  orange('orange', 'Orange', 0xFFFEEBC8, 0xFFFFE0B2, 0xFFE65100);

  final String name;
  final String label;
  final int lightArgb;
  final int cardArgb;
  final int darkArgb;

  const HighlightTone(
    this.name,
    this.label,
    this.lightArgb,
    this.cardArgb,
    this.darkArgb,
  );

  static HighlightTone fromName(String? raw) {
    final normalized = raw?.toLowerCase();
    for (final tone in HighlightTone.values) {
      if (tone.name == normalized) return tone;
    }
    return HighlightTone.yellow;
  }
}

class PdfHighlightRect {
  final double left;
  final double bottom;
  final double right;
  final double top;

  const PdfHighlightRect({
    required this.left,
    required this.bottom,
    required this.right,
    required this.top,
  });

  bool get isValid =>
      left >= 0.0 &&
      right <= 1.0 &&
      left < right &&
      bottom >= 0.0 &&
      top <= 1.0 &&
      bottom < top;

  List<double> toList() => [left, bottom, right, top];

  static PdfHighlightRect? fromList(List<dynamic> raw) {
    if (raw.length != 4) return null;
    final l = (raw[0] as num?)?.toDouble();
    final b = (raw[1] as num?)?.toDouble();
    final r = (raw[2] as num?)?.toDouble();
    final t = (raw[3] as num?)?.toDouble();
    if (l == null || b == null || r == null || t == null) return null;
    return PdfHighlightRect(left: l, bottom: b, right: r, top: t);
  }
}

class PdfHighlightLocation {
  final int v;
  final int page;
  final int? startChar;
  final int? endChar;
  final String? prefix;
  final String? suffix;
  final List<PdfHighlightRect> rects;

  const PdfHighlightLocation({
    this.v = 1,
    required this.page,
    this.startChar,
    this.endChar,
    this.prefix,
    this.suffix,
    this.rects = const [],
  });

  factory PdfHighlightLocation.fromJson(Map<String, dynamic> json) {
    final rawRects = json['rects'] as List<dynamic>? ?? const [];
    final parsed = <PdfHighlightRect>[];
    for (final entry in rawRects) {
      if (entry is List) {
        final rect = PdfHighlightRect.fromList(entry);
        if (rect != null && rect.isValid) parsed.add(rect);
      }
    }
    return PdfHighlightLocation(
      v: (json['v'] as num?)?.toInt() ?? 1,
      page: (json['page'] as num?)?.toInt() ?? 1,
      startChar: (json['start_char'] as num?)?.toInt(),
      endChar: (json['end_char'] as num?)?.toInt(),
      prefix: json['prefix'] as String?,
      suffix: json['suffix'] as String?,
      rects: parsed,
    );
  }

  static PdfHighlightLocation? tryParse(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return PdfHighlightLocation.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Map<String, dynamic> toJson() => {
        'v': v,
        'page': page,
        if (startChar != null) 'start_char': startChar,
        if (endChar != null) 'end_char': endChar,
        if (prefix != null && prefix!.isNotEmpty) 'prefix': prefix,
        if (suffix != null && suffix!.isNotEmpty) 'suffix': suffix,
        'rects': rects.map((r) => r.toList()).toList(),
      };

  String toJsonString() => jsonEncode(toJson());
}

class Highlight {
  final String id;
  final String bookId;
  final String? chapterId;
  final String format;
  final String? bookFileId;
  final int? pageNumber;
  final String selectedText;
  final String? note;
  final String color;
  final int? startOffset;
  final int? endOffset;
  final int? startParagraph;
  final int? endParagraph;
  final String? location;
  final DateTime? createdAt;

  const Highlight({
    required this.id,
    required this.bookId,
    this.chapterId,
    this.format = 'epub',
    this.bookFileId,
    this.pageNumber,
    required this.selectedText,
    this.note,
    this.color = 'yellow',
    this.startOffset,
    this.endOffset,
    this.startParagraph,
    this.endParagraph,
    this.location,
    this.createdAt,
  });

  bool get isPdf => format.toLowerCase() == 'pdf';
  PdfHighlightLocation? get pdfLocation =>
      isPdf ? PdfHighlightLocation.tryParse(location) : null;
  HighlightTone get tone => HighlightTone.fromName(color);

  factory Highlight.fromJson(Map<String, dynamic> json) {
    final rawCreated = json['created_at'] as String?;
    return Highlight(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      chapterId: json['chapter_id'] as String?,
      format: (json['format'] as String? ?? 'epub').toLowerCase(),
      bookFileId: json['book_file_id'] as String?,
      pageNumber: (json['page_number'] as num?)?.toInt(),
      selectedText: json['selected_text'] as String? ?? '',
      note: json['note'] as String?,
      color: json['color'] as String? ?? 'yellow',
      startOffset: (json['start_offset'] as num?)?.toInt(),
      endOffset: (json['end_offset'] as num?)?.toInt(),
      startParagraph: (json['start_paragraph'] as num?)?.toInt(),
      endParagraph: (json['end_paragraph'] as num?)?.toInt(),
      location: json['location'] as String?,
      createdAt: rawCreated != null ? DateTime.tryParse(rawCreated) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        if (chapterId != null) 'chapter_id': chapterId,
        'format': format,
        if (bookFileId != null) 'book_file_id': bookFileId,
        if (pageNumber != null) 'page_number': pageNumber,
        'selected_text': selectedText,
        if (note != null) 'note': note,
        'color': color,
        if (startOffset != null) 'start_offset': startOffset,
        if (endOffset != null) 'end_offset': endOffset,
        if (startParagraph != null) 'start_paragraph': startParagraph,
        if (endParagraph != null) 'end_paragraph': endParagraph,
        if (location != null) 'location': location,
        if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      };

  Highlight copyWith({
    String? id,
    String? bookId,
    String? chapterId,
    String? format,
    String? bookFileId,
    int? pageNumber,
    String? selectedText,
    String? note,
    String? color,
    int? startOffset,
    int? endOffset,
    int? startParagraph,
    int? endParagraph,
    String? location,
    DateTime? createdAt,
  }) {
    return Highlight(
      id: id ?? this.id,
      bookId: bookId ?? this.bookId,
      chapterId: chapterId ?? this.chapterId,
      format: format ?? this.format,
      bookFileId: bookFileId ?? this.bookFileId,
      pageNumber: pageNumber ?? this.pageNumber,
      selectedText: selectedText ?? this.selectedText,
      note: note ?? this.note,
      color: color ?? this.color,
      startOffset: startOffset ?? this.startOffset,
      endOffset: endOffset ?? this.endOffset,
      startParagraph: startParagraph ?? this.startParagraph,
      endParagraph: endParagraph ?? this.endParagraph,
      location: location ?? this.location,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}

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
    final rawCreated = json['created_at'] as String?;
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
      createdAt: rawCreated != null ? DateTime.tryParse(rawCreated) : null,
    );
  }

  Map<String, dynamic> toJson() => {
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
