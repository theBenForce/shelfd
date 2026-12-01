import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pdfrx/pdfrx.dart';
import '../../../../data/models/audiobook.dart';
import '../../../../data/models/book.dart';
import '../../../../data/models/highlight.dart';
import '../../../../data/repositories/reader_repository.dart';
import '../../../../platform/wake_lock.dart';
import '../../../core/theme.dart';
import '../../../core/tokens.dart';
import '../../../core/typography.dart';
import '../../../state/providers.dart';
import '../../audiobook/widgets/mini_player_bar.dart';
import '../../recap/previously_on_sheet.dart';
import '../shared/kindle_selection_toolbar.dart';
import '../shared/reader_highlight_sheets.dart';
import 'pdf_highlight_locator.dart';
import 'pdf_outline_drawer.dart';

/// Hue-preserving 4x5 luminance inversion + 180-degree hue rotation matrix
/// for Dark OLED PDF viewing.
const ColorFilter kPdfDarkOledColorFilter = ColorFilter.matrix(<double>[
  0.574, -1.430, -0.144, 0, 255,
  -0.426, -0.430, -0.144, 0, 255,
  -0.426, -1.430, 0.856, 0, 255,
  0, 0, 0, 1, 0,
]);

enum PdfSpreadMode {
  continuous,
  singlePage,
  facing,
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

/// Lightweight viewport seam encapsulating `pdfrx` viewer mounting, paging,
/// outline loading, text search, and selection queries so headless widget tests
/// can run without loading native `libpdfium.so`.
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
    final layoutStrategy = spreadMode == PdfSpreadMode.facing
        ? const FacingPagesLayout(coverPage: true)
        : const SequentialPagesLayout();

    return PdfViewer.uri(
      uri,
      controller: _controller,
      headers: headers.isEmpty ? null : headers,
      initialPageNumber: initialPageNumber,
      preferRangeAccess: true,
      useProgressiveLoading: true,
      params: PdfViewerParams(
        layoutStrategy: layoutStrategy,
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
          if (pageNumber != null && pageNumber > 0) {
            onPageChanged(pageNumber);
          }
        },
        pagePaintCallbacks: [
          if (_searcher != null) _searcher!.pageTextMatchPaintCallback,
          (canvas, pageRect, page) {
            PdfHighlightLocator.paintPageHighlights(
              canvas: canvas,
              pageRect: pageRect,
              page: page,
              highlights: highlights,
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
              final colors = ShelfdColors.of(context);
              return Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border),
                ),
                child: Text(
                  '${pageNumber ?? 1}',
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: colors.ink,
                  ),
                ),
              );
            },
          ),
        ],
        onGeneralTap: (context, controller, details) {
          if (details.type != PdfViewerGeneralTapType.tap) return false;
          final doc = _document;
          if (doc == null) return false;
          final layout = controller.layout;
          for (var i = 0; i < layout.pageLayouts.length && i < doc.pages.length; i++) {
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
          return FutureBuilder<({String text, List<PdfPageTextRange> ranges})>(
            future: () async {
              final text = await params.textSelectionDelegate.getSelectedText();
              final ranges =
                  await params.textSelectionDelegate.getSelectedTextRanges();
              return (text: text, ranges: ranges);
            }(),
            builder: (ctx, snapshot) {
              final data = snapshot.data;
              if (data == null || data.text.trim().isEmpty) {
                return const SizedBox.shrink();
              }
              final firstRange =
                  data.ranges.isNotEmpty ? data.ranges.first : null;
              final pageNumber = firstRange?.pageNumber ??
                  _controller.pageNumber ??
                  initialPageNumber;
              final doc = _document;
              final page = (doc != null &&
                      pageNumber >= 1 &&
                      pageNumber <= doc.pages.length)
                  ? doc.pages[pageNumber - 1]
                  : null;
              final pdfRects = firstRange != null
                  ? [firstRange.bounds]
                  : const <PdfRect>[];
              final location = PdfHighlightLocator.buildLocation(
                pageNumber: pageNumber,
                pageWidth: page?.width ?? 612.0,
                pageHeight: page?.height ?? 792.0,
                pdfRects: pdfRects,
                startChar: firstRange?.start,
                endChar: firstRange?.end,
              );
              final anchors = TextSelectionToolbarAnchors(
                primaryAnchor: params.anchorA,
                secondaryAnchor: params.anchorB ?? params.anchorA,
              );
              return selectionMenuBuilder(
                ctx,
                anchors,
                PdfSelectionPayload(
                  selectedText: data.text.trim(),
                  pageNumber: pageNumber,
                  location: location,
                ),
                () {
                  params.dismissContextMenu();
                  params.textSelectionDelegate.clearTextSelection();
                },
              );
            },
          );
        },
      ),
    );
  }

  @override
  Future<void> goToPage(int pageNumber) async {
    if (_controller.isReady) {
      await _controller.goToPage(pageNumber: pageNumber);
    }
  }

  @override
  Future<void> zoomIn() async {
    if (_controller.isReady) {
      await _controller.zoomUp();
    }
  }

  @override
  Future<void> zoomOut() async {
    if (_controller.isReady) {
      await _controller.zoomDown();
    }
  }

  @override
  void startTextSearch(String query, ValueChanged<PdfSearchProgress> onUpdate) {
    final searcher = _searcher ??= PdfTextSearcher(_controller);
    if (_searchListener != null) {
      searcher.removeListener(_searchListener!);
    }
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
    if (_searcher != null) {
      if (_searchListener != null) {
        _searcher!.removeListener(_searchListener!);
        _searchListener = null;
      }
      _searcher!.resetTextSearch();
    }
  }

  @override
  void dispose() {
    clearTextSearch();
    _searcher?.dispose();
  }
}

