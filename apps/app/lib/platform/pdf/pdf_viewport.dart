import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import '../../domain/annotations.dart';
import '../../domain/book.dart';
import '../../domain/reader.dart';
import 'pdf_highlight_locator.dart';

/// Hue-preserving 4x5 luminance inversion + 180-degree hue rotation matrix.
const ColorFilter kPdfDarkOledColorFilter = ColorFilter.matrix(<double>[
  0.574, -1.430, -0.144, 0, 255,
  -0.426, -0.430, -0.144, 0, 255,
  -0.426, -1.430, 0.856, 0, 255,
  0, 0, 0, 1, 0,
]);

enum PdfSpreadMode { continuous, singlePage, facing }

class PdfOutlineEntry {
  final String title;
  final int? pageNumber;
  final List<PdfOutlineEntry> children;

  const PdfOutlineEntry({
    required this.title,
    this.pageNumber,
    this.children = const [],
  });

  factory PdfOutlineEntry.fromPdfrxNode(PdfOutlineNode node) {
    return PdfOutlineEntry(
      title: node.title,
      pageNumber: node.dest?.pageNumber,
      children: node.children.map(PdfOutlineEntry.fromPdfrxNode).toList(),
    );
  }
}

int? resolvePdfPreviouslyOnChapterIndex(Book book, int currentPage) {
  final pdfChapters = book.chapters
      .where((c) => c.sourceFormat == 'pdf')
      .toList()
    ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
  if (pdfChapters.isEmpty) return null;

  Chapter? lastCompleted;
  for (final ch in pdfChapters) {
    final start = ch.startPage;
    if (start != null && start < currentPage) lastCompleted = ch;
  }
  return lastCompleted?.chapterIndex ?? pdfChapters.first.chapterIndex;
}

class PdfSelectionPayload {
  final String selectedText;
  final int pageNumber;
  final PdfHighlightLocation location;

  const PdfSelectionPayload({
    required this.selectedText,
    required this.pageNumber,
    required this.location,
  });
}

class PdfSearchProgress {
  final int matchCount;
  final int? currentIndex;
  final bool isSearching;

  const PdfSearchProgress({
    this.matchCount = 0,
    this.currentIndex,
    this.isSearching = false,
  });
}

abstract class PdfViewportAdapter {
  Widget buildViewer({
    required BuildContext context,
    required Uri uri,
    required Map<String, String> headers,
    required int initialPageNumber,
    required PdfSpreadMode spreadMode,
    required ColorFilter? pageImageColorFilter,
    required List<Highlight> highlights,
    required String? bookFileId,
    required Color Function(HighlightTone tone) resolveHighlightColor,
    required Color thumbBackgroundColor,
    required Color thumbBorderColor,
    required TextStyle thumbTextStyle,
    required ValueChanged<int> onPageChanged,
    required void Function(int totalPages, List<PdfOutlineEntry> outline)
        onDocumentReady,
    required ValueChanged<Highlight> onHighlightTap,
    required Widget Function(
      BuildContext context,
      TextSelectionToolbarAnchors anchors,
      PdfSelectionPayload payload,
      VoidCallback dismiss,
    ) selectionMenuBuilder,
  });

  Future<void> goToPage(int pageNumber);
  Future<void> zoomIn();
  Future<void> zoomOut();
  void startTextSearch(String query, ValueChanged<PdfSearchProgress> onUpdate);
  Future<void> nextSearchMatch();
  Future<void> prevSearchMatch();
  void clearTextSearch();
  void dispose();
}

class PdfrxViewportAdapter implements PdfViewportAdapter {
  final PdfViewerController _controller = PdfViewerController();
  PdfTextSearcher? _searcher;
  VoidCallback? _searchListener;
  PdfDocument? _document;

