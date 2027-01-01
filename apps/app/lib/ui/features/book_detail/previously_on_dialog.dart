import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/book.dart';
import '../../../domain/discovery.dart';
import '../../../state/book_detail_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class _ChapterOption {
  final int index;
  final String label;

  const _ChapterOption({required this.index, required this.label});
}

/// Dialog presenting a spoiler-bounded "Previously On..." recap up to progress.
class PreviouslyOnDialog extends ConsumerStatefulWidget {
  final String bookId;
  final String bookTitle;
  final List<_ChapterOption> _options;
  final int initialChapter;

  PreviouslyOnDialog({
    super.key,
    required this.bookId,
    this.bookTitle = '',
    List<({int chapterIndex, String title})> chapters = const [],
    double readingProgress = 0.0,
    int? currentChapterIndex,
  })  : _options = _buildOptions(chapters, readingProgress, currentChapterIndex),
        initialChapter = _resolveInitialChapter(
          _buildOptions(chapters, readingProgress, currentChapterIndex),
          currentChapterIndex,
        );

  static Future<void> show(BuildContext context, Book book) {
    final rawChapters = book.spine.isNotEmpty
        ? book.spine
            .map((s) => (chapterIndex: s.chapterIndex, title: s.title))
            .toList()
        : book.chapters
            .map((c) => (chapterIndex: c.chapterIndex, title: c.title))
            .toList();
    final progressChapter = book.progressForFormat('epub')?.chapterIndex ??
        book.progressForFormat('pdf')?.chapterIndex;
    return showDialog<void>(
      context: context,
      builder: (_) => PreviouslyOnDialog(
        bookId: book.id,
        bookTitle: book.title,
        chapters: rawChapters,
        readingProgress: book.readingProgress,
        currentChapterIndex: progressChapter,
      ),
    );
  }

  static List<_ChapterOption> _buildOptions(
    List<({int chapterIndex, String title})> chapters,
    double readingProgress,
    int? currentChapterIndex,
  ) {
    if (chapters.isEmpty) {
      final fallback = (currentChapterIndex != null && currentChapterIndex > 0)
          ? currentChapterIndex
          : 1;
      return [
        for (var i = 1; i <= fallback; i++)
          _ChapterOption(index: i, label: 'Chapter $i'),
      ];
    }
    final sorted = [...chapters]
      ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
    final seen = <int>{};
    final unique = <({int chapterIndex, String title})>[];
    for (final ch in sorted) {
      if (ch.chapterIndex > 0 && seen.add(ch.chapterIndex)) {
        unique.add(ch);
      }
    }
    if (unique.isEmpty) {
      return const [_ChapterOption(index: 1, label: 'Chapter 1')];
    }
    int maxIndex;
    if (currentChapterIndex != null && currentChapterIndex > 0) {
      maxIndex = currentChapterIndex;
    } else if (readingProgress > 0.0) {
      final estimatedPos =
          (readingProgress.clamp(0.0, 1.0) * unique.length).ceil();
      final pos = estimatedPos.clamp(1, unique.length);
      maxIndex = unique[pos - 1].chapterIndex;
    } else {
      maxIndex = unique.first.chapterIndex;
    }
    final filtered =
        unique.where((ch) => ch.chapterIndex <= maxIndex).toList();
    final effective = filtered.isEmpty ? [unique.first] : filtered;
    return [
      for (final ch in effective)
        _ChapterOption(
          index: ch.chapterIndex,
          label: ch.title.trim().isNotEmpty
              ? 'Ch. ${ch.chapterIndex} · ${ch.title.trim()}'
              : 'Chapter ${ch.chapterIndex}',
        ),
    ];
  }

  static int _resolveInitialChapter(
    List<_ChapterOption> options,
    int? currentChapterIndex,
  ) {
    if (currentChapterIndex != null &&
        options.any((o) => o.index == currentChapterIndex)) {
      return currentChapterIndex;
    }
    return options.last.index;
  }

  @override
  ConsumerState<PreviouslyOnDialog> createState() => _PreviouslyOnDialogState();
}

class _PreviouslyOnDialogState extends ConsumerState<PreviouslyOnDialog> {
  late int _selectedChapter;
  bool _isRefreshing = false;
  final Map<int, BookRecap> _forcedRecaps = {};
  String? _refreshError;

  @override
  void initState() {
    super.initState();
    _selectedChapter = widget.initialChapter;
  }

