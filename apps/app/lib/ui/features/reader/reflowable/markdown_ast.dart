import '../../../../domain/annotations.dart';
import '../../../../domain/reader.dart';

enum ChapterBlockKind { heading, paragraph, blockquote, listItem, codeBlock }

class ChapterBlock {
  final int index;
  final ChapterBlockKind kind;
  final int headingLevel;
  final String text;
  final String? listMarker;
  final int globalStartOffset;
  final int globalEndOffset;

  const ChapterBlock({
    required this.index,
    required this.kind,
    this.headingLevel = 0,
    required this.text,
    this.listMarker,
    required this.globalStartOffset,
    required this.globalEndOffset,
  });
}

class ChapterDocument {
  final List<ChapterBlock> blocks;
  final String plainText;

  const ChapterDocument({
    required this.blocks,
    required this.plainText,
  });
}

class ActiveReadalongBlockMatch {
  final int blockIndex;
  final ReadalongBlockMatch match;

  const ActiveReadalongBlockMatch({
    required this.blockIndex,
    required this.match,
  });
}

class HighlightSpanRange {
  final int startOffset;
  final int endOffset;
  final Highlight highlight;

  const HighlightSpanRange({
    required this.startOffset,
    required this.endOffset,
    required this.highlight,
  });
}

final RegExp _headingPattern = RegExp(r'^(#{1,6})\s+(.*)$');
final RegExp _unorderedListPattern = RegExp(r'^[-*+]\s+(.*)$');
final RegExp _orderedListPattern = RegExp(r'^(\d+[.)])\s+(.*)$');
final RegExp _fencePattern = RegExp(r'^```');
final RegExp _htmlTagPattern = RegExp(r'</?[a-zA-Z][^>]*>');

const Map<String, String> _namedEntities = {
  '&amp;': '&',
  '&lt;': '<',
  '&gt;': '>',
  '&quot;': '"',
  '&#39;': "'",
  '&apos;': "'",
  '&nbsp;': ' ',
  '&mdash;': '—',
  '&ndash;': '–',
  '&rsquo;': '’',
  '&lsquo;': '‘',
  '&rdquo;': '”',
  '&ldquo;': '“',
  '&hellip;': '…',
};

String _decodeEntities(String input) {
  var out = input;
  _namedEntities.forEach((entity, char) {
    if (out.contains(entity)) out = out.replaceAll(entity, char);
  });
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return (code != null && code > 0 && code <= 0x10FFFF)
        ? String.fromCharCode(code)
        : m.group(0)!;
  });
  return out;
}

String _stripInlineMarkdown(String raw) {
  var s = _decodeEntities(raw.replaceAll(_htmlTagPattern, ''));
  // Links and images keep visible label text.
  s = s.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]+\)'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m.group(1)!);
  // Bold / italic / inline code markers without mangling snake_case identifiers.
  s = s.replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'__(.+?)__'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'(?<!\*)\*([^*\n]+)\*(?!\*)'), (m) => m.group(1)!);
  s = s.replaceAllMapped(
    RegExp(r'(?<![\w\\])_([^_\n]+)_(?![\w])'),
    (m) => m.group(1)!,
  );
  return s.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
}

