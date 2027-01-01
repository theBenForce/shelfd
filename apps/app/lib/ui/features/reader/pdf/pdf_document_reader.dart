import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../data/http/media_auth.dart';
import '../../../../domain/annotations.dart';
import '../../../../domain/book.dart';
import '../../../../platform/pdf/pdf_viewport.dart';
import '../../../../state/book_detail_controller.dart';
import '../../../../state/reading_session.dart';
import '../../../../state/session_controller.dart';
import '../../../design/primitives.dart';
import '../../../design/theme.dart';
import '../../../design/tokens.dart';
import '../../../design/typography.dart';

class PdfDocumentReader extends ConsumerStatefulWidget {
  final ReadingSessionArgs sessionArgs;
  final ReadingSessionState session;
  final ReaderPreferences preferences;
  final Book book;
  final PdfSpreadMode spreadMode;
  final ValueChanged<List<PdfOutlineEntry>>? onOutlineLoaded;

  const PdfDocumentReader({
    super.key,
    required this.sessionArgs,
    required this.session,
    required this.preferences,
    required this.book,
    required this.spreadMode,
    this.onOutlineLoaded,
  });

  @override
  ConsumerState<PdfDocumentReader> createState() => PdfDocumentReaderState();
}

class PdfDocumentReaderState extends ConsumerState<PdfDocumentReader> {
  final PdfrxViewportAdapter _adapter = PdfrxViewportAdapter();
  final TextEditingController _pageController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  int _currentPage = 1;
  int _totalPages = 0;
  bool _showSearchBar = false;
  PdfSearchProgress _searchProgress = const PdfSearchProgress();

  @override
  void initState() {
    super.initState();
    _currentPage = widget.session.activePageNumber;
    _totalPages = widget.session.totalPages;
    _pageController.text = '$_currentPage';
  }

