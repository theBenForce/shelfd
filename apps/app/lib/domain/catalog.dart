class Author {
  final String id;
  final String name;
  final String? sortName;
  final String? photoUrl;
  final int bookCount;

  const Author({
    required this.id,
    required this.name,
    this.sortName,
    this.photoUrl,
    this.bookCount = 0,
  });

  factory Author.fromJson(Map<String, dynamic> json, {String? baseUrl}) {
    String? photo = json['photo_url'] as String?;
    if (photo != null &&
        baseUrl != null &&
        baseUrl.isNotEmpty &&
        photo.startsWith('/')) {
      final cleanBase = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      photo = '$cleanBase$photo';
    }
    return Author(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sortName: json['sort_name'] as String?,
      photoUrl: photo,
      bookCount: (json['book_count'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (sortName != null) 'sort_name': sortName,
        if (photoUrl != null) 'photo_url': photoUrl,
        if (bookCount > 0) 'book_count': bookCount,
      };
}

class Series {
  final String id;
  final String name;
  final int bookCount;
  final String? coverBookId;
  final String? coverUrl;

  const Series({
    required this.id,
    required this.name,
    this.bookCount = 0,
    this.coverBookId,
    this.coverUrl,
  });

  factory Series.fromJson(Map<String, dynamic> json, {String? baseUrl}) {
    final coverBookId = json['cover_book_id'] as String?;
    String? cover;
    if (coverBookId != null && coverBookId.isNotEmpty) {
      final cleanBase = (baseUrl != null && baseUrl.isNotEmpty)
          ? (baseUrl.endsWith('/')
              ? baseUrl.substring(0, baseUrl.length - 1)
              : baseUrl)
          : '';
      cover = cleanBase.isNotEmpty
          ? '$cleanBase/api/v1/books/$coverBookId/cover'
          : '/api/v1/books/$coverBookId/cover';
    }
    return Series(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      bookCount: (json['book_count'] as num?)?.toInt() ?? 0,
      coverBookId: coverBookId,
      coverUrl: cover,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'book_count': bookCount,
        if (coverBookId != null) 'cover_book_id': coverBookId,
        if (coverUrl != null) 'cover_url': coverUrl,
      };
}

class Genre {
  final String id;
  final String name;
  final int bookCount;

  const Genre({
    required this.id,
    required this.name,
    this.bookCount = 0,
  });

  factory Genre.fromJson(Map<String, dynamic> json) => Genre(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        bookCount: (json['book_count'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (bookCount > 0) 'book_count': bookCount,
      };
}

class Topic {
  final String id;
  final String name;
  final int bookCount;

  const Topic({
    required this.id,
    required this.name,
    this.bookCount = 0,
  });

  factory Topic.fromJson(Map<String, dynamic> json) => Topic(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        bookCount: (json['book_count'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (bookCount > 0) 'book_count': bookCount,
      };
}

enum FacetKind { series, author, genre, topic }

class CatalogFacet {
  final FacetKind kind;
  final String id;
  final String name;
  final int bookCount;
  final String? imageUrl;
  final String? coverBookId;

  const CatalogFacet({
    required this.kind,
    required this.id,
    required this.name,
    this.bookCount = 0,
    this.imageUrl,
    this.coverBookId,
  });

  factory CatalogFacet.fromSeries(Series s) => CatalogFacet(
        kind: FacetKind.series,
        id: s.id,
        name: s.name,
        bookCount: s.bookCount,
        imageUrl: s.coverUrl,
        coverBookId: s.coverBookId,
      );

  factory CatalogFacet.fromAuthor(Author a) => CatalogFacet(
        kind: FacetKind.author,
        id: a.id,
        name: a.name,
        bookCount: a.bookCount,
        imageUrl: a.photoUrl,
      );

  factory CatalogFacet.fromGenre(Genre g) => CatalogFacet(
        kind: FacetKind.genre,
        id: g.id,
        name: g.name,
        bookCount: g.bookCount,
      );

  factory CatalogFacet.fromTopic(Topic t) => CatalogFacet(
        kind: FacetKind.topic,
        id: t.id,
        name: t.name,
        bookCount: t.bookCount,
      );
}

enum CatalogFilterTab { all, unread, series, authors, genres, topics }

class ParsedLibraryQuery {
  final String raw;
  final String titleQuery;
  final String? authorQuery;
  final String? genreQuery;
  final String? topicQuery;

  const ParsedLibraryQuery({
    required this.raw,
    required this.titleQuery,
    this.authorQuery,
    this.genreQuery,
    this.topicQuery,
  });

  static final RegExp _tokenRegex = RegExp(
    r'\b(author|genre|topic):\s*(?:"([^"]*)"|(\S+))',
    caseSensitive: false,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  static ParsedLibraryQuery parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const ParsedLibraryQuery(raw: '', titleQuery: '');
    }
    String? author;
    String? genre;
    String? topic;
    for (final m in _tokenRegex.allMatches(trimmed)) {
      final tag = m.group(1)?.toLowerCase();
      final val = (m.group(2) ?? m.group(3) ?? '').trim();
      if (val.isEmpty) continue;
      switch (tag) {
        case 'author':
          author = val;
        case 'genre':
          genre = val;
        case 'topic':
          topic = val;
      }
    }
    final cleanTitle =
        trimmed.replaceAll(_tokenRegex, ' ').replaceAll(_whitespaceRegex, ' ').trim();
    return ParsedLibraryQuery(
      raw: raw,
      titleQuery: cleanTitle,
      authorQuery: author,
      genreQuery: genre,
      topicQuery: topic,
    );
  }

  bool get hasFilter =>
      titleQuery.isNotEmpty ||
      (authorQuery != null && authorQuery!.isNotEmpty) ||
      (genreQuery != null && genreQuery!.isNotEmpty) ||
      (topicQuery != null && topicQuery!.isNotEmpty);

  static ({String tag, String prefix, int tokenStart, int tokenEnd})?
      detectAutocompletePrefix(String text, int cursorPosition) {
    if (text.isEmpty || cursorPosition < 0 || cursorPosition > text.length) {
      return null;
    }
    final sub = text.substring(0, cursorPosition);
    final match = RegExp(
      r'(author|genre|topic):\s*(?:"([^"]*)"?|([^\s"]*))$',
      caseSensitive: false,
    ).firstMatch(sub);
    if (match == null) return null;
    return (
      tag: match.group(1)!.toLowerCase(),
      prefix: match.group(2) ?? match.group(3) ?? '',
      tokenStart: match.start,
      tokenEnd: cursorPosition,
    );
  }
}