  Future<void> _forceRefresh() async {
    setState(() {
      _isRefreshing = true;
      _refreshError = null;
    });
    try {
      final fresh = await ref.read(searchApiProvider).generateRecap(
            widget.bookId,
            chapterIndex: _selectedChapter,
            paragraphOffset: 0,
            forceRefresh: true,
          );
      if (!mounted) return;
      setState(() {
        _forcedRecaps[_selectedChapter] = fresh;
        _isRefreshing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _refreshError = e.toString();
        _isRefreshing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final args = (
      bookId: widget.bookId,
      chapterIndex: _selectedChapter,
      paragraphOffset: 0,
    );
    final recapAsync = ref.watch(bookRecapProvider(args));
    final forced = _forcedRecaps[_selectedChapter];

    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Previously On...',
                          style: ShelfdTypography.serif(22, color: c.ink),
                        ),
                        if (widget.bookTitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.bookTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ShelfdTypography.sans(
                              13,
                              color: c.mutedInk,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: c.secondaryInk),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space4),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: _selectedChapter,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Spoiler-free up to',
                      ),
                      items: [
                        for (final opt in widget._options)
                          DropdownMenuItem<int>(
                            value: opt.index,
                            child: Text(
                              opt.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        if (val == null || val == _selectedChapter) return;
                        setState(() {
                          _selectedChapter = val;
                          _refreshError = null;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: AppTokens.space2),
                  IconButton(
                    tooltip: 'Refresh recap',
                    onPressed: _isRefreshing ? null : _forceRefresh,
                    style: IconButton.styleFrom(
                      backgroundColor: c.containerLow,
                      side: BorderSide(color: c.border),
                      minimumSize: const Size(
                        AppTokens.minTouchTarget,
                        AppTokens.minTouchTarget,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                      ),
                    ),
                    icon: _isRefreshing
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.accentPrimary,
                            ),
                          )
                        : Icon(Icons.refresh_rounded, color: c.secondaryInk),
                  ),
                ],
              ),
              if (_refreshError != null) ...[
                const SizedBox(height: AppTokens.space3),
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _refreshError!,
                  onDismiss: () => setState(() => _refreshError = null),
                ),
              ],
              const SizedBox(height: AppTokens.space4),
              Divider(color: c.subtleBorder, height: 1),
              const SizedBox(height: AppTokens.space4),
              Expanded(
                child: forced != null
                    ? _RecapBody(recap: forced)
                    : recapAsync.when(
                        data: (recap) => _RecapBody(recap: recap),
                        loading: () => Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(color: c.accentPrimary),
                              const SizedBox(height: AppTokens.space3),
                              Text(
                                'Generating spoiler-safe recap...',
                                style: ShelfdTypography.sans(
                                  13,
                                  color: c.mutedInk,
                                ),
                              ),
                            ],
                          ),
                        ),
                        error: (err, _) => ShelfdEmptyState(
                          icon: Icons.error_outline_rounded,
                          title: 'Could not load recap',
                          message: err.toString(),
                          action: ShelfdSecondaryButton(
                            label: 'Retry',
                            icon: Icons.refresh_rounded,
                            onPressed: () =>
                                ref.invalidate(bookRecapProvider(args)),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecapBody extends StatelessWidget {
  final BookRecap recap;

  const _RecapBody({required this.recap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              StatusBadge(
                label: 'UP TO CH. ${recap.chapterIndex}',
                kind: ShelfdBannerKind.info,
              ),
              if (recap.chaptersIncluded > 0)
                StatusBadge(
                  label: '${recap.chaptersIncluded} CHAPTERS INCLUDED',
                  kind: ShelfdBannerKind.info,
                ),
              StatusBadge(
                label: recap.cached ? 'CACHED' : 'FRESH',
                kind: recap.cached
                    ? ShelfdBannerKind.info
                    : ShelfdBannerKind.success,
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space4),
          if (recap.recap.trim().isEmpty)
            Text(
              'No recap details available for this point in the book.',
              style: ShelfdTypography.sans(14, color: c.mutedInk),
            )
          else
            MarkdownBody(
              data: recap.recap,
              selectable: true,
              styleSheet: MarkdownStyleSheet(
                h1: ShelfdTypography.serif(20, color: c.ink),
                h2: ShelfdTypography.serif(18, color: c.ink),
                h3: ShelfdTypography.serif(16, color: c.accentPrimary),
                p: ShelfdTypography.sans(14, color: c.ink, height: 1.55),
                listBullet: ShelfdTypography.sans(14, color: c.accentPrimary),
                strong: ShelfdTypography.sans(
                  14,
                  color: c.ink,
                  weight: FontWeight.w600,
                ),
                blockquote: ShelfdTypography.sans(13, color: c.secondaryInk),
                blockquoteDecoration: BoxDecoration(
                  color: c.containerLow,
                  border: Border(
                    left: BorderSide(color: c.accentPrimary, width: 3),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