  @override
  Widget buildViewer({
    required BuildContext context,
    required Uri uri,
    required Map<String, String> headers,
    required int initialPageNumber,
    required PdfSpreadMode spreadMode,
    required ColorFilter? pageImageColorFilter,
    required List<Highlight> highlights,
    required String? bookFileId,
    required Color Function(HighlightTone tone) resolveHighlightColor,
    required Color thumbBackgroundColor,
    required Color thumbBorderColor,
    required TextStyle thumbTextStyle,
    required ValueChanged<int> onPageChanged,
    required void Function(int totalPages, List<PdfOutlineEntry> outline)
        onDocumentReady,
    required ValueChanged<Highlight> onHighlightTap,
    required Widget Function(
      BuildContext context,
      TextSelectionToolbarAnchors anchors,
      PdfSelectionPayload payload,
      VoidCallback dismiss,
    ) selectionMenuBuilder,
  }) {
    final (layoutStrategy, paging) = switch (spreadMode) {
      PdfSpreadMode.continuous => (const SequentialPagesLayout(), null),
      PdfSpreadMode.singlePage => (
          const SequentialPagesLayout(
            scrollDirection: Axis.horizontal,
            fitMode: PdfFitMode.fit,
          ),
          const PdfPaging(),
        ),
      PdfSpreadMode.facing => (
          const FacingPagesLayout(coverPage: true, fitMode: PdfFitMode.fit),
          const PdfPaging(),
        ),
    };

    return PdfViewer.uri(
      uri,
      controller: _controller,
      headers: headers.isEmpty ? null : headers,
      initialPageNumber: initialPageNumber,
      preferRangeAccess: true,
      useProgressiveLoading: true,
      params: PdfViewerParams(
        layoutStrategy: layoutStrategy,
        paging: paging,
        pageImageColorFilter: pageImageColorFilter,
        onViewerReady: (document, controller) async {
          _document = document;
          _searcher ??= PdfTextSearcher(_controller);
          List<PdfOutlineEntry> entries = const [];
          try {
            final nodes = await document.loadOutline();
            entries = nodes.map(PdfOutlineEntry.fromPdfrxNode).toList();
          } catch (_) {}
          onDocumentReady(document.pages.length, entries);
        },
        onPageChanged: (pageNumber) {
          if (pageNumber != null && pageNumber > 0) onPageChanged(pageNumber);
        },
        pagePaintCallbacks: [
          if (_searcher != null) _searcher!.pageTextMatchPaintCallback,
          (canvas, pageRect, page) {
            PdfHighlightLocator.paintPageHighlights(
              canvas: canvas,
              pageRect: pageRect,
              page: page,
              highlights: highlights,
              resolveColor: resolveHighlightColor,
              bookFileId: bookFileId,
            );
          },
        ],
        viewerOverlayBuilder: (context, size, handleLinkTap) => [
          PdfViewerScrollThumb(
            controller: _controller,
            orientation: ScrollbarOrientation.right,
            thumbSize: const Size(44, 26),
            thumbBuilder: (context, thumbSize, pageNumber, controller) {
              return Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: thumbBackgroundColor,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: thumbBorderColor),
                ),
                child: Text('${pageNumber ?? 1}', style: thumbTextStyle),
              );
            },
          ),
        ],
        onGeneralTap: (context, controller, details) {
          if (details.type != PdfViewerGeneralTapType.tap) return false;
          final doc = _document;
          if (doc == null) return false;
          final layout = controller.layout;
          for (var i = 0;
              i < layout.pageLayouts.length && i < doc.pages.length;
              i++) {
            final pageRect = layout.pageLayouts[i];
            if (pageRect.contains(details.documentPosition)) {
              final hit = PdfHighlightLocator.hitTestDocumentOffset(
                highlights: highlights,
                page: doc.pages[i],
                pageRect: pageRect,
                documentOffset: details.documentPosition,
                bookFileId: bookFileId,
              );
              if (hit != null) {
                onHighlightTap(hit);
                return true;
              }
              break;
            }
          }
          return false;
        },
        buildContextMenu: (context, params) {
          if (params.contextMenuFor != PdfViewerPart.selectedText ||
              !params.isTextSelectionEnabled) {
            return null;
          }
          return _PdfSelectionContextMenu(
            params: params,
            controller: _controller,
            document: _document,
            fallbackPageNumber: initialPageNumber,
            selectionMenuBuilder: selectionMenuBuilder,
          );
        },
      ),
    );
  }

  @override
  Future<void> goToPage(int pageNumber) async {
    if (_controller.isReady) await _controller.goToPage(pageNumber: pageNumber);
  }

  @override
  Future<void> zoomIn() async {
    if (_controller.isReady) await _controller.zoomUp();
  }

  @override
  Future<void> zoomOut() async {
    if (_controller.isReady) await _controller.zoomDown();
  }

  @override
  void startTextSearch(String query, ValueChanged<PdfSearchProgress> onUpdate) {
    final searcher = _searcher ??= PdfTextSearcher(_controller);
    if (_searchListener != null) searcher.removeListener(_searchListener!);
    _searchListener = () {
      onUpdate(
        PdfSearchProgress(
          matchCount: searcher.matches.length,
          currentIndex: searcher.currentIndex,
          isSearching: searcher.isSearching,
        ),
      );
    };
    searcher.addListener(_searchListener!);
    searcher.startTextSearch(query, caseInsensitive: true);
  }

  @override
  Future<void> nextSearchMatch() async {
    await _searcher?.goToNextMatch();
  }

  @override
  Future<void> prevSearchMatch() async {
    await _searcher?.goToPrevMatch();
  }

  @override
  void clearTextSearch() {
    final listener = _searchListener;
    if (_searcher != null && listener != null) {
      _searcher!.removeListener(listener);
      _searchListener = null;
    }
    _searcher?.resetTextSearch();
  }

  @override
  void dispose() {
    clearTextSearch();
  }
}

