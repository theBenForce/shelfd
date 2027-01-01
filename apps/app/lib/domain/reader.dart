class SpineItem {
  final String id;
  final String bookId;
  final int chapterIndex;
  final String title;
  final String summary;
  final String? href;
  final double? pageWidth;
  final double? pageHeight;
  final String? pageSpread;

  const SpineItem({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    this.summary = '',
    this.href,
    this.pageWidth,
    this.pageHeight,
    this.pageSpread,
  });

  bool get isGatefold =>
      (pageWidth != null &&
          pageHeight != null &&
          pageHeight! > 0 &&
          (pageWidth! / pageHeight! > 1.2)) ||
      pageSpread == 'center';

  bool get hasNamedChapter {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('page ') || lower.startsWith('page\u00a0')) {
      final rest = lower.substring(5).trim();
      if (int.tryParse(rest) != null) return false;
    }
    return true;
  }

  factory SpineItem.fromJson(Map<String, dynamic> json) {
    return SpineItem(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      summary: json['summary'] as String? ?? '',
      href: json['href'] as String?,
      pageWidth: (json['page_width'] as num?)?.toDouble(),
      pageHeight: (json['page_height'] as num?)?.toDouble(),
      pageSpread: json['page_spread'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        'chapter_index': chapterIndex,
        'title': title,
        if (summary.isNotEmpty) 'summary': summary,
        if (href != null) 'href': href,
        if (pageWidth != null) 'page_width': pageWidth,
        if (pageHeight != null) 'page_height': pageHeight,
        if (pageSpread != null) 'page_spread': pageSpread,
      };
}

class Chapter {
  final String id;
  final String bookId;
  final String? bookFileId;
  final String sourceFormat;
  final int chapterIndex;
  final String title;
  final String summary;
  final String? content;
  final String? href;
  final double? pageWidth;
  final double? pageHeight;
  final String? pageSpread;

  const Chapter({
    required this.id,
    required this.bookId,
    this.bookFileId,
    this.sourceFormat = 'epub',
    required this.chapterIndex,
    required this.title,
    this.summary = '',
    this.content,
    this.href,
    this.pageWidth,
    this.pageHeight,
    this.pageSpread,
  });

  bool get isPdf => sourceFormat.toLowerCase() == 'pdf';

  int? get startPage {
    final raw = href;
    if (raw == null || !raw.startsWith('page=')) return null;
    return int.tryParse(raw.substring(5).split('-').first);
  }

  int? get endPage {
    final raw = href;
    if (raw == null || !raw.startsWith('page=')) return null;
    final parts = raw.substring(5).split('-');
    if (parts.length >= 2) {
      return int.tryParse(parts[1]) ?? int.tryParse(parts.first);
    }
    return int.tryParse(parts.first);
  }

  factory Chapter.fromJson(Map<String, dynamic> json) {
    return Chapter(
      id: json['id'] as String? ?? '',
      bookId: json['book_id'] as String? ?? '',
      bookFileId: json['book_file_id'] as String?,
      sourceFormat: (json['source_format'] as String? ?? 'epub').toLowerCase(),
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      summary: json['summary'] as String? ?? '',
      content: (json['content_plain'] ?? json['content']) as String?,
      href: json['href'] as String?,
      pageWidth: (json['page_width'] as num?)?.toDouble(),
      pageHeight: (json['page_height'] as num?)?.toDouble(),
      pageSpread: json['page_spread'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'book_id': bookId,
        if (bookFileId != null) 'book_file_id': bookFileId,
        if (sourceFormat.isNotEmpty && sourceFormat != 'epub')
          'source_format': sourceFormat,
        'chapter_index': chapterIndex,
        'title': title,
        'summary': summary,
        if (content != null) 'content': content,
        if (href != null) 'href': href,
        if (pageWidth != null) 'page_width': pageWidth,
        if (pageHeight != null) 'page_height': pageHeight,
        if (pageSpread != null) 'page_spread': pageSpread,
      };
}

class ReadalongSegment {
  final int chapterIndex;
  final String chapterHref;
  final String overlayId;
  final String parId;
  final String fragmentId;
  final String text;
  final String audioSrc;
  final double clipBegin;
  final double clipEnd;
  final double globalBegin;
  final double globalEnd;

  const ReadalongSegment({
    required this.chapterIndex,
    this.chapterHref = '',
    this.overlayId = '',
    this.parId = '',
    this.fragmentId = '',
    this.text = '',
    this.audioSrc = '',
    required this.clipBegin,
    required this.clipEnd,
    required this.globalBegin,
    required this.globalEnd,
  });

  factory ReadalongSegment.fromJson(Map<String, dynamic> json) {
    final clipBegin = (json['clip_begin'] as num?)?.toDouble() ?? 0.0;
    final clipEnd = (json['clip_end'] as num?)?.toDouble() ?? 0.0;
    return ReadalongSegment(
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 1,
      chapterHref: json['chapter_href'] as String? ?? '',
      overlayId: json['overlay_id'] as String? ?? '',
      parId: json['par_id'] as String? ?? '',
      fragmentId: json['fragment_id'] as String? ?? '',
      text: json['text'] as String? ?? '',
      audioSrc: json['audio_src'] as String? ?? '',
      clipBegin: clipBegin,
      clipEnd: clipEnd,
      globalBegin: (json['global_begin'] as num?)?.toDouble() ?? clipBegin,
      globalEnd: (json['global_end'] as num?)?.toDouble() ?? clipEnd,
    );
  }

  Map<String, dynamic> toJson() => {
        'chapter_index': chapterIndex,
        if (chapterHref.isNotEmpty) 'chapter_href': chapterHref,
        if (overlayId.isNotEmpty) 'overlay_id': overlayId,
        if (parId.isNotEmpty) 'par_id': parId,
        if (fragmentId.isNotEmpty) 'fragment_id': fragmentId,
        if (text.isNotEmpty) 'text': text,
        if (audioSrc.isNotEmpty) 'audio_src': audioSrc,
        'clip_begin': clipBegin,
        'clip_end': clipEnd,
        'global_begin': globalBegin,
        'global_end': globalEnd,
      };
}

class ReadalongAudioTrack {
  final String audioSrc;
  final String streamUrl;
  final double globalBegin;
  final double globalEnd;
  final double durationSeconds;

  const ReadalongAudioTrack({
    required this.audioSrc,
    required this.streamUrl,
    required this.globalBegin,
    required this.globalEnd,
    required this.durationSeconds,
  });

  factory ReadalongAudioTrack.fromJson(Map<String, dynamic> json) {
    final begin = (json['global_begin'] as num?)?.toDouble() ?? 0.0;
    final end = (json['global_end'] as num?)?.toDouble() ?? begin;
    final dur = (json['duration_seconds'] as num?)?.toDouble() ??
        (end > begin ? end - begin : 0.0);
    return ReadalongAudioTrack(
      audioSrc: json['audio_src'] as String? ?? '',
      streamUrl: json['stream_url'] as String? ?? '',
      globalBegin: begin,
      globalEnd: end,
      durationSeconds: dur,
    );
  }
}

class ReadalongManifest {
  final String bookId;
  final bool hasReadalong;
  final bool hasMediaOverlays;
  final String activeClass;
  final String playbackActiveClass;
  final String? narrator;
  final double? durationSeconds;
  final String audioStreamUrl;
  final List<ReadalongAudioTrack> audioTracks;
  final List<ReadalongSegment> segments;

  const ReadalongManifest({
    required this.bookId,
    this.hasReadalong = false,
    this.hasMediaOverlays = false,
    this.activeClass = '-epub-media-overlay-active',
    this.playbackActiveClass = '-epub-media-overlay-playing',
    this.narrator,
    this.durationSeconds,
    this.audioStreamUrl = '',
    this.audioTracks = const [],
    this.segments = const [],
  });

  /// Binary-searches the sorted segment list for [positionSeconds].
  ReadalongSegment? segmentAt(double positionSeconds) {
    if (segments.isEmpty) return null;
    var low = 0;
    var high = segments.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final seg = segments[mid];
      if (positionSeconds < seg.globalBegin) {
        high = mid - 1;
      } else if (positionSeconds >= seg.globalEnd) {
        low = mid + 1;
      } else {
        return seg;
      }
    }
    final last = segments.last;
    if (positionSeconds >= last.globalEnd &&
        (positionSeconds - last.globalEnd) < 0.5) {
      return last;
    }
    return null;
  }

  ReadalongSegment? firstSegmentForChapter(int chapterIndex) {
    for (final seg in segments) {
      if (seg.chapterIndex == chapterIndex) return seg;
    }
    return null;
  }

  /// Rounds seek target upward so sub-millisecond flooring never lands in the prior clip.
  static Duration segmentSeekDuration(ReadalongSegment seg) {
    var beginMs = (seg.globalBegin * 1000.0).ceil();
    final endMs = (seg.globalEnd * 1000.0).floor();
    if (seg.globalEnd > seg.globalBegin && beginMs >= endMs) {
      beginMs = (seg.globalBegin * 1000.0).round();
    }
    return Duration(milliseconds: beginMs < 0 ? 0 : beginMs);
  }

  factory ReadalongManifest.fromJson(Map<String, dynamic> json) {
    final rawSegments = json['segments'] as List<dynamic>? ?? const [];
    final rawTracks = json['audio_tracks'] as List<dynamic>? ?? const [];
    final activeCls = (json['active_class'] as String?)?.trim();
    final playbackCls = (json['playback_active_class'] as String?)?.trim();
    return ReadalongManifest(
      bookId: json['book_id'] as String? ?? '',
      hasReadalong: json['has_readalong'] as bool? ?? false,
      hasMediaOverlays: json['has_media_overlays'] as bool? ?? false,
      activeClass: (activeCls != null && activeCls.isNotEmpty)
          ? activeCls
          : '-epub-media-overlay-active',
      playbackActiveClass: (playbackCls != null && playbackCls.isNotEmpty)
          ? playbackCls
          : '-epub-media-overlay-playing',
      narrator: json['narrator'] as String?,
      durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
      audioStreamUrl: json['audio_stream_url'] as String? ?? '',
      audioTracks: rawTracks
          .whereType<Map<String, dynamic>>()
          .map(ReadalongAudioTrack.fromJson)
          .where((t) => t.streamUrl.isNotEmpty)
          .toList(),
      segments: rawSegments
          .whereType<Map<String, dynamic>>()
          .map(ReadalongSegment.fromJson)
          .toList(),
    );
  }
}

enum SpreadMode { auto, twoPage, singlePage }

class FixedSpread {
  final int spreadIndex;
  final SpineItem? leftPage;
  final SpineItem rightPage;
  final bool isSingle;
  final bool isGatefold;

  const FixedSpread({
    required this.spreadIndex,
    this.leftPage,
    required this.rightPage,
    required this.isSingle,
    this.isGatefold = false,
  });

  String get label {
    if (isSingle) {
      final idx =
          rightPage.chapterIndex > 0 ? rightPage.chapterIndex : spreadIndex + 1;
      return 'Page $idx';
    }
    final leftIdx =
        leftPage!.chapterIndex > 0 ? leftPage!.chapterIndex : spreadIndex * 2;
    final rightIdx =
        rightPage.chapterIndex > 0 ? rightPage.chapterIndex : leftIdx + 1;
    return 'Pages $leftIdx–$rightIdx';
  }

  bool containsSpineItem(SpineItem item) {
    if (rightPage.id.isNotEmpty && rightPage.id == item.id) return true;
    if (rightPage.chapterIndex == item.chapterIndex && item.chapterIndex > 0) {
      return true;
    }
    if (leftPage != null) {
      if (leftPage!.id.isNotEmpty && leftPage!.id == item.id) return true;
      if (leftPage!.chapterIndex == item.chapterIndex && item.chapterIndex > 0) {
        return true;
      }
    }
    return false;
  }

  bool containsChapter(dynamic identifier) {
    if (identifier == null) return false;
    final idStr = identifier.toString();
    if (rightPage.id == idStr || rightPage.chapterIndex.toString() == idStr) {
      return true;
    }
    if (leftPage != null &&
        (leftPage!.id == idStr || leftPage!.chapterIndex.toString() == idStr)) {
      return true;
    }
    return false;
  }

  bool containsChapterIndex(int chapterIndex, List<SpineItem> spine) {
    if (chapterIndex <= 0) return false;
    if (rightPage.chapterIndex == chapterIndex) return true;
    if (leftPage != null && leftPage!.chapterIndex == chapterIndex) return true;
    final rightPos = spine.indexOf(rightPage);
    if (rightPos >= 0 && (rightPos + 1) == chapterIndex) return true;
    if (leftPage != null) {
      final leftPos = spine.indexOf(leftPage!);
      if (leftPos >= 0 && (leftPos + 1) == chapterIndex) return true;
    }
    return false;
  }
}

List<FixedSpread> buildFixedSpreads(
  List<SpineItem> spine, {
  required bool allowTwoPage,
}) {
  if (spine.isEmpty) return const [];
  if (!allowTwoPage) {
    return List.generate(
      spine.length,
      (i) => FixedSpread(
        spreadIndex: i,
        rightPage: spine[i],
        isSingle: true,
        isGatefold: spine[i].isGatefold,
      ),
    );
  }
  final spreads = <FixedSpread>[
    FixedSpread(
      spreadIndex: 0,
      rightPage: spine[0],
      isSingle: true,
      isGatefold: spine[0].isGatefold,
    ),
  ];
  var i = 1;
  while (i < spine.length) {
    final current = spine[i];
    if (current.isGatefold) {
      spreads.add(FixedSpread(
        spreadIndex: spreads.length,
        rightPage: current,
        isSingle: true,
        isGatefold: true,
      ));
      i++;
      continue;
    }
    if (i + 1 < spine.length && !spine[i + 1].isGatefold) {
      spreads.add(FixedSpread(
        spreadIndex: spreads.length,
        leftPage: current,
        rightPage: spine[i + 1],
        isSingle: false,
      ));
      i += 2;
    } else {
      spreads.add(FixedSpread(
        spreadIndex: spreads.length,
        rightPage: current,
        isSingle: true,
      ));
      i++;
    }
  }
  return spreads;
}

int findSpreadIndexForAnchor(
  List<FixedSpread> spreads,
  SpineItem? anchor, {
  List<SpineItem> spine = const [],
  dynamic fallbackIdentifier,
}) {
  if (spreads.isEmpty) return 0;
  if (anchor != null) {
    for (final spread in spreads) {
      if (spread.containsSpineItem(anchor)) return spread.spreadIndex;
    }
  }
  if (fallbackIdentifier != null) {
    for (final spread in spreads) {
      if (spread.containsChapter(fallbackIdentifier)) return spread.spreadIndex;
    }
    final asInt = int.tryParse(fallbackIdentifier.toString());
    if (asInt != null) {
      for (final spread in spreads) {
        if (spread.containsChapterIndex(asInt, spine)) {
          return spread.spreadIndex;
        }
      }
    }
  }
  return 0;
}

String normalizeEpubHref(String raw) {
  var s = raw.trim().replaceAll('\\', '/');
  final hashIdx = s.indexOf('#');
  if (hashIdx >= 0) s = s.substring(0, hashIdx);
  while (s.startsWith('./')) {
    s = s.substring(2);
  }
  while (s.startsWith('/')) {
    s = s.substring(1);
  }
  return s.toLowerCase();
}

SpineItem? findSpinePageForSegment(List<SpineItem> spine, ReadalongSegment? seg) {
  if (seg == null || spine.isEmpty) return null;
  final segHref = normalizeEpubHref(seg.chapterHref);
  if (segHref.isNotEmpty) {
    for (final item in spine) {
      final itemHref = normalizeEpubHref(item.href ?? '');
      if (itemHref.isNotEmpty && itemHref == segHref) return item;
    }
    final segBase = segHref.split('/').last;
    if (segBase.isNotEmpty) {
      final matches = spine
          .where((item) =>
              normalizeEpubHref(item.href ?? '').split('/').last == segBase)
          .toList();
      if (matches.length == 1) return matches.first;
    }
  }
  if (seg.chapterIndex > 0) {
    for (final item in spine) {
      if (item.chapterIndex == seg.chapterIndex) return item;
    }
    if (seg.chapterIndex - 1 < spine.length) return spine[seg.chapterIndex - 1];
  }
  return null;
}

bool segmentMatchesSpinePage(
  List<SpineItem> spine,
  ReadalongSegment seg,
  SpineItem page,
) {
  final segHref = normalizeEpubHref(seg.chapterHref);
  final pageHref = normalizeEpubHref(page.href ?? '');
  if (segHref.isNotEmpty && pageHref.isNotEmpty) {
    if (segHref == pageHref) return true;
    final segBase = segHref.split('/').last;
    final pageBase = pageHref.split('/').last;
    if (segBase.isNotEmpty && segBase == pageBase) {
      final baseMatches = spine
          .where((item) =>
              normalizeEpubHref(item.href ?? '').split('/').last == segBase)
          .length;
      return baseMatches == 1;
    }
    return false;
  }
  if (seg.chapterIndex > 0) {
    if (page.chapterIndex == seg.chapterIndex) return true;
    if (page.chapterIndex <= 0) {
      final idx = spine.indexOf(page);
      if (idx >= 0 && (idx + 1) == seg.chapterIndex) return true;
    }
  }
  return false;
}

ReadalongSegment? firstSegmentForSpinePage(
  List<SpineItem> spine,
  ReadalongManifest? manifest,
  SpineItem page,
) {
  if (manifest == null || manifest.segments.isEmpty) return null;
  for (final seg in manifest.segments) {
    if (segmentMatchesSpinePage(spine, seg, page)) return seg;
  }
  return null;
}

enum ReaderMode { reflowableEpub, fixedLayoutEpub, pdf }

class ReadalongBlockMatch {
  final int startOffset;
  final int endOffset;

  const ReadalongBlockMatch({required this.startOffset, required this.endOffset});
}