/// Parses chapter markdown/plain text into indexed [ChapterBlock] nodes with
/// exact offsets into the concatenated document plain text.
ChapterDocument parseChapterMarkdown(String raw) {
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final blocks = <ChapterBlock>[];
  final docBuffer = StringBuffer();

  void addBlock({
    required ChapterBlockKind kind,
    required String text,
    int headingLevel = 0,
    String? listMarker,
  }) {
    final cleaned = kind == ChapterBlockKind.codeBlock
        ? _decodeEntities(text.trimRight())
        : _stripInlineMarkdown(text);
    if (cleaned.isEmpty) return;
    if (docBuffer.isNotEmpty) docBuffer.write('\n\n');
    final start = docBuffer.length;
    docBuffer.write(cleaned);
    final end = docBuffer.length;
    blocks.add(
      ChapterBlock(
        index: blocks.length,
        kind: kind,
        headingLevel: headingLevel,
        text: cleaned,
        listMarker: listMarker,
        globalStartOffset: start,
        globalEndOffset: end,
      ),
    );
  }

  final paraLines = <String>[];
  final quoteLines = <String>[];
  final codeLines = <String>[];
  var inCode = false;

  void flushParagraph() {
    if (paraLines.isEmpty) return;
    addBlock(kind: ChapterBlockKind.paragraph, text: paraLines.join(' '));
    paraLines.clear();
  }

  void flushQuote() {
    if (quoteLines.isEmpty) return;
    addBlock(kind: ChapterBlockKind.blockquote, text: quoteLines.join(' '));
    quoteLines.clear();
  }

  for (final rawLine in lines) {
    final trimmed = rawLine.trim();

    if (inCode) {
      if (_fencePattern.hasMatch(trimmed)) {
        addBlock(kind: ChapterBlockKind.codeBlock, text: codeLines.join('\n'));
        codeLines.clear();
        inCode = false;
      } else {
        codeLines.add(rawLine);
      }
      continue;
    }

    if (_fencePattern.hasMatch(trimmed)) {
      flushParagraph();
      flushQuote();
      inCode = true;
      continue;
    }

    if (trimmed.isEmpty) {
      flushParagraph();
      flushQuote();
      continue;
    }

    if (trimmed.startsWith('>')) {
      flushParagraph();
      quoteLines.add(trimmed.replaceFirst(RegExp(r'^>\s?'), ''));
      continue;
    }
    flushQuote();

    final headingMatch = _headingPattern.firstMatch(trimmed);
    if (headingMatch != null) {
      flushParagraph();
      addBlock(
        kind: ChapterBlockKind.heading,
        headingLevel: headingMatch.group(1)!.length,
        text: headingMatch.group(2)!.replaceFirst(RegExp(r'\s+#+$'), ''),
      );
      continue;
    }

    final ulMatch = _unorderedListPattern.firstMatch(trimmed);
    if (ulMatch != null) {
      flushParagraph();
      addBlock(
        kind: ChapterBlockKind.listItem,
        listMarker: '•',
        text: ulMatch.group(1)!,
      );
      continue;
    }

    final olMatch = _orderedListPattern.firstMatch(trimmed);
    if (olMatch != null) {
      flushParagraph();
      addBlock(
        kind: ChapterBlockKind.listItem,
        listMarker: olMatch.group(1)!,
        text: olMatch.group(2)!,
      );
      continue;
    }

    paraLines.add(trimmed);
  }

  if (inCode && codeLines.isNotEmpty) {
    addBlock(kind: ChapterBlockKind.codeBlock, text: codeLines.join('\n'));
  }
  flushParagraph();
  flushQuote();

  return ChapterDocument(blocks: blocks, plainText: docBuffer.toString());
}

String _normalizeChar(String ch) => switch (ch) {
      '’' || '‘' => "'",
      '”' || '“' => '"',
      '—' || '–' => '-',
      '\u00A0' => ' ',
      _ => ch.toLowerCase(),
    };

