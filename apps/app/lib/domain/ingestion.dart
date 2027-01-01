import 'dart:convert';
import 'book.dart';

class MatchedBookRef {
  final String id;
  final String title;
  final String bookType;
  final String? filePath;

  const MatchedBookRef({
    required this.id,
    required this.title,
    this.bookType = 'ebook',
    this.filePath,
  });

  factory MatchedBookRef.fromJson(Map<String, dynamic> json) => MatchedBookRef(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? '',
        bookType: json['book_type'] as String? ?? 'ebook',
        filePath: json['file_path'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'book_type': bookType,
        if (filePath != null) 'file_path': filePath,
      };
}

class StagedMetadata {
  final String title;
  final List<String> authors;
  final String? series;
  final double? sequenceNumber;
  final String? description;
  final String? publisher;
  final String? language;
  final List<String> genres;
  final List<String> topics;
  final bool isDuplicate;
  final String bookType;
  final String? narrator;
  final double? durationSeconds;
  final int? pageCount;
  final MatchedBookRef? matchedBook;
  final String? attachToBookId;
  final bool forceSeparateBook;

  const StagedMetadata({
    required this.title,
    this.authors = const [],
    this.series,
    this.sequenceNumber,
    this.description,
    this.publisher,
    this.language,
    this.genres = const [],
    this.topics = const [],
    this.isDuplicate = false,
    this.bookType = 'epub',
    this.narrator,
    this.durationSeconds,
    this.pageCount,
    this.matchedBook,
    this.attachToBookId,
    this.forceSeparateBook = false,
  });

  bool get isPdf => bookType.toLowerCase() == 'pdf';
  bool get isAudio => bookType.toLowerCase() == 'audiobook';

  String get primaryAuthor =>
      (authors.isEmpty || authors.first.trim().isEmpty)
          ? 'Unknown'
          : authors.first.trim();

  static String sanitizePathSegment(String name) {
    final sanitized = name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_').trim();
    return sanitized.isEmpty ? 'Unknown' : sanitized;
  }

  String destinationPath([String? originalFilename]) {
    final authorSeg = sanitizePathSegment(primaryAuthor);
    final titleSeg =
        sanitizePathSegment(title.trim().isEmpty ? 'Untitled' : title.trim());
    final String ext;
    if (originalFilename != null && originalFilename.contains('.')) {
      ext = '.${originalFilename.split('.').last.toLowerCase()}';
    } else if (isAudio) {
      ext = '.m4b';
    } else if (isPdf) {
      ext = '.pdf';
    } else {
      ext = '.epub';
    }
    return '/library/$authorSeg/$titleSeg/$titleSeg$ext';
  }

  StagedMetadata copyWith({
    String? title,
    List<String>? authors,
    String? series,
    bool clearSeries = false,
    double? sequenceNumber,
    bool clearSequenceNumber = false,
    String? description,
    String? publisher,
    String? language,
    List<String>? genres,
    List<String>? topics,
    bool? isDuplicate,
    String? bookType,
    String? narrator,
    double? durationSeconds,
    int? pageCount,
    MatchedBookRef? matchedBook,
    String? attachToBookId,
    bool clearAttachToBookId = false,
    bool? forceSeparateBook,
  }) {
    return StagedMetadata(
      title: title ?? this.title,
      authors: authors ?? this.authors,
      series: clearSeries ? null : (series ?? this.series),
      sequenceNumber:
          clearSequenceNumber ? null : (sequenceNumber ?? this.sequenceNumber),
      description: description ?? this.description,
      publisher: publisher ?? this.publisher,
      language: language ?? this.language,
      genres: genres ?? this.genres,
      topics: topics ?? this.topics,
      isDuplicate: isDuplicate ?? this.isDuplicate,
      bookType: bookType ?? this.bookType,
      narrator: narrator ?? this.narrator,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      pageCount: pageCount ?? this.pageCount,
      matchedBook: matchedBook ?? this.matchedBook,
      attachToBookId:
          clearAttachToBookId ? null : (attachToBookId ?? this.attachToBookId),
      forceSeparateBook: forceSeparateBook ?? this.forceSeparateBook,
    );
  }

