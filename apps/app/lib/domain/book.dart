import 'annotations.dart';
import 'catalog.dart';
import 'reader.dart';

class AudioChapter {
  final String id;
  final String bookId;
  final int chapterIndex;
  final String title;
  final double startOffsetSec;
  final double durationSec;

  const AudioChapter({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.startOffsetSec,
    required this.durationSec,
  });

  factory AudioChapter.fromJson(Map<String, dynamic> json) => AudioChapter(
        id: json['id'] as String? ?? '',
        bookId: json['book_id'] as String? ?? '',
        chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
        title: json['title'] as String? ?? '',
        startOffsetSec: (json['start_offset_sec'] as num?)?.toDouble() ?? 0.0,
        durationSec: (json['duration_sec'] as num?)?.toDouble() ?? 0.0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        'chapter_index': chapterIndex,
        'title': title,
        'start_offset_sec': startOffsetSec,
        'duration_sec': durationSec,
      };
}

class BookFile {
  final String id;
  final String bookId;
  final String fileType;
  final String filePath;
  final int? fileSizeBytes;
  final double? durationSeconds;
  final int? bitrateKbps;
  final int? pageCount;
  final String? textLayerStatus;
  final String? mimeType;
  final DateTime? fileModifiedAt;
  final DateTime? createdAt;

  const BookFile({
    required this.id,
    required this.bookId,
    required this.fileType,
    required this.filePath,
    this.fileSizeBytes,
    this.durationSeconds,
    this.bitrateKbps,
    this.pageCount,
    this.textLayerStatus,
    this.mimeType,
    this.fileModifiedAt,
    this.createdAt,
  });

  String get format {
    final lowerType = fileType.toLowerCase();
    final lowerPath = filePath.toLowerCase();
    if (lowerType == 'pdf' || lowerPath.endsWith('.pdf')) return 'pdf';
    if (lowerType == 'epub' || lowerPath.endsWith('.epub')) return 'epub';
    return lowerType;
  }

  bool get isAudio =>
      fileType == 'audiobook' ||
      fileType == 'audio' ||
      durationSeconds != null ||
      filePath.toLowerCase().endsWith('.m4b') ||
      filePath.toLowerCase().endsWith('.m4a') ||
      filePath.toLowerCase().endsWith('.mp3') ||
      filePath.toLowerCase().endsWith('.flac') ||
      filePath.toLowerCase().endsWith('.ogg');

  factory BookFile.fromJson(Map<String, dynamic> json) {
    final mod = json['file_modified_at'] as String?;
    final created = json['created_at'] as String?;
    return BookFile(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      fileType: json['file_type'] as String? ?? 'ebook',
      filePath: json['file_path'] as String? ?? '',
      fileSizeBytes: (json['file_size_bytes'] as num?)?.toInt(),
      durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
      bitrateKbps: (json['bitrate_kbps'] as num?)?.toInt(),
      pageCount: (json['page_count'] as num?)?.toInt(),
      textLayerStatus: json['text_layer_status'] as String?,
      mimeType: json['mime_type'] as String?,
      fileModifiedAt: mod != null ? DateTime.tryParse(mod) : null,
      createdAt: created != null ? DateTime.tryParse(created) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        'file_type': fileType,
        'file_path': filePath,
        if (fileSizeBytes != null) 'file_size_bytes': fileSizeBytes,
        if (durationSeconds != null) 'duration_seconds': durationSeconds,
        if (bitrateKbps != null) 'bitrate_kbps': bitrateKbps,
        if (pageCount != null) 'page_count': pageCount,
        if (textLayerStatus != null) 'text_layer_status': textLayerStatus,
        if (mimeType != null) 'mime_type': mimeType,
        if (fileModifiedAt != null)
          'file_modified_at': fileModifiedAt!.toIso8601String(),
        if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      };
}

class BookReadingProgress {
  final String format;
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
    final updated = json['updated_at'] as String?;
    return BookReadingProgress(
      format: (json['format'] as String? ?? 'epub').toLowerCase(),
      fileId: json['file_id'] as String?,
      chapterIndex: (json['chapter_index'] as num?)?.toInt(),
      pageNumber: (json['page_number'] as num?)?.toInt(),
      totalPages: (json['total_pages'] as num?)?.toInt(),
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      updatedAt: updated != null ? DateTime.tryParse(updated) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'format': format,
        if (fileId != null) 'file_id': fileId,
        if (chapterIndex != null) 'chapter_index': chapterIndex,
        if (pageNumber != null) 'page_number': pageNumber,
        if (totalPages != null) 'total_pages': totalPages,
        'progress': progress,
        if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
      };
}

class AudiobookProgress {
  final String id;
  final String bookId;
  final String userId;
  final double positionSeconds;
  final double speed;
  final bool isCompleted;
  final DateTime? updatedAt;