class PdfReaderView extends ConsumerStatefulWidget {
  final Book book;
  final BookFile? pdfFile;
  final int? initialPage;
  final Widget? formatSwitcher;
  final PdfViewportAdapter? viewportAdapter;
  final VoidCallback? onClose;

  const PdfReaderView({
    super.key,
    required this.book,
    this.pdfFile,
    this.initialPage,
    this.formatSwitcher,
    this.viewportAdapter,
    this.onClose,
  });

  @override
  ConsumerState<PdfReaderView> createState() => _PdfReaderViewState();
}

class _PdfReaderViewState extends ConsumerState<PdfReaderView>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final FocusNode _focusNode = FocusNode();
  final TextEditingController _searchController = TextEditingController();

  late final PdfViewportAdapter _adapter;
  late final bool _ownsAdapter;
  ScreenWakeLock? _wakeLock;

  int _currentPage = 1;
  int _totalPages = 0;
  List<PdfOutlineEntry> _outline = const [];
  PdfSpreadMode _spreadMode = PdfSpreadMode.continuous;
  String _pdfColorMode = 'original';
  bool _searchVisible = false;
  PdfSearchProgress _searchProgress = const PdfSearchProgress();

  Timer? _progressDebounce;
  bool _hasDirtyProgress = false;
  ReaderRepository? _readerRepo;

  BookFile? get _effectivePdfFile =>
      widget.pdfFile ?? widget.book.primaryPdfFile;

  bool get _isScannedPdf {
    final fileStatus = _effectivePdfFile?.textLayerStatus;
    if (fileStatus != null && fileStatus.isNotEmpty) {
      return fileStatus == 'none';
    }
    return widget.book.textLayerStatus == 'none';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsAdapter = widget.viewportAdapter == null;
    _adapter = widget.viewportAdapter ?? PdfrxViewportAdapter();
    _wakeLock = ref.read(screenWakeLockProvider);
    _readerRepo = ref.read(readerRepositoryProvider);
    unawaited(_wakeLock?.setEnabled(true));

    final storage = ref.read(storageServiceProvider);
    _pdfColorMode = storage.getPdfColorMode();

    final savedPdfProgress = widget.book.readingProgressByFormat['pdf'];
    _currentPage = widget.initialPage ??
        (savedPdfProgress?.pageNumber != null &&
                savedPdfProgress!.pageNumber! > 0
            ? savedPdfProgress.pageNumber!
            : 1);
    _totalPages = _effectivePdfFile?.pageCount ??
        savedPdfProgress?.totalPages ??
        0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _flushProgressSync();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushProgressSync();
    _progressDebounce?.cancel();
    unawaited(_wakeLock?.setEnabled(false));
    if (_ownsAdapter) {
      _adapter.dispose();
    }
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _scheduleProgressSync() {
    _hasDirtyProgress = true;
    _progressDebounce?.cancel();
    _progressDebounce = Timer(const Duration(seconds: 3), _flushProgressSync);
  }

  void _flushProgressSync() {
    if (!_hasDirtyProgress) return;
    _hasDirtyProgress = false;
    _progressDebounce?.cancel();
    final progress = _totalPages > 0
        ? (_currentPage / _totalPages).clamp(0.0, 1.0)
        : 0.0;
    final readerRepo = _readerRepo;
    if (readerRepo == null) return;
    unawaited(
      readerRepo
          .saveReadingProgress(
            widget.book.id,
            format: 'pdf',
            fileId: _effectivePdfFile?.id,
            pageNumber: _currentPage,
            totalPages: _totalPages > 0 ? _totalPages : null,
            progress: progress,
          )
          .then<void>((_) {}, onError: (_) {}),
    );
  }

  void _onPageChanged(int pageNumber) {
    if (!mounted || pageNumber <= 0) return;
    setState(() {
      _currentPage = pageNumber;
    });
    _scheduleProgressSync();
  }

  void _onDocumentReady(int totalPages, List<PdfOutlineEntry> outline) {
    if (!mounted) return;
    setState(() {
      if (totalPages > 0) _totalPages = totalPages;
      _outline = outline;
    });
  }

  Future<void> _toggleColorMode() async {
    final nextMode = _pdfColorMode == 'dark' ? 'original' : 'dark';
    setState(() {
      _pdfColorMode = nextMode;
    });
    await ref.read(storageServiceProvider).savePdfColorMode(nextMode);
  }

  void _cycleSpreadMode() {
    setState(() {
      _spreadMode = switch (_spreadMode) {
        PdfSpreadMode.continuous => PdfSpreadMode.singlePage,
        PdfSpreadMode.singlePage => PdfSpreadMode.facing,
        PdfSpreadMode.facing => PdfSpreadMode.continuous,
      };
    });
  }

  Future<void> _toggleBookmark() async {
    final progress = _totalPages > 0
        ? (_currentPage / _totalPages).clamp(0.0, 1.0)
        : 0.0;
    try {
      await ref.read(bookRepositoryProvider).createBookmark(
            widget.book.id,
            title: 'Page $_currentPage',
            progress: progress,
            format: 'pdf',
            bookFileId: _effectivePdfFile?.id,
            pageNumber: _currentPage,
            location: 'page=$_currentPage',
          );
      ref.read(bookDetailProvider(widget.book.id).notifier).loadBook();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Bookmarked Page $_currentPage'),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to add bookmark: $e')),
        );
      }
    }
  }

  Future<void> _createPdfHighlight({
    required PdfSelectionPayload payload,
    required KindleHighlightColor color,
    String? note,
  }) async {
    try {
      await ref.read(bookRepositoryProvider).createHighlight(
            widget.book.id,
            selectedText: payload.selectedText,
            color: color.name,
            note: note,
            format: 'pdf',
            bookFileId: _effectivePdfFile?.id,
            pageNumber: payload.pageNumber,
            location: payload.location.toJsonString(),
          );
      await ref.read(bookDetailProvider(widget.book.id).notifier).loadBook();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              note != null && note.isNotEmpty
                  ? 'Note saved on Page ${payload.pageNumber}'
                  : 'Highlighted on Page ${payload.pageNumber}',
            ),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save highlight: $e')),
        );
      }
    }
  }

  void _showAddNoteSheet(PdfSelectionPayload payload) {
    final colors = ShelfdColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTokens.radiusLg),
        ),
      ),
      builder: (ctx) => ReaderAddNoteSheet(
        selectedText: payload.selectedText,
        onSave: (color, note) {
          Navigator.of(ctx).pop();
          unawaited(
            _createPdfHighlight(payload: payload, color: color, note: note),
          );
        },
      ),
    );
  }

  void _showExistingHighlightSheet(Highlight highlight) {
    final colors = ShelfdColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTokens.radiusLg),
        ),
      ),
      builder: (ctx) => ReaderExistingHighlightSheet(
        highlight: highlight,
        onDelete: () {
          Navigator.of(ctx).pop();
          ref
              .read(bookDetailProvider(widget.book.id).notifier)
              .removeHighlight(highlight.id);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Highlight deleted'),
              duration: Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
            ),
          );
        },
      ),
    );
  }

  void _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.pageDown) {
      final next = _totalPages > 0
          ? (_currentPage + 1).clamp(1, _totalPages)
          : _currentPage + 1;
      unawaited(_adapter.goToPage(next));
    } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      final prev = (_currentPage - 1).clamp(1, _totalPages > 0 ? _totalPages : 1);
      unawaited(_adapter.goToPage(prev));
    } else if (event.logicalKey == LogicalKeyboardKey.equal ||
        event.logicalKey == LogicalKeyboardKey.add) {
      unawaited(_adapter.zoomIn());
    } else if (event.logicalKey == LogicalKeyboardKey.minus) {
      unawaited(_adapter.zoomOut());
    } else if (event.logicalKey == LogicalKeyboardKey.keyF &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      setState(() => _searchVisible = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final apiService = ref.watch(apiServiceProvider);
    final detailState = ref.watch(bookDetailProvider(widget.book.id));
    final audioState = ref.watch(audioPlayerProvider);

    final effectiveBook = detailState.book ?? widget.book;
    final highlights = effectiveBook.highlights;
    final pdfFile = _effectivePdfFile;
    final streamUrl = pdfFile != null
        ? apiService.getBookFileStreamUrl(
            widget.book.id,
            pdfFile.id,
            includeQueryToken: false,
          )
        : '';
    final headers = <String, String>{
      if (apiService.token != null &&
          apiService.token!.isNotEmpty &&
          streamUrl.isNotEmpty &&
          apiService.isSameOriginAsServer(streamUrl))
        'Authorization': 'Bearer ${apiService.token}',
    };

    final spreadIcon = switch (_spreadMode) {
      PdfSpreadMode.continuous => Icons.view_day_outlined,
      PdfSpreadMode.singlePage => Icons.crop_portrait_rounded,
      PdfSpreadMode.facing => Icons.menu_book_rounded,
    };
    final spreadTooltip = switch (_spreadMode) {
      PdfSpreadMode.continuous => 'Layout: Continuous (tap for Single Page)',
      PdfSpreadMode.singlePage => 'Layout: Single Page (tap for Facing Spread)',
      PdfSpreadMode.facing => 'Layout: Two-Page Spread (tap for Continuous)',
    };

    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor:
            _pdfColorMode == 'dark' ? Colors.black : colors.background,
        drawer: PdfOutlineDrawer(
          book: effectiveBook,
          outline: _outline,
          currentPage: _currentPage,
          totalPages: _totalPages,
          onJumpToPage: (page) {
            setState(() => _currentPage = page);
            unawaited(_adapter.goToPage(page));
            _scheduleProgressSync();
          },
          onOpenPreviouslyOn: (chapterIndex, ceilingLabel) {
            showPreviouslyOnSheet(
              context,
              bookId: widget.book.id,
              bookTitle: effectiveBook.title,
              chapterIndex: chapterIndex,
              ceilingLabel: ceilingLabel,
            );
          },
        ),
        appBar: AppBar(
          backgroundColor: colors.surface,
          foregroundColor: colors.ink,
          elevation: 0,
          leading: IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () {
              _flushProgressSync();
              if (widget.onClose != null) {
                widget.onClose!();
              } else if (context.canPop()) {
                context.pop();
              } else {
                context.go('/books/${widget.book.id}');
              }
            },
          ),
          titleSpacing: 0,
          title: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      effectiveBook.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleSerif(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                    Text(
                      _totalPages > 0
                          ? 'Page $_currentPage of $_totalPages'
                          : 'Page $_currentPage',
                      key: const Key('pdf_page_counter'),
                      style: AppTypography.mono(
                        fontSize: 11,
                        color: colors.mutedInk,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.formatSwitcher != null) ...[
                const SizedBox(width: AppTokens.space8),
                widget.formatSwitcher!,
              ],
            ],
          ),
          actions: [
            IconButton(
              key: const Key('pdf_outline_button'),
              tooltip: 'Outline & Jump to Page',
              icon: const Icon(Icons.toc_rounded),
              onPressed: () => _scaffoldKey.currentState?.openDrawer(),
            ),
            IconButton(
              key: const Key('pdf_search_button'),
              tooltip: 'Search in PDF',
              icon: const Icon(Icons.search_rounded),
              onPressed: () {
                setState(() {
                  _searchVisible = !_searchVisible;
                  if (!_searchVisible) {
                    _searchController.clear();
                    _adapter.clearTextSearch();
                    _searchProgress = const PdfSearchProgress();
                  }
                });
              },
            ),
            IconButton(
              key: const Key('pdf_spread_mode_toggle'),
              tooltip: spreadTooltip,
              icon: Icon(spreadIcon),
              onPressed: _cycleSpreadMode,
            ),
            IconButton(
              key: const Key('pdf_color_mode_toggle'),
              tooltip: _pdfColorMode == 'dark'
                  ? 'Dark OLED (tap for Original)'
                  : 'Original (tap for Dark OLED)',
              icon: Icon(
                _pdfColorMode == 'dark'
                    ? Icons.dark_mode_rounded
                    : Icons.light_mode_outlined,
                color: _pdfColorMode == 'dark'
                    ? colors.accentPrimary
                    : colors.ink,
              ),
              onPressed: _toggleColorMode,
            ),
            IconButton(
              key: const Key('pdf_bookmark_button'),
              tooltip: 'Bookmark Page',
              icon: const Icon(Icons.bookmark_add_outlined),
              onPressed: _toggleBookmark,
            ),
          ],
        ),
        body: Column(
          children: [
            if (_searchVisible) _buildSearchBar(colors),
            Expanded(
              child: pdfFile == null
                  ? Center(
                      child: Text(
                        'No PDF file attached to this book.',
                        style: AppTypography.bodySans(
                          fontSize: 14,
                          color: colors.mutedInk,
                        ),
                      ),
                    )
                  : _adapter.buildViewer(
                      context: context,
                      uri: Uri.parse(streamUrl),
                      headers: headers,
                      initialPageNumber: _currentPage,
                      spreadMode: _spreadMode,
                      pageImageColorFilter: _pdfColorMode == 'dark'
                          ? kPdfDarkOledColorFilter
                          : null,
                      highlights: highlights,
                      bookFileId: pdfFile.id,
                      onPageChanged: _onPageChanged,
                      onDocumentReady: _onDocumentReady,
                      onHighlightTap: _showExistingHighlightSheet,
                      selectionMenuBuilder: (ctx, anchors, payload, dismiss) {
                        return KindleSelectionToolbar(
                          anchors: anchors,
                          onColorSelected: (color) {
                            dismiss();
                            unawaited(
                              _createPdfHighlight(
                                payload: payload,
                                color: color,
                              ),
                            );
                          },
                          onAddNote: () {
                            dismiss();
                            _showAddNoteSheet(payload);
                          },
                          onCopy: () {
                            Clipboard.setData(
                              ClipboardData(text: payload.selectedText),
                            );
                            dismiss();
                          },
                        );
                      },
                    ),
            ),
            if (audioState.status != AudioPlaybackStatus.idle)
              const MiniPlayerBar(),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar(ShelfdColors colors) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space12,
        vertical: AppTokens.space8,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.subtleBorder)),
      ),
      child: _isScannedPdf
          ? Row(
              children: [
                Icon(Icons.info_outline_rounded,
                    size: 16, color: colors.mutedInk),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Text(
                    'Scanned PDF — text search unavailable',
                    key: const Key('pdf_scanned_search_notice'),
                    style: AppTypography.bodySans(
                      fontSize: 13,
                      color: colors.mutedInk,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded,
                      size: 18, color: colors.mutedInk),
                  onPressed: () => setState(() => _searchVisible = false),
                ),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('pdf_search_input'),
                    controller: _searchController,
                    autofocus: true,
                    style: AppTypography.bodySans(
                      fontSize: 13,
                      color: colors.ink,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Search text in PDF...',
                      hintStyle: AppTypography.bodySans(
                        fontSize: 13,
                        color: colors.mutedInk,
                      ),
                      filled: true,
                      fillColor: colors.containerLow,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                        borderSide: BorderSide(color: colors.border),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppTokens.space12,
                        vertical: AppTokens.space8,
                      ),
                    ),
                    onChanged: (q) {
                      if (q.trim().isEmpty) {
                        _adapter.clearTextSearch();
                        setState(
                          () => _searchProgress = const PdfSearchProgress(),
                        );
                      } else {
                        _adapter.startTextSearch(q.trim(), (progress) {
                          if (mounted) {
                            setState(() => _searchProgress = progress);
                          }
                        });
                      }
                    },
                  ),
                ),
                const SizedBox(width: AppTokens.space8),
                Text(
                  _searchProgress.matchCount > 0
                      ? '${(_searchProgress.currentIndex ?? 0) + 1}/${_searchProgress.matchCount}'
                      : '0/0',
                  key: const Key('pdf_search_counter'),
                  style: AppTypography.mono(
                    fontSize: 11,
                    color: colors.mutedInk,
                  ),
                ),
                IconButton(
                  key: const Key('pdf_search_prev'),
                  tooltip: 'Previous match',
                  icon: Icon(Icons.keyboard_arrow_up_rounded,
                      color: colors.ink),
                  onPressed: _searchProgress.matchCount > 0
                      ? () => unawaited(_adapter.prevSearchMatch())
                      : null,
                ),
                IconButton(
                  key: const Key('pdf_search_next'),
                  tooltip: 'Next match',
                  icon: Icon(Icons.keyboard_arrow_down_rounded,
                      color: colors.ink),
                  onPressed: _searchProgress.matchCount > 0
                      ? () => unawaited(_adapter.nextSearchMatch())
                      : null,
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded,
                      size: 18, color: colors.mutedInk),
                  onPressed: () {
                    _searchController.clear();
                    _adapter.clearTextSearch();
                    setState(() {
                      _searchVisible = false;
                      _searchProgress = const PdfSearchProgress();
                    });
                  },
                ),
              ],
            ),
    );
  }
}