  factory StagedMetadata.fromJson(Map<String, dynamic> json) {
    final rawAuthors = json['authors'] as List<dynamic>? ?? const [];
    var parsedAuthors = rawAuthors.map((a) => a.toString()).toList();
    if (parsedAuthors.isEmpty &&
        json['author'] != null &&
        json['author'].toString().trim().isNotEmpty) {
      parsedAuthors = [json['author'].toString().trim()];
    }
    if (parsedAuthors.isEmpty) parsedAuthors = ['Unknown'];

    return StagedMetadata(
      title: json['title'] as String? ?? 'Untitled',
      authors: parsedAuthors,
      series: json['series'] as String?,
      sequenceNumber: (json['sequence_number'] as num?)?.toDouble(),
      description: json['description'] as String?,
      publisher: json['publisher'] as String?,
      language: json['language'] as String?,
      genres: (json['genres'] as List<dynamic>? ?? const [])
          .map((g) => g.toString())
          .toList(),
      topics: (json['topics'] as List<dynamic>? ?? const [])
          .map((t) => t.toString())
          .toList(),
      isDuplicate: json['is_duplicate'] as bool? ?? false,
      bookType: json['book_type'] as String? ?? 'epub',
      narrator: json['narrator'] as String?,
      durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
      pageCount: (json['page_count'] as num?)?.toInt(),
      matchedBook: json['matched_book'] is Map
          ? MatchedBookRef.fromJson(
              Map<String, dynamic>.from(json['matched_book'] as Map),
            )
          : null,
      attachToBookId: json['attach_to_book_id'] as String?,
      forceSeparateBook: json['force_separate_book'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title.trim().isEmpty ? 'Untitled' : title.trim(),
        'authors': authors.isEmpty ? ['Unknown'] : authors,
        'author': primaryAuthor,
        if (series != null && series!.trim().isNotEmpty)
          'series': series!.trim(),
        if (sequenceNumber != null) 'sequence_number': sequenceNumber,
        if (description != null && description!.trim().isNotEmpty)
          'description': description!.trim(),
        if (publisher != null && publisher!.trim().isNotEmpty)
          'publisher': publisher!.trim(),
        if (language != null && language!.trim().isNotEmpty)
          'language': language!.trim(),
        if (genres.isNotEmpty) 'genres': genres,
        if (topics.isNotEmpty) 'topics': topics,
        if (isDuplicate) 'is_duplicate': isDuplicate,
        'book_type': bookType,
        if (narrator != null && narrator!.trim().isNotEmpty)
          'narrator': narrator!.trim(),
        if (durationSeconds != null) 'duration_seconds': durationSeconds,
        if (pageCount != null) 'page_count': pageCount,
        if (matchedBook != null) 'matched_book': matchedBook!.toJson(),
        if (attachToBookId != null && attachToBookId!.trim().isNotEmpty)
          'attach_to_book_id': attachToBookId!.trim(),
        if (forceSeparateBook) 'force_separate_book': true,
      };
}

class StagedUploadJob {
  final String jobId;
  final String status;
  final String filename;
  final StagedMetadata metadata;
  final bool hasCover;
  final List<String> warnings;
  final bool isDuplicate;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const StagedUploadJob({
    required this.jobId,
    required this.status,
    required this.filename,
    required this.metadata,
    this.hasCover = false,
    this.warnings = const [],
    this.isDuplicate = false,
    this.createdAt,
    this.updatedAt,
  });

  String get destinationPath => metadata.destinationPath(filename);
  MatchedBookRef? get matchedBook => metadata.matchedBook;
  String get formatBadgeLabel => metadata.isAudio
      ? 'AUDIOBOOK'
      : metadata.isPdf
          ? 'PDF'
          : 'EPUB';

  factory StagedUploadJob.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> metaJson = {};
    if (json['metadata'] is Map<String, dynamic>) {
      metaJson = json['metadata'] as Map<String, dynamic>;
    } else if (json['metadata'] is String &&
        (json['metadata'] as String).isNotEmpty) {
      try {
        final decoded = jsonDecode(json['metadata'] as String);
        if (decoded is Map<String, dynamic>) metaJson = decoded;
      } catch (_) {}
    }

    final metadata = StagedMetadata.fromJson(metaJson);
    final warnings = (json['warnings'] as List<dynamic>? ?? const [])
        .map((w) => w.toString())
        .toList();
    if (warnings.isEmpty) {
      final formatLabel = metadata.isAudio
          ? 'audiobook'
          : (metadata.isPdf ? 'PDF' : 'EPUB');
      if (metadata.authors.isEmpty ||
          (metadata.authors.length == 1 &&
              metadata.authors.first.toLowerCase() == 'unknown')) {
        warnings.add('No author found in $formatLabel metadata');
      }
      if (metadata.title == 'Untitled' || metadata.title.isEmpty) {
        warnings.add('No title found in $formatLabel metadata');
      }
    }
    final isDup = json['is_duplicate'] as bool? ??
        metadata.isDuplicate ||
        warnings.any((w) => w.toLowerCase().contains('already exists'));
    final rawCreated = json['created_at']?.toString();
    final rawUpdated = json['updated_at']?.toString();
    return StagedUploadJob(
      jobId: json['job_id'] as String? ?? json['id'] as String? ?? '',
      status: json['status'] as String? ?? 'staged',
      filename: json['filename'] as String? ?? '',
      metadata: metadata.copyWith(isDuplicate: isDup),
      hasCover: json['has_cover'] as bool? ?? false,
      warnings: warnings,
      isDuplicate: isDup,
      createdAt: rawCreated != null ? DateTime.tryParse(rawCreated) : null,
      updatedAt: rawUpdated != null ? DateTime.tryParse(rawUpdated) : null,
    );
  }

  StagedUploadJob copyWith({
    String? status,
    StagedMetadata? metadata,
    bool? hasCover,
    List<String>? warnings,
    bool? isDuplicate,
  }) {
    return StagedUploadJob(
      jobId: jobId,
      status: status ?? this.status,
      filename: filename,
      metadata: metadata ?? this.metadata,
      hasCover: hasCover ?? this.hasCover,
      warnings: warnings ?? this.warnings,
      isDuplicate: isDuplicate ?? this.isDuplicate,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class DuplicateGroup {
  final String id;
  final String matchReason;
  final double confidence;
  final List<Book> books;

  const DuplicateGroup({
    required this.id,
    required this.matchReason,
    this.confidence = 1.0,
    required this.books,
  });

  factory DuplicateGroup.fromJson(Map<String, dynamic> json) => DuplicateGroup(
        id: json['id'] as String? ?? '',
        matchReason: json['match_reason'] as String? ?? 'Duplicate detected',
        confidence: (json['confidence'] as num?)?.toDouble() ?? 0.8,
        books: (json['books'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Book.fromJson)
            .toList(),
      );
}

class DuplicateScanResult {
  final List<DuplicateGroup> groups;
  final int totalGroups;
  final int totalDuplicateBooks;

  const DuplicateScanResult({
    required this.groups,
    required this.totalGroups,
    required this.totalDuplicateBooks,
  });

  factory DuplicateScanResult.fromJson(Map<String, dynamic> json) {
    final groups = (json['groups'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DuplicateGroup.fromJson)
        .toList();
    return DuplicateScanResult(
      groups: groups,
      totalGroups: (json['total_groups'] as num?)?.toInt() ?? groups.length,
      totalDuplicateBooks: (json['total_duplicate_books'] as num?)?.toInt() ?? 0,
    );
  }
}

class MergeOptions {
  final bool transferBookmarks;
  final bool transferHighlights;
  final bool mergeMetadata;
  final bool deleteFiles;

  const MergeOptions({
    this.transferBookmarks = true,
    this.transferHighlights = true,
    this.mergeMetadata = true,
    this.deleteFiles = true,
  });

  Map<String, dynamic> toJson() => {
        'transfer_bookmarks': transferBookmarks,
        'transfer_highlights': transferHighlights,
        'merge_metadata': mergeMetadata,
        'delete_files': deleteFiles,
      };
}