  const AudiobookProgress({
    this.id = '',
    required this.bookId,
    this.userId = '',
    required this.positionSeconds,
    this.speed = 1.0,
    this.isCompleted = false,
    this.updatedAt,
  });

  factory AudiobookProgress.fromJson(Map<String, dynamic> json) {
    final updated = json['updated_at'] as String?;
    return AudiobookProgress(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      userId: json['user_id'] as String? ?? '',
      positionSeconds: (json['position_seconds'] as num?)?.toDouble() ?? 0.0,
      speed: (json['speed'] as num?)?.toDouble() ?? 1.0,
      isCompleted: json['is_completed'] as bool? ?? false,
      updatedAt: updated != null ? DateTime.tryParse(updated) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        'user_id': userId,
        'position_seconds': positionSeconds,
        'speed': speed,
        'is_completed': isCompleted,
        if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
      };
}

class Book {
  final String id;
  final String title;
  final String synopsis;
  final String? coverUrl;
  final String? filePath;
  final List<Author> authors;
  final List<Genre> genres;
  final List<Topic> topics;
  final Series? series;
  final double? seriesSequence;
  final double readingProgress;
  final Map<String, BookReadingProgress> readingProgressByFormat;
  final List<SpineItem> spine;
  final List<Chapter> chapters;
  final List<Bookmark> bookmarks;
  final List<Highlight> highlights;
  final String? publisher;
  final String? publishedDate;
  final String? language;
  final int? fileSizeBytes;
  final String layout;
  final String? renditionSpread;
  final String? renditionOrientation;
  final String? pageProgressionDirection;
  final String bookType;
  final double? durationSeconds;
  final bool hasReadalong;
  final bool hasPdfFlag;
  final String? textLayerStatus;
  final int? bitrateKbps;
  final List<BookFile> files;
  final List<AudioChapter> audioChapters;

  const Book({
    required this.id,
    required this.title,
    this.synopsis = '',
    this.coverUrl,
    this.filePath,
    this.authors = const [],
    this.genres = const [],
    this.topics = const [],
    this.series,
    this.seriesSequence,
    this.readingProgress = 0.0,
    this.readingProgressByFormat = const {},
    this.spine = const [],
    this.chapters = const [],
    this.bookmarks = const [],
    this.highlights = const [],
    this.publisher,
    this.publishedDate,
    this.language,
    this.fileSizeBytes,
    this.layout = 'reflowable',
    this.renditionSpread,
    this.renditionOrientation,
    this.pageProgressionDirection,
    this.bookType = 'ebook',
    this.durationSeconds,
    this.hasReadalong = false,
    this.hasPdfFlag = false,
    this.textLayerStatus,
    this.bitrateKbps,
    this.files = const [],
    this.audioChapters = const [],
  });

  bool get isFixedLayout => layout == 'pre-paginated';
  bool get isStandalonePdf => layout == 'pdf';
  bool get isAudiobook => bookType == 'audiobook';
  bool get hasPdf =>
      hasPdfFlag || isStandalonePdf || files.any((f) => f.format == 'pdf');
  bool get hasReadableEpub =>
      (!isAudiobook && !isStandalonePdf) || files.any((f) => f.format == 'epub');