bool _isWhitespaceUnit(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x0A ||
    unit == 0x0D ||
    unit == 0x00A0;

({String text, List<int> starts, List<int> ends}) _normalizeWithMap(
  String input,
) {
  final buf = StringBuffer();
  final starts = <int>[];
  final ends = <int>[];
  var i = 0;
  while (i < input.length) {
    if (_isWhitespaceUnit(input.codeUnitAt(i))) {
      final wsStart = i;
      while (i < input.length && _isWhitespaceUnit(input.codeUnitAt(i))) {
        i++;
      }
      if (buf.isNotEmpty && i < input.length) {
        buf.write(' ');
        starts.add(wsStart);
        ends.add(i);
      }
      continue;
    }
    final step = input.codeUnitAt(i) >= 0xD800 &&
            input.codeUnitAt(i) <= 0xDBFF &&
            i + 1 < input.length
        ? 2
        : 1;
    final rawChar = input.substring(i, i + step);
    final norm = _normalizeChar(rawChar);
    for (var k = 0; k < norm.length; k++) {
      buf.write(norm[k]);
      starts.add(i);
      ends.add(i + step);
    }
    i += step;
  }
  return (text: buf.toString(), starts: starts, ends: ends);
}

/// Finds the exact [ReadalongBlockMatch] for [segmentText] within [blockText]
/// starting at [searchFrom]. Strictly block-scoped so repeated short phrases
/// never highlight every occurrence across an entire chapter.
ReadalongBlockMatch? findReadalongMatchInBlock(
  String blockText,
  String segmentText, {
  int searchFrom = 0,
}) {
  final query = segmentText.trim();
  if (blockText.isEmpty || query.isEmpty) return null;
  final from = searchFrom.clamp(0, blockText.length);

  // Fast path: exact substring match.
  final exact = blockText.indexOf(query, from);
  if (exact >= 0) {
    return ReadalongBlockMatch(
      startOffset: exact,
      endOffset: exact + query.length,
    );
  }

  // Case-insensitive exact-length match.
  final lowerBlock = blockText.toLowerCase();
  final lowerQuery = query.toLowerCase();
  final ci = lowerBlock.indexOf(lowerQuery, from);
  if (ci >= 0) {
    return ReadalongBlockMatch(
      startOffset: ci,
      endOffset: ci + query.length,
    );
  }

  // Normalized whitespace & typographic punctuation match with offset map.
  final normBlock = _normalizeWithMap(blockText);
  final normQuery = _normalizeWithMap(query).text.trim();
  if (normQuery.isEmpty || normBlock.text.isEmpty) return null;

  var normFrom = normBlock.starts.length;
  for (var idx = 0; idx < normBlock.starts.length; idx++) {
    if (normBlock.starts[idx] >= from) {
      normFrom = idx;
      break;
    }
  }
  if (normFrom >= normBlock.text.length) return null;

  final matchedIdx = normBlock.text.indexOf(normQuery, normFrom);
  if (matchedIdx < 0) return null;

  final lastIdx = matchedIdx + normQuery.length - 1;
  if (lastIdx >= normBlock.ends.length) return null;

  return ReadalongBlockMatch(
    startOffset: normBlock.starts[matchedIdx],
    endOffset: normBlock.ends[lastIdx],
  );
}

/// Locates the single active block and segment span inside [doc] for [segment].
ActiveReadalongBlockMatch? resolveActiveReadalongInDocument(
  ChapterDocument doc,
  ReadalongSegment? segment, {
  int? preferredBlockIndex,
  int preferredCharOffset = 0,
}) {
  if (segment == null || doc.blocks.isEmpty || segment.text.trim().isEmpty) {
    return null;
  }

  if (preferredBlockIndex != null &&
      preferredBlockIndex >= 0 &&
      preferredBlockIndex < doc.blocks.length) {
    final sameBlock = findReadalongMatchInBlock(
      doc.blocks[preferredBlockIndex].text,
      segment.text,
      searchFrom: preferredCharOffset,
    );
    if (sameBlock != null) {
      return ActiveReadalongBlockMatch(
        blockIndex: preferredBlockIndex,
        match: sameBlock,
      );
    }
  }

  final startIdx = (preferredBlockIndex ?? 0).clamp(0, doc.blocks.length - 1);
  for (var i = startIdx; i < doc.blocks.length; i++) {
    final m = findReadalongMatchInBlock(doc.blocks[i].text, segment.text);
    if (m != null) {
      return ActiveReadalongBlockMatch(blockIndex: i, match: m);
    }
  }

  for (var i = 0; i < startIdx; i++) {
    final m = findReadalongMatchInBlock(doc.blocks[i].text, segment.text);
    if (m != null) {
      return ActiveReadalongBlockMatch(blockIndex: i, match: m);
    }
  }

  if (preferredBlockIndex != null &&
      preferredBlockIndex >= 0 &&
      preferredBlockIndex < doc.blocks.length &&
      preferredCharOffset > 0) {
    final m = findReadalongMatchInBlock(
      doc.blocks[preferredBlockIndex].text,
      segment.text,
    );
    if (m != null) {
      return ActiveReadalongBlockMatch(
        blockIndex: preferredBlockIndex,
        match: m,
      );
    }
  }
  return null;
}

/// Resolves persisted user highlights into non-empty local ranges for [block].
List<HighlightSpanRange> resolveBlockHighlightSpans(
  ChapterBlock block,
  List<Highlight> highlights,
) {
  if (highlights.isEmpty || block.text.isEmpty) return const [];
  final spans = <HighlightSpanRange>[];
  for (final h in highlights) {
    final startP = h.startParagraph;
    final endP = h.endParagraph;
    final startO = h.startOffset;
    final endO = h.endOffset;

    if (startP == block.index &&
        (endP == null || endP == block.index) &&
        startO != null &&
        endO != null &&
        endO > startO &&
        endO <= block.text.length) {
      spans.add(
        HighlightSpanRange(
          startOffset: startO.clamp(0, block.text.length),
          endOffset: endO.clamp(0, block.text.length),
          highlight: h,
        ),
      );
      continue;
    }

    if (startP == null && startO != null && endO != null && endO > startO) {
      final overlapStart =
          startO > block.globalStartOffset ? startO : block.globalStartOffset;
      final overlapEnd =
          endO < block.globalEndOffset ? endO : block.globalEndOffset;
      if (overlapEnd > overlapStart) {
        spans.add(
          HighlightSpanRange(
            startOffset: overlapStart - block.globalStartOffset,
            endOffset: overlapEnd - block.globalStartOffset,
            highlight: h,
          ),
        );
        continue;
      }
    }

    final fallback = findReadalongMatchInBlock(block.text, h.selectedText);
    if (fallback != null) {
      spans.add(
        HighlightSpanRange(
          startOffset: fallback.startOffset,
          endOffset: fallback.endOffset,
          highlight: h,
        ),
      );
    }
  }
  spans.sort((a, b) => a.startOffset.compareTo(b.startOffset));
  return spans;
}
