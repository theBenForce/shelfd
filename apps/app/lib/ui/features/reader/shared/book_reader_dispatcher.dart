import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../data/models/audiobook.dart';
import '../../../../data/models/book.dart';
import '../../../core/theme.dart';
import '../../../core/tokens.dart';
import '../../../core/typography.dart';
import '../../../state/providers.dart';
import '../pdf/pdf_reader_view.dart';
import '../reader_view.dart';

/// Unified reader entry point that inspects hydrated `Book` files/capabilities
/// and mounts either `PdfReaderView` or `ReaderView` (EPUB), showing an
/// `EPUB | PDF` format switcher whenever both formats are present.
class BookReaderDispatcher extends ConsumerStatefulWidget {
  final String bookId;
  final dynamic chapterIdentifier;
  final String? format; // 'pdf' | 'epub' | null
  final String? fileId;
  final int? page;
  final int? chapter;
  final PdfViewportAdapter? pdfViewportAdapter;

  const BookReaderDispatcher({
    super.key,
    required this.bookId,
    this.chapterIdentifier,
    this.format,
    this.fileId,
    this.page,
    this.chapter,
    this.pdfViewportAdapter,
  });

  @override
  ConsumerState<BookReaderDispatcher> createState() =>
      _BookReaderDispatcherState();
}

class _BookReaderDispatcherState extends ConsumerState<BookReaderDispatcher> {
  String? _selectedFormat;
  bool _requestedLoad = false;

  @override
  void initState() {
    super.initState();
    _selectedFormat = widget.format?.trim().toLowerCase();
    Future.microtask(_ensureBookLoaded);
  }

  @override
  void didUpdateWidget(covariant BookReaderDispatcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.format != widget.format) {
      _selectedFormat = widget.format?.trim().toLowerCase();
    }
    if (oldWidget.bookId != widget.bookId) {
      _requestedLoad = false;
      Future.microtask(_ensureBookLoaded);
    }
  }

  void _ensureBookLoaded() {
    if (!mounted || _requestedLoad) return;
    _requestedLoad = true;
    final detailState = ref.read(bookDetailProvider(widget.bookId));
    if (detailState.book == null || detailState.book!.files.isEmpty) {
      ref.read(bookDetailProvider(widget.bookId).notifier).loadBook();
    }
  }

  String _resolveFormat(Book book) {
    final requested = _selectedFormat;
    if (requested == 'pdf' && book.hasPdf) {
      return 'pdf';
    }
    if (requested == 'epub' && book.hasReadableEpub) {
      return 'epub';
    }
    if (book.isStandalonePdf || (!book.hasReadableEpub && book.hasPdf)) {
      return 'pdf';
    }
    return 'epub';
  }

  BookFile? _resolvePdfFile(Book book) {
    if (widget.fileId != null && widget.fileId!.isNotEmpty) {
      for (final f in book.files) {
        if (f.id == widget.fileId && f.format == 'pdf') {
          return f;
        }
      }
    }
    return book.primaryPdfFile;
  }

  Widget _buildFormatSwitcher(BuildContext context, String activeFormat) {
    final colors = ShelfdColors.of(context);
    return Container(
      key: const Key('reader_format_switcher'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SwitcherChip(
            label: 'EPUB',
            selected: activeFormat == 'epub',
            onTap: () {
              if (activeFormat == 'epub') return;
              setState(() => _selectedFormat = 'epub');
            },
          ),
          _SwitcherChip(
            label: 'PDF',
            selected: activeFormat == 'pdf',
            onTap: () {
              if (activeFormat == 'pdf') return;
              setState(() => _selectedFormat = 'pdf');
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final detailState = ref.watch(bookDetailProvider(widget.bookId));
    final book = detailState.book;

    // Await hydration on direct loads before deciding between EPUB and PDF.
    if (book == null) {
      if (detailState.error != null) {
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            backgroundColor: colors.surface,
            foregroundColor: colors.ink,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => context.go('/books/${widget.bookId}'),
            ),
          ),
          body: Center(
            child: Text(
              'Failed to load book: ${detailState.error}',
              style: AppTypography.bodySans(fontSize: 14, color: colors.errorText),
            ),
          ),
        );
      }
      return Scaffold(
        backgroundColor: colors.background,
        body: Center(
          child: CircularProgressIndicator(color: colors.accentPrimary),
        ),
      );
    }

    final activeFormat = _resolveFormat(book);
    final showSwitcher = book.hasReadableEpub && book.hasPdf;

    if (activeFormat == 'pdf') {
      return PdfReaderView(
        key: ValueKey('pdf_${book.id}_${widget.fileId ?? 'primary'}'),
        book: book,
        pdfFile: _resolvePdfFile(book),
        initialPage: widget.page,
        formatSwitcher: showSwitcher
            ? _buildFormatSwitcher(context, 'pdf')
            : null,
        viewportAdapter: widget.pdfViewportAdapter,
      );
    }

    return Stack(
      children: [
        ReaderView(
          key: ValueKey('epub_${book.id}'),
          bookId: widget.bookId,
          chapterIdentifier: widget.chapterIdentifier,
          chapterIndex: widget.chapter,
        ),
        if (showSwitcher)
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            right: 56,
            child: Material(
              type: MaterialType.transparency,
              child: _buildFormatSwitcher(context, 'epub'),
            ),
          ),
      ],
    );
  }
}

class _SwitcherChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SwitcherChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(AppTokens.radiusSm - 2),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? colors.accentPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTokens.radiusSm - 2),
        ),
        child: Text(
          label,
          style: AppTypography.mono(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: selected ? colors.onAccent : colors.secondaryInk,
          ),
        ),
      ),
    );
  }
}