  BookFile? get primaryPdfFile {
    final pdfs = files.where((f) => f.format == 'pdf').toList();
    if (pdfs.isEmpty) return null;
    if (isStandalonePdf && filePath != null && filePath!.isNotEmpty) {
      for (final f in pdfs) {
        if (f.filePath == filePath) return f;
      }
    }
    pdfs.sort(
      (a, b) => a.filePath.toLowerCase().compareTo(b.filePath.toLowerCase()),
    );
    return pdfs.first;
  }

  String? get effectivePdfTextLayerStatus =>
      primaryPdfFile?.textLayerStatus ?? textLayerStatus;

  bool get hasExtractableText =>
      hasReadableEpub || (hasPdf && effectivePdfTextLayerStatus != 'none');

  bool get canReadAlong =>
      hasReadableEpub &&
      (hasReadalong || (!isAudiobook && (durationSeconds ?? 0) > 0));

  bool get hasAudio =>
      isAudiobook ||
      hasReadalong ||
      (durationSeconds ?? 0) > 0 ||
      files.any((f) => f.isAudio);

  List<SpineItem> get namedSpine =>
      spine.where((s) => s.hasNamedChapter).toList();

  String get authorDisplay =>
      authors.isEmpty ? 'Unknown Author' : authors.map((a) => a.name).join(', ');

  BookReadingProgress? progressForFormat(String format) =>
      readingProgressByFormat[format.toLowerCase()];

  ReaderMode resolveReaderMode({String? formatParam}) {
    final fmt = formatParam?.toLowerCase();
    if (fmt == 'pdf' && hasPdf) return ReaderMode.pdf;
    if (isStandalonePdf && !hasReadableEpub) return ReaderMode.pdf;
    if (isFixedLayout) return ReaderMode.fixedLayoutEpub;
    return ReaderMode.reflowableEpub;
  }

