import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import '../../../../data/models/book.dart';
import '../../../../data/models/chapter.dart';
import '../../../core/theme.dart';
import '../../../core/tokens.dart';
import '../../../core/typography.dart';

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

/// Resolves the last completed PDF chapter index for `Previously On` recap
/// given [currentPage] and [book.chapters]. Returns `null` when zero `'pdf'`
/// chapters exist on the book.
int? resolvePdfPreviouslyOnChapterIndex(Book book, int currentPage) {
  final pdfChapters = book.chapters
      .where((c) => c.sourceFormat == 'pdf')
      .toList()
    ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
  if (pdfChapters.isEmpty) {
    return null;
  }

  Chapter? lastCompleted;
  for (final ch in pdfChapters) {
    final start = ch.startPage;
    if (start != null && start < currentPage) {
      lastCompleted = ch;
    }
  }
  return lastCompleted?.chapterIndex ?? pdfChapters.first.chapterIndex;
}

class PdfOutlineDrawer extends StatefulWidget {
  final Book book;
  final List<PdfOutlineEntry> outline;
  final int currentPage;
  final int totalPages;
  final ValueChanged<int> onJumpToPage;
  final void Function(int chapterIndex, String ceilingLabel)? onOpenPreviouslyOn;

  const PdfOutlineDrawer({
    super.key,
    required this.book,
    required this.outline,
    required this.currentPage,
    required this.totalPages,
    required this.onJumpToPage,
    this.onOpenPreviouslyOn,
  });

  @override
  State<PdfOutlineDrawer> createState() => _PdfOutlineDrawerState();
}

class _PdfOutlineDrawerState extends State<PdfOutlineDrawer> {
  late final TextEditingController _pageController;

  @override
  void initState() {
    super.initState();
    _pageController = TextEditingController(text: '${widget.currentPage}');
  }

  @override
  void didUpdateWidget(covariant PdfOutlineDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentPage != widget.currentPage) {
      _pageController.text = '${widget.currentPage}';
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _submitPageJump() {
    final parsed = int.tryParse(_pageController.text.trim());
    if (parsed == null) return;
    final maxPage = widget.totalPages > 0 ? widget.totalPages : parsed;
    final clamped = parsed.clamp(1, maxPage);
    widget.onJumpToPage(clamped);
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final recapChapterIndex = resolvePdfPreviouslyOnChapterIndex(
      widget.book,
      widget.currentPage,
    );

    return Drawer(
      backgroundColor: colors.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.space16,
                AppTokens.space16,
                AppTokens.space16,
                AppTokens.space12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Contents & Navigation',
                    style: AppTypography.titleSerif(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: AppTokens.space4),
                  Text(
                    widget.book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodySans(
                      fontSize: 12,
                      color: colors.mutedInk,
                    ),
                  ),
                  const SizedBox(height: AppTokens.space12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('pdf_page_jump_input'),
                          controller: _pageController,
                          keyboardType: TextInputType.number,
                          style: AppTypography.mono(
                            fontSize: 13,
                            color: colors.ink,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: widget.totalPages > 0
                                ? 'Go to page (1–${widget.totalPages})'
                                : 'Go to page',
                            labelStyle: AppTypography.bodySans(
                              fontSize: 12,
                              color: colors.mutedInk,
                            ),
                            filled: true,
                            fillColor: colors.containerLow,
                            border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(AppTokens.radiusSm),
                              borderSide: BorderSide(color: colors.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(AppTokens.radiusSm),
                              borderSide: BorderSide(color: colors.border),
                            ),
                          ),
                          onSubmitted: (_) => _submitPageJump(),
                        ),
                      ),
                      const SizedBox(width: AppTokens.space8),
                      ElevatedButton(
                        key: const Key('pdf_page_jump_button'),
                        onPressed: _submitPageJump,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: colors.accentPrimary,
                          foregroundColor: colors.onAccent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppTokens.space12,
                            vertical: AppTokens.space12,
                          ),
                        ),
                        child: const Text('Go'),
                      ),
                    ],
                  ),
                  if (recapChapterIndex != null &&
                      widget.onOpenPreviouslyOn != null) ...[
                    const SizedBox(height: AppTokens.space12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: const Key('pdf_previously_on_button'),
                        onPressed: () {
                          Navigator.of(context).maybePop();
                          widget.onOpenPreviouslyOn!(
                            recapChapterIndex,
                            'Up to Page ${widget.currentPage}',
                          );
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colors.accentPrimary,
                          side: BorderSide(color: colors.border),
                        ),
                        icon: const Icon(Icons.auto_stories_outlined, size: 16),
                        label: const Text('Previously On'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, color: colors.subtleBorder),
            Expanded(
              child: widget.outline.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppTokens.space24),
                        child: Text(
                          'No embedded outline in this PDF.',
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySans(
                            fontSize: 13,
                            color: colors.mutedInk,
                          ),
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppTokens.space8,
                      ),
                      children: [
                        for (final entry in widget.outline)
                          ..._buildOutlineTiles(entry, 0, colors),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildOutlineTiles(
    PdfOutlineEntry entry,
    int depth,
    ShelfdColors colors,
  ) {
    final isCurrent =
        entry.pageNumber != null && entry.pageNumber == widget.currentPage;
    final tiles = <Widget>[
      ListTile(
        dense: true,
        contentPadding: EdgeInsets.only(
          left: AppTokens.space16 + (depth * 14.0),
          right: AppTokens.space16,
        ),
        title: Text(
          entry.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.bodySans(
            fontSize: 13,
            fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
            color: isCurrent ? colors.accentPrimary : colors.ink,
          ),
        ),
        trailing: entry.pageNumber != null
            ? Text(
                'p. ${entry.pageNumber}',
                style: AppTypography.mono(
                  fontSize: 11,
                  color: isCurrent ? colors.accentPrimary : colors.mutedInk,
                ),
              )
            : null,
        onTap: entry.pageNumber != null
            ? () {
                widget.onJumpToPage(entry.pageNumber!);
                Navigator.of(context).maybePop();
              }
            : null,
      ),
    ];

    for (final child in entry.children) {
      tiles.addAll(_buildOutlineTiles(child, depth + 1, colors));
    }
    return tiles;
  }
}