  @override
  void didUpdateWidget(covariant PdfDocumentReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session.totalPages > _totalPages) {
      _totalPages = widget.session.totalPages;
    }
  }

  @override
  void dispose() {
    _adapter.dispose();
    _pageController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> goToPage(int pageNumber) async {
    final max = _totalPages > 0 ? _totalPages : pageNumber;
    final clamped = pageNumber.clamp(1, max);
    _pageController.text = '$clamped';
    setState(() => _currentPage = clamped);
    await _adapter.goToPage(clamped);
    ref
        .read(readingSessionProvider(widget.sessionArgs).notifier)
        .reportPdfPage(clamped, _totalPages);
  }

  void _runSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _adapter.clearTextSearch();
      setState(() => _searchProgress = const PdfSearchProgress());
      return;
    }
    _adapter.startTextSearch(trimmed, (progress) {
      if (!mounted) return;
      setState(() => _searchProgress = progress);
    });
  }

  void _clearSearch() {
    _searchController.clear();
    _adapter.clearTextSearch();
    setState(() {
      _searchProgress = const PdfSearchProgress();
      _showSearchBar = false;
    });
  }

  Future<void> _saveHighlight(
    HighlightTone tone,
    PdfSelectionPayload payload,
    VoidCallback dismiss,
  ) async {
    dismiss();
    try {
      await ref
          .read(bookDetailControllerProvider(widget.book.id).notifier)
          .createHighlight(
            format: 'pdf',
            bookFileId: widget.session.pdfFileId,
            pageNumber: payload.pageNumber,
            selectedText: payload.selectedText,
            location: payload.location.toJsonString(),
            color: tone.name,
          );
      if (mounted) {
        showShelfdToast(
          context,
          'Saved ${tone.label.toLowerCase()} highlight on page ${payload.pageNumber}.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  void _showHighlightDialog(Highlight h) {
    final c = context.colors;
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Row(
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: resolveHighlightColor(h.tone, isDark: c.isDark),
                shape: BoxShape.circle,
                border: Border.all(color: c.border),
              ),
            ),
            const SizedBox(width: AppTokens.space2),
            Text(
              h.pageNumber != null ? 'Page ${h.pageNumber}' : 'PDF Highlight',
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '"${h.selectedText}"',
              style: ShelfdTypography.serif(16, color: c.ink, height: 1.45),
            ),
            if (h.note != null && h.note!.trim().isNotEmpty) ...[
              const SizedBox(height: AppTokens.space3),
              Text(h.note!, style: ShelfdTypography.sans(13, color: c.mutedInk)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Close'),
          ),
          ShelfdDangerButton(
            label: 'Delete',
            icon: Icons.delete_outline_rounded,
            onPressed: () async {
              Navigator.of(dialogCtx).pop();
              try {
                await ref
                    .read(bookDetailControllerProvider(widget.book.id).notifier)
                    .deleteHighlight(h.id);
                if (mounted) showShelfdToast(context, 'Highlight deleted.');
              } catch (e) {
                if (mounted) {
                  showShelfdToast(
                    context,
                    e.toString(),
                    kind: ShelfdBannerKind.error,
                  );
                }
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionMenu(
    BuildContext menuContext,
    TextSelectionToolbarAnchors anchors,
    PdfSelectionPayload payload,
    VoidCallback dismiss,
  ) {
    final c = menuContext.colors;
    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      children: [
        for (final tone in HighlightTone.values)
          TextButton.icon(
            onPressed: () => _saveHighlight(tone, payload, dismiss),
            icon: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: resolveHighlightColor(tone, isDark: c.isDark),
                shape: BoxShape.circle,
                border: Border.all(color: c.border),
              ),
            ),
            label: Text(
              tone.label,
              style: ShelfdTypography.sans(13, color: c.ink),
            ),
          ),
        TextButton(
          onPressed: () {
            unawaited(Clipboard.setData(ClipboardData(text: payload.selectedText)));
            dismiss();
          },
          child: Text('Copy', style: ShelfdTypography.sans(13, color: c.ink)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final readerApi = ref.watch(readerApiProvider);
    final streamUrl = readerApi.buildAudioStreamUrl(
      widget.book.id,
      fileId: widget.session.pdfFileId,
    );
    final headers = buildOriginScopedHeaders(
      serverBaseUrl: readerApi.baseUrl,
      targetUrl: streamUrl,
      token: readerApi.token,
    );
    final colorFilter = switch (widget.preferences.pdfColorMode) {
      PdfColorMode.dark => kPdfDarkOledColorFilter,
      PdfColorMode.sepia => ColorFilter.mode(
          ShelfdColors.sepia.background,
          BlendMode.multiply,
        ),
      PdfColorMode.original => null,
    };

    final matchLabel = _searchProgress.isSearching
        ? '...'
        : (_searchProgress.matchCount > 0
            ? '${(_searchProgress.currentIndex ?? 0) + 1}/${_searchProgress.matchCount}'
            : '0');

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.space3,
            vertical: AppTokens.space1,
          ),
          decoration: BoxDecoration(
            color: c.containerLow,
            border: Border(bottom: BorderSide(color: c.subtleBorder)),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Previous PDF page',
                onPressed:
                    _currentPage > 1 ? () => goToPage(_currentPage - 1) : null,
                icon: Icon(Icons.chevron_left_rounded, color: c.secondaryInk),
                visualDensity: VisualDensity.compact,
              ),
              SizedBox(
                width: 52,
                child: TextField(
                  controller: _pageController,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  style: ShelfdTypography.mono(12, color: c.ink),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: AppTokens.space2,
                      vertical: AppTokens.space1,
                    ),
                  ),
                  onSubmitted: (value) {
                    final parsed = int.tryParse(value.trim());
                    if (parsed != null) unawaited(goToPage(parsed));
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppTokens.space2),
                child: Text(
                  _totalPages > 0 ? '/ $_totalPages' : '',
                  style: ShelfdTypography.mono(12, color: c.mutedInk),
                ),
              ),
              IconButton(
                tooltip: 'Next PDF page',
                onPressed: (_totalPages == 0 || _currentPage < _totalPages)
                    ? () => goToPage(_currentPage + 1)
                    : null,
                icon: Icon(Icons.chevron_right_rounded, color: c.secondaryInk),
                visualDensity: VisualDensity.compact,
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Zoom out',
                onPressed: () => _adapter.zoomOut(),
                icon: Icon(Icons.zoom_out_rounded, color: c.secondaryInk),
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                tooltip: 'Zoom in',
                onPressed: () => _adapter.zoomIn(),
                icon: Icon(Icons.zoom_in_rounded, color: c.secondaryInk),
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                tooltip: 'Search PDF',
                onPressed: () => setState(() => _showSearchBar = !_showSearchBar),
                icon: Icon(
                  Icons.search_rounded,
                  color: _showSearchBar ? c.accentPrimary : c.secondaryInk,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        if (_showSearchBar)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space3,
              vertical: AppTokens.space2,
            ),
            decoration: BoxDecoration(
              color: c.surface,
              border: Border(bottom: BorderSide(color: c.subtleBorder)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    autofocus: true,
                    style: ShelfdTypography.sans(14, color: c.ink),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'Find in PDF...',
                    ),
                    onSubmitted: _runSearch,
                  ),
                ),
                const SizedBox(width: AppTokens.space2),
                Text(
                  matchLabel,
                  style: ShelfdTypography.mono(11, color: c.mutedInk),
                ),
                IconButton(
                  tooltip: 'Previous match',
                  onPressed: _searchProgress.matchCount > 0
                      ? () => _adapter.prevSearchMatch()
                      : null,
                  icon: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    color: c.secondaryInk,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: 'Next match',
                  onPressed: _searchProgress.matchCount > 0
                      ? () => _adapter.nextSearchMatch()
                      : null,
                  icon: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: c.secondaryInk,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: 'Clear search',
                  onPressed: _clearSearch,
                  icon: Icon(Icons.close_rounded, color: c.mutedInk),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        Expanded(
          child: ColoredBox(
            color: c.background,
            child: _adapter.buildViewer(
              context: context,
              uri: Uri.parse(streamUrl),
              headers: headers,
              initialPageNumber: widget.session.activePageNumber,
              spreadMode: widget.spreadMode,
              pageImageColorFilter: colorFilter,
              highlights: widget.book.highlights,
              bookFileId: widget.session.pdfFileId,
              resolveHighlightColor: (tone) =>
                  resolveHighlightColor(tone, isDark: c.isDark),
              thumbBackgroundColor: c.surface,
              thumbBorderColor: c.border,
              thumbTextStyle: ShelfdTypography.mono(11, color: c.ink),
              onPageChanged: (page) {
                if (!mounted) return;
                setState(() {
                  _currentPage = page;
                  _pageController.text = '$page';
                });
                ref
                    .read(readingSessionProvider(widget.sessionArgs).notifier)
                    .reportPdfPage(page, _totalPages);
              },
              onDocumentReady: (totalPages, outline) {
                if (!mounted) return;
                setState(() => _totalPages = totalPages);
                widget.onOutlineLoaded?.call(outline);
                if (totalPages != widget.session.totalPages) {
                  ref
                      .read(readingSessionProvider(widget.sessionArgs).notifier)
                      .reportPdfPage(_currentPage, totalPages);
                }
              },
              onHighlightTap: _showHighlightDialog,
              selectionMenuBuilder: _buildSelectionMenu,
            ),
          ),
        ),
      ],
    );
  }
}