class _PdfSelectionContextMenu extends StatefulWidget {
  final PdfViewerContextMenuBuilderParams params;
  final PdfViewerController controller;
  final PdfDocument? document;
  final int fallbackPageNumber;
  final Widget Function(
    BuildContext context,
    TextSelectionToolbarAnchors anchors,
    PdfSelectionPayload payload,
    VoidCallback dismiss,
  ) selectionMenuBuilder;

  const _PdfSelectionContextMenu({
    required this.params,
    required this.controller,
    required this.document,
    required this.fallbackPageNumber,
    required this.selectionMenuBuilder,
  });

  @override
  State<_PdfSelectionContextMenu> createState() =>
      _PdfSelectionContextMenuState();
}

class _PdfSelectionContextMenuState extends State<_PdfSelectionContextMenu> {
  late Future<({String text, List<PdfPageTextRange> ranges})> _selectionFuture;

  @override
  void initState() {
    super.initState();
    _selectionFuture = _loadSelection();
  }

  @override
  void didUpdateWidget(covariant _PdfSelectionContextMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.params.anchorA != widget.params.anchorA ||
        oldWidget.params.anchorB != widget.params.anchorB) {
      _selectionFuture = _loadSelection();
    }
  }

  Future<({String text, List<PdfPageTextRange> ranges})> _loadSelection() async {
    final text = await widget.params.textSelectionDelegate.getSelectedText();
    final ranges =
        await widget.params.textSelectionDelegate.getSelectedTextRanges();
    return (text: text, ranges: ranges);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<({String text, List<PdfPageTextRange> ranges})>(
      future: _selectionFuture,
      builder: (ctx, snapshot) {
        final data = snapshot.data;
        if (data == null || data.text.trim().isEmpty) {
          return const SizedBox.shrink();
        }
        final firstRange = data.ranges.isNotEmpty ? data.ranges.first : null;
        final pageNumber = firstRange?.pageNumber ??
            widget.controller.pageNumber ??
            widget.fallbackPageNumber;
        final pageRanges = data.ranges
            .where((r) => r.pageNumber == pageNumber)
            .toList(growable: false);
        final doc = widget.document;
        final page = (doc != null &&
                pageNumber >= 1 &&
                pageNumber <= doc.pages.length)
            ? doc.pages[pageNumber - 1]
            : null;
        final pdfRects = PdfHighlightLocator.rectsFromRanges(pageRanges);
        final location = PdfHighlightLocator.buildLocation(
          pageNumber: pageNumber,
          pageWidth: page?.width ?? 612.0,
          pageHeight: page?.height ?? 792.0,
          pdfRects: pdfRects,
          startChar: pageRanges.isNotEmpty ? pageRanges.first.start : null,
          endChar: pageRanges.isNotEmpty ? pageRanges.last.end : null,
        );
        final anchors = TextSelectionToolbarAnchors(
          primaryAnchor: widget.params.anchorA,
          secondaryAnchor: widget.params.anchorB ?? widget.params.anchorA,
        );
        return widget.selectionMenuBuilder(
          ctx,
          anchors,
          PdfSelectionPayload(
            selectedText: data.text.trim(),
            pageNumber: pageNumber,
            location: location,
          ),
          () {
            widget.params.dismissContextMenu();
            widget.params.textSelectionDelegate.clearTextSelection();
          },
        );
      },
    );
  }
}