  factory Book.fromJson(Map<String, dynamic> json, {String? baseUrl}) {
    final rawAuthors = json['authors'] as List<dynamic>? ?? const [];
    final rawGenres = json['genres'] as List<dynamic>? ?? const [];
    final rawTopics = json['topics'] as List<dynamic>? ?? const [];
    final rawBookmarks = json['bookmarks'] as List<dynamic>? ?? const [];
    final rawHighlights = json['highlights'] as List<dynamic>? ?? const [];
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final rawChapters = json['chapters'] as List<dynamic>? ?? const [];
    final rawAudioChapters = json['audio_chapters'] as List<dynamic>? ?? const [];

    Series? seriesObj;
    double? seqNum;
    if (json['series'] is List && (json['series'] as List).isNotEmpty) {
      final firstSeries = (json['series'] as List).first;
      if (firstSeries is Map<String, dynamic>) {
        seriesObj = Series.fromJson(firstSeries, baseUrl: baseUrl);
        seqNum = (firstSeries['sequence_number'] as num?)?.toDouble();
      }
    } else if (json['series'] is Map<String, dynamic>) {
      seriesObj = Series.fromJson(
        json['series'] as Map<String, dynamic>,
        baseUrl: baseUrl,
      );
      seqNum = (json['series_sequence'] as num?)?.toDouble();
    }

    final id = json['id'] as String? ?? '';
    final cleanBase = (baseUrl != null && baseUrl.isNotEmpty)
        ? (baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl)
        : '';
    var cover = json['cover_url'] as String?;
    if (cover != null &&
        cover.startsWith('/') &&
        !cover.startsWith('//') &&
        cleanBase.isNotEmpty) {
      cover = '$cleanBase$cover';
    } else if (cover == null && json['cover_path'] != null) {
      cover = cleanBase.isNotEmpty
          ? '$cleanBase/api/v1/books/$id/cover'
          : '/api/v1/books/$id/cover';
    }

    final durationSec = (json['duration_seconds'] as num?)?.toDouble();
    final parsedFiles = rawFiles
        .whereType<Map<String, dynamic>>()
        .map(BookFile.fromJson)
        .toList();
    final parsedBookType = json['book_type'] as String? ?? 'ebook';
    final parsedLayout = json['layout'] as String? ?? 'reflowable';
    final parsedHasEpub = (parsedBookType != 'audiobook' && parsedLayout != 'pdf') ||
        parsedFiles.any((f) => f.format == 'epub');
    final explicitReadalong = json['has_readalong'] as bool?;
    final inferredReadalong = parsedHasEpub &&
        (explicitReadalong ??
            (parsedBookType != 'audiobook' &&
                ((durationSec ?? 0) > 0 ||
                    parsedFiles.any(
                      (f) => f.fileType == 'audiobook' || f.fileType == 'audio',
                    ))));
    final parsedHasPdf = (json['has_pdf'] as bool? ?? false) ||
        parsedLayout == 'pdf' ||
        parsedFiles.any((f) => f.format == 'pdf');

    final progressMap = <String, BookReadingProgress>{};
    final rawProgressMap = json['reading_progress_by_format'];
    if (rawProgressMap is Map) {
      rawProgressMap.forEach((key, value) {
        if (value is Map) {
          progressMap[key.toString().toLowerCase()] =
              BookReadingProgress.fromJson(Map<String, dynamic>.from(value));
        }
      });
    }
    var resolvedProgress = (json['reading_progress'] as num?)?.toDouble() ?? 0.0;
    if (resolvedProgress == 0.0 && progressMap.isNotEmpty) {
      final preferred = parsedLayout == 'pdf' ? 'pdf' : 'epub';
      resolvedProgress =
          progressMap[preferred]?.progress ?? progressMap.values.first.progress;
    }

    return Book(
      id: id,
      title: json['title'] as String? ?? '',
      synopsis:
          json['synopsis'] as String? ?? json['description'] as String? ?? '',
      coverUrl: cover,
      filePath: json['file_path'] as String?,
      authors: rawAuthors
          .whereType<Map<String, dynamic>>()
          .map((a) => Author.fromJson(a, baseUrl: baseUrl))
          .toList(),
      genres: rawGenres
          .whereType<Map<String, dynamic>>()
          .map(Genre.fromJson)
          .toList(),
      topics: rawTopics
          .whereType<Map<String, dynamic>>()
          .map(Topic.fromJson)
          .toList(),
      series: seriesObj,
      seriesSequence: seqNum ?? (json['series_sequence'] as num?)?.toDouble(),
      readingProgress: resolvedProgress,
      readingProgressByFormat: progressMap,
      spine: (json['spine'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SpineItem.fromJson)
          .toList(),
      chapters: rawChapters
          .whereType<Map<String, dynamic>>()
          .map(Chapter.fromJson)
          .toList(),
      bookmarks: rawBookmarks
          .whereType<Map<String, dynamic>>()
          .map(Bookmark.fromJson)
          .toList(),
      highlights: rawHighlights
          .whereType<Map<String, dynamic>>()
          .map(Highlight.fromJson)
          .toList(),
      publisher: json['publisher'] as String?,
      publishedDate: json['published_date'] as String?,
      language: json['language'] as String?,
      fileSizeBytes: (json['file_size_bytes'] as num?)?.toInt(),
      layout: parsedLayout,
      renditionSpread: json['rendition_spread'] as String?,
      renditionOrientation: json['rendition_orientation'] as String?,
      pageProgressionDirection: json['page_progression_direction'] as String?,
      bookType: parsedBookType,
      durationSeconds: durationSec,
      hasReadalong: inferredReadalong,
      hasPdfFlag: parsedHasPdf,
      textLayerStatus: json['text_layer_status'] as String?,
      bitrateKbps: (json['bitrate_kbps'] as num?)?.toInt(),
      files: parsedFiles,
      audioChapters: rawAudioChapters
          .whereType<Map<String, dynamic>>()
          .map(AudioChapter.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'synopsis': synopsis,
        if (coverUrl != null) 'cover_url': coverUrl,
        if (filePath != null) 'file_path': filePath,
        'authors': authors.map((a) => a.toJson()).toList(),
        'genres': genres.map((g) => g.toJson()).toList(),
        'topics': topics.map((t) => t.toJson()).toList(),
        if (series != null) 'series': series!.toJson(),
        if (seriesSequence != null) 'series_sequence': seriesSequence,
        'reading_progress': readingProgress,
        if (readingProgressByFormat.isNotEmpty)
          'reading_progress_by_format':
              readingProgressByFormat.map((k, v) => MapEntry(k, v.toJson())),
        if (spine.isNotEmpty) 'spine': spine.map((s) => s.toJson()).toList(),
        if (chapters.isNotEmpty)
          'chapters': chapters.map((c) => c.toJson()).toList(),
        if (bookmarks.isNotEmpty)
          'bookmarks': bookmarks.map((b) => b.toJson()).toList(),
        if (highlights.isNotEmpty)
          'highlights': highlights.map((h) => h.toJson()).toList(),
        if (publisher != null) 'publisher': publisher,
        if (publishedDate != null) 'published_date': publishedDate,
        if (language != null) 'language': language,
        if (fileSizeBytes != null) 'file_size_bytes': fileSizeBytes,
        'layout': layout,
        if (renditionSpread != null) 'rendition_spread': renditionSpread,
        if (renditionOrientation != null)
          'rendition_orientation': renditionOrientation,
        if (pageProgressionDirection != null)
          'page_progression_direction': pageProgressionDirection,
        'book_type': bookType,
        if (durationSeconds != null) 'duration_seconds': durationSeconds,
        'has_readalong': hasReadalong,
        'has_pdf': hasPdf,
        if (textLayerStatus != null) 'text_layer_status': textLayerStatus,
        if (bitrateKbps != null) 'bitrate_kbps': bitrateKbps,
        if (files.isNotEmpty) 'files': files.map((f) => f.toJson()).toList(),
        if (audioChapters.isNotEmpty)
          'audio_chapters': audioChapters.map((c) => c.toJson()).toList(),
      };

  Book copyWith({
    String? title,
    String? synopsis,
    String? coverUrl,
    List<Author>? authors,
    List<Genre>? genres,
    List<Topic>? topics,
    Series? series,
    double? seriesSequence,
    double? readingProgress,
    Map<String, BookReadingProgress>? readingProgressByFormat,
    List<SpineItem>? spine,
    List<Chapter>? chapters,
    List<Bookmark>? bookmarks,
    List<Highlight>? highlights,
    String? publisher,
    String? publishedDate,
    String? language,
    int? fileSizeBytes,
    String? layout,
    String? bookType,
    double? durationSeconds,
    bool? hasReadalong,
    bool? hasPdfFlag,
    String? textLayerStatus,
    int? bitrateKbps,
    List<BookFile>? files,
    List<AudioChapter>? audioChapters,
  }) {
    return Book(
      id: id,
      title: title ?? this.title,
      synopsis: synopsis ?? this.synopsis,
      coverUrl: coverUrl ?? this.coverUrl,
      filePath: filePath,
      authors: authors ?? this.authors,
      genres: genres ?? this.genres,
      topics: topics ?? this.topics,
      series: series ?? this.series,
      seriesSequence: seriesSequence ?? this.seriesSequence,
      readingProgress: readingProgress ?? this.readingProgress,
      readingProgressByFormat:
          readingProgressByFormat ?? this.readingProgressByFormat,
      spine: spine ?? this.spine,
      chapters: chapters ?? this.chapters,
      bookmarks: bookmarks ?? this.bookmarks,
      highlights: highlights ?? this.highlights,
      publisher: publisher ?? this.publisher,
      publishedDate: publishedDate ?? this.publishedDate,
      language: language ?? this.language,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      layout: layout ?? this.layout,
      renditionSpread: renditionSpread,
      renditionOrientation: renditionOrientation,
      pageProgressionDirection: pageProgressionDirection,
      bookType: bookType ?? this.bookType,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      hasReadalong: hasReadalong ?? this.hasReadalong,
      hasPdfFlag: hasPdfFlag ?? this.hasPdfFlag,
      textLayerStatus: textLayerStatus ?? this.textLayerStatus,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      files: files ?? this.files,
      audioChapters: audioChapters ?? this.audioChapters,
    );
  }
}

class PaginatedBooks {
  final List<Book> books;
  final int total;
  final int page;
  final int perPage;
  final int limit;
  final int offset;

  const PaginatedBooks({
    required this.books,
    required this.total,
    required this.page,
    required this.perPage,
    required this.limit,
    required this.offset,
  });

  bool get hasMore => offset + books.length < total;
}

int compareSeriesBooks(Book a, Book b) {
  final sa = a.seriesSequence;
  final sb = b.seriesSequence;
  if (sa != null && sb != null && sa != sb) return sa.compareTo(sb);
  if (sa != null && sb == null) return -1;
  if (sa == null && sb != null) return 1;
  return a.title.toLowerCase().compareTo(b.title.toLowerCase());
}

sealed class CatalogGridItem {
  const CatalogGridItem();
}

final class SingleBookGridItem extends CatalogGridItem {
  final Book book;
  const SingleBookGridItem(this.book);
}

final class SeriesStackGridItem extends CatalogGridItem {
  final Series series;
  final List<Book> books;
  const SeriesStackGridItem({required this.series, required this.books});
}

List<CatalogGridItem> groupBooksIntoStacks(List<Book> books) {
  final items = <CatalogGridItem>[];
  final seriesBuckets = <String, List<Book>>{};
  final seriesMeta = <String, Series>{};
  final seriesOrder = <String>[];
  final seriesInsertAt = <String, int>{};

  for (final book in books) {
    final s = book.series;
    if (s == null || s.id.isEmpty) {
      items.add(SingleBookGridItem(book));
      continue;
    }
    if (!seriesBuckets.containsKey(s.id)) {
      seriesBuckets[s.id] = [book];
      seriesMeta[s.id] = s;
      seriesOrder.add(s.id);
      seriesInsertAt[s.id] = items.length;
      items.add(SingleBookGridItem(book));
    } else {
      seriesBuckets[s.id]!.add(book);
    }
  }

  for (final id in seriesOrder) {
    final group = seriesBuckets[id]!;
    if (group.isNotEmpty) {
      group.sort(compareSeriesBooks);
      items[seriesInsertAt[id]!] = SeriesStackGridItem(
        series: seriesMeta[id]!,
        books: group,
      );
    }
  }
  return items;
}

extension LibraryQueryMatcher on ParsedLibraryQuery {
  bool matchesBook(Book book) {
    if (!hasFilter) return true;
    if (titleQuery.isNotEmpty) {
      final q = titleQuery.toLowerCase();
      if (!book.title.toLowerCase().contains(q) &&
          !book.synopsis.toLowerCase().contains(q)) {
        return false;
      }
    }
    if (authorQuery != null && authorQuery!.isNotEmpty) {
      final aQuery = authorQuery!.toLowerCase().trim();
      final tokens = aQuery.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
      final names = [
        ...book.authors.map((a) => a.name.toLowerCase()),
        if (book.authorDisplay.isNotEmpty) book.authorDisplay.toLowerCase(),
      ];
      final ok = names.any((name) =>
          name.contains(aQuery) ||
          aQuery.contains(name) ||
          (tokens.isNotEmpty && tokens.every(name.contains)));
      if (!ok) return false;
    }
    if (genreQuery != null && genreQuery!.isNotEmpty) {
      final gQuery = genreQuery!.toLowerCase().trim();
      if (!book.genres.any((g) => g.name.toLowerCase().contains(gQuery))) {
        return false;
      }
    }
    if (topicQuery != null && topicQuery!.isNotEmpty) {
      final tQuery = topicQuery!.toLowerCase().trim();
      if (!book.topics.any((t) => t.name.toLowerCase().contains(tQuery))) {
        return false;
      }
    }
    return true;
  }
}

