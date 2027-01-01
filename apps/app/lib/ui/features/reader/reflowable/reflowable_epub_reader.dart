import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../domain/annotations.dart';
import '../../../../domain/book.dart';
import '../../../../domain/playback.dart';
import '../../../../domain/reader.dart';
import '../../../../state/book_detail_controller.dart';
import '../../../../state/playback_controller.dart';
import '../../../../state/reading_session.dart';
import '../../../../state/session_controller.dart';
import '../../../design/primitives.dart';
import '../../../design/theme.dart';
import '../../../design/tokens.dart';
import '../../../design/typography.dart';
import 'markdown_ast.dart';

class ReflowableEpubReader extends ConsumerStatefulWidget {
  final ReadingSessionArgs sessionArgs;
  final ReadingSessionState session;
  final ReaderPreferences preferences;
  final Book book;

  const ReflowableEpubReader({
    super.key,
    required this.sessionArgs,
    required this.session,
    required this.preferences,
    required this.book,
  });

  @override
  ConsumerState<ReflowableEpubReader> createState() =>
      _ReflowableEpubReaderState();
}

class _ReflowableEpubReaderState extends ConsumerState<ReflowableEpubReader> {
  final ScrollController _scrollController = ScrollController();
  String _pendingSelection = '';
  int? _lastChapterIndex;
  String? _cachedContent;
  ChapterDocument _doc = const ChapterDocument(blocks: [], plainText: '');
  int? _preferredReadalongBlock;
  int _preferredReadalongOffset = 0;

  @override
  void initState() {
    super.initState();
    _syncDocument();
  }

  @override
  void didUpdateWidget(covariant ReflowableEpubReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.activeChapterIndex !=
        widget.session.activeChapterIndex) {
      _preferredReadalongBlock = null;
      _preferredReadalongOffset = 0;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
    _syncDocument();
  }

  void _syncDocument() {
    final chapter = widget.session.activeChapter;
    final content = chapter?.content ?? '';
    if (_lastChapterIndex != widget.session.activeChapterIndex ||
        _cachedContent != content) {
      _lastChapterIndex = widget.session.activeChapterIndex;
      _cachedContent = content;
      _doc = parseChapterMarkdown(content);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  TextStyle _bodyStyle(ShelfdColors c, ReaderPreferences prefs) {
    return prefs.fontFamily == ReaderFontFamily.serif
        ? ShelfdTypography.serif(
            prefs.fontSize,
            weight: FontWeight.w400,
            color: c.ink,
            height: prefs.lineHeight,
          )
        : ShelfdTypography.sans(
            prefs.fontSize,
            weight: FontWeight.w400,
            color: c.ink,
            height: prefs.lineHeight,
          );
  }

  Future<void> _createHighlightFromSelection(
    HighlightTone tone,
    VoidCallback hideToolbar,
  ) async {
    final text = _pendingSelection.trim();
    hideToolbar();
    if (text.isEmpty) return;
    final chapter = widget.session.activeChapter;
    int? startParagraph;
    int? endParagraph;
    int? startOffset;
    int? endOffset;

    final docMatch = findReadalongMatchInBlock(_doc.plainText, text);
    if (docMatch != null) {
      ChapterBlock? firstBlock;
      ChapterBlock? lastBlock;
      for (final b in _doc.blocks) {
        final overlaps = docMatch.endOffset > b.globalStartOffset &&
            docMatch.startOffset < b.globalEndOffset;
        if (!overlaps) continue;
        firstBlock ??= b;
        lastBlock = b;
      }
      if (firstBlock != null && lastBlock != null && firstBlock.index == lastBlock.index) {
        startParagraph = firstBlock.index;
        endParagraph = firstBlock.index;
        startOffset = (docMatch.startOffset - firstBlock.globalStartOffset)
            .clamp(0, firstBlock.text.length);
        endOffset = (docMatch.endOffset - firstBlock.globalStartOffset)
            .clamp(0, firstBlock.text.length);
      } else if (firstBlock != null && lastBlock != null) {
        startParagraph = firstBlock.index;
        endParagraph = lastBlock.index;
        startOffset = docMatch.startOffset;
        endOffset = docMatch.endOffset;
      }
    }

    try {
      await ref
          .read(bookDetailControllerProvider(widget.book.id).notifier)
          .createHighlight(
            chapterId: chapter?.id,
            format: 'epub',
            selectedText: text,
            color: tone.name,
            startOffset: startOffset,
            endOffset: endOffset,
            startParagraph: startParagraph,
            endParagraph: endParagraph,
          );
      if (mounted) {
        showShelfdToast(
          context,
          'Saved ${tone.label.toLowerCase()} highlight.',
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
            Text('${h.tone.label} Highlight'),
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
    SelectableRegionState regionState,
  ) {
    final c = menuContext.colors;
    final anchors = regionState.contextMenuAnchors;
    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      children: [
        for (final tone in HighlightTone.values)
          TextButton.icon(
            onPressed: () =>
                _createHighlightFromSelection(tone, regionState.hideToolbar),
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
        for (final item in regionState.contextMenuButtonItems)
          TextSelectionToolbarTextButton(
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.space3),
            onPressed: item.onPressed,
            child: Text(
              AdaptiveTextSelectionToolbar.getButtonLabel(menuContext, item),
            ),
          ),
      ],
    );
  }

  ActiveReadalongBlockMatch? _resolveActiveMatch(
    Duration pos,
    PlaybackSessionState playback,
  ) {
    if (playback.book?.id != widget.book.id ||
        playback.mode != AudioPlaybackMode.readalong) {
      return null;
    }
    final manifest =
        widget.session.readalongManifest ?? playback.readalongManifest;
    if (manifest == null) return null;
    final seg = manifest.segmentAt(pos.inMilliseconds / 1000.0);
    if (seg == null) return null;
    if (seg.chapterIndex > 0 &&
        seg.chapterIndex != widget.session.activeChapterIndex) {
      return null;
    }
    final match = resolveActiveReadalongInDocument(
      _doc,
      seg,
      preferredBlockIndex: _preferredReadalongBlock,
      preferredCharOffset: _preferredReadalongOffset,
    );
    if (match != null) {
      _preferredReadalongBlock = match.blockIndex;
      _preferredReadalongOffset = match.match.startOffset;
    }
    return match;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = widget.session;
    final sessionNotifier =
        ref.read(readingSessionProvider(widget.sessionArgs).notifier);
    final playback = ref.watch(playbackControllerProvider);
    final clock = ref.watch(playbackClockProvider);

    if (session.isLoadingChapter && session.activeChapter == null) {
      return Center(child: CircularProgressIndicator(color: c.accentPrimary));
    }
    if (session.chapterError != null && session.activeChapter == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.space6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: session.chapterError!,
                ),
                const SizedBox(height: AppTokens.space4),
                ShelfdPrimaryButton(
                  label: 'Retry Chapter',
                  icon: Icons.refresh_rounded,
                  onPressed: () =>
                      sessionNotifier.goToChapter(session.activeChapterIndex),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final chapter = session.activeChapter;
    final chapterTitle = (chapter?.title.trim().isNotEmpty ?? false)
        ? chapter!.title.trim()
        : 'Chapter ${session.activeChapterIndex}';
    final chapterHighlights = widget.book.highlights.where((h) {
      if (h.isPdf) return false;
      if (chapter != null && h.chapterId != null && h.chapterId!.isNotEmpty) {
        return h.chapterId == chapter.id;
      }
      return h.chapterId == null || h.chapterId!.isEmpty;
    }).toList();

    final spine = widget.book.spine;
    final currentPos = spine.indexWhere(
      (s) => s.chapterIndex == session.activeChapterIndex,
    );
    final prevChapterIndex = currentPos > 0
        ? spine[currentPos - 1].chapterIndex
        : (session.activeChapterIndex > 1
            ? session.activeChapterIndex - 1
            : null);
    final nextChapterIndex = (currentPos >= 0 && currentPos + 1 < spine.length)
        ? spine[currentPos + 1].chapterIndex
        : (spine.isEmpty ? session.activeChapterIndex + 1 : null);

    final firstIsDupTitle = _doc.blocks.isNotEmpty &&
        _doc.blocks.first.kind == ChapterBlockKind.heading &&
        _doc.blocks.first.text.trim().toLowerCase() ==
            chapterTitle.toLowerCase();
    final bodyStyle = _bodyStyle(c, widget.preferences);

    return ColoredBox(
      color: c.background,
      child: SelectionArea(
        onSelectionChanged: (content) {
          _pendingSelection = content?.plainText ?? '';
        },
        contextMenuBuilder: _buildSelectionMenu,
        child: ValueListenableBuilder<Duration>(
          valueListenable: clock,
          builder: (context, pos, _) {
            final activeMatch = _resolveActiveMatch(pos, playback);
            return SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.space5,
                vertical: AppTokens.space8,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppTokens.maxReadingWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          chapterTitle,
                          style: ShelfdTypography.serif(
                            widget.preferences.fontSize + 10,
                            color: c.ink,
                            height: 1.2,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppTokens.space6),
                      if (session.isLoadingChapter)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppTokens.space8,
                          ),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: c.accentPrimary,
                            ),
                          ),
                        )
                      else if (_doc.blocks.isEmpty)
                        Text(
                          'No readable text in this chapter.',
                          style: ShelfdTypography.sans(14, color: c.mutedInk),
                        )
                      else
                        for (final block in _doc.blocks)
                          if (!(firstIsDupTitle && block.index == 0))
                            _ChapterBlockView(
                              key: ValueKey(
                                'ch-${session.activeChapterIndex}-b-${block.index}',
                              ),
                              block: block,
                              bodyStyle: bodyStyle,
                              highlights: resolveBlockHighlightSpans(
                                block,
                                chapterHighlights,
                              ),
                              activeReadalong:
                                  activeMatch?.blockIndex == block.index
                                      ? activeMatch!.match
                                      : null,
                              onHighlightTap: _showHighlightDialog,
                            ),
                      const SizedBox(height: AppTokens.space8),
                      Divider(color: c.subtleBorder, height: 1),
                      const SizedBox(height: AppTokens.space5),
                      Row(
                        children: [
                          if (prevChapterIndex != null)
                            ShelfdSecondaryButton(
                              label: 'Previous Chapter',
                              icon: Icons.arrow_back_rounded,
                              onPressed: () =>
                                  sessionNotifier.goToChapter(prevChapterIndex),
                            ),
                          const Spacer(),
                          if (nextChapterIndex != null)
                            ShelfdPrimaryButton(
                              label: 'Next Chapter',
                              icon: Icons.arrow_forward_rounded,
                              onPressed: () =>
                                  sessionNotifier.goToChapter(nextChapterIndex),
                            ),
                        ],
                      ),
                      const SizedBox(height: AppTokens.space6),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ChapterBlockView extends StatefulWidget {
  final ChapterBlock block;
  final TextStyle bodyStyle;
  final List<HighlightSpanRange> highlights;
  final ReadalongBlockMatch? activeReadalong;
  final ValueChanged<Highlight> onHighlightTap;

  const _ChapterBlockView({
    super.key,
    required this.block,
    required this.bodyStyle,
    required this.highlights,
    required this.activeReadalong,
    required this.onHighlightTap,
  });

  @override
  State<_ChapterBlockView> createState() => _ChapterBlockViewState();
}

class _ChapterBlockViewState extends State<_ChapterBlockView> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  TextSpan _buildSpan(ShelfdColors c, TextStyle baseStyle) {
    _disposeRecognizers();
    final text = widget.block.text;
    final highlights = widget.highlights;
    final active = widget.activeReadalong;

    if (highlights.isEmpty && active == null) {
      return TextSpan(text: text, style: baseStyle);
    }

    final points = <int>{0, text.length};
    for (final h in highlights) {
      points.add(h.startOffset.clamp(0, text.length));
      points.add(h.endOffset.clamp(0, text.length));
    }
    if (active != null) {
      points.add(active.startOffset.clamp(0, text.length));
      points.add(active.endOffset.clamp(0, text.length));
    }
    final sorted = points.toList()..sort();
    final children = <TextSpan>[];

    for (var i = 0; i < sorted.length - 1; i++) {
      final start = sorted[i];
      final end = sorted[i + 1];
      if (end <= start) continue;

      Highlight? coveringHighlight;
      for (final h in highlights) {
        if (h.startOffset <= start && h.endOffset >= end) {
          coveringHighlight = h.highlight;
          break;
        }
      }
      final isActiveReadalong = active != null &&
          active.startOffset <= start &&
          active.endOffset >= end;

      Color? bg;
      if (isActiveReadalong) {
        bg = c.accentPrimary.withValues(alpha: c.isDark ? 0.30 : 0.18);
      } else if (coveringHighlight != null) {
        bg = resolveHighlightColor(coveringHighlight.tone, isDark: c.isDark);
      }

      TapGestureRecognizer? recognizer;
      if (coveringHighlight != null) {
        final target = coveringHighlight;
        recognizer = TapGestureRecognizer()
          ..onTap = () => widget.onHighlightTap(target);
        _recognizers.add(recognizer);
      }

      children.add(
        TextSpan(
          text: text.substring(start, end),
          recognizer: recognizer,
          style: baseStyle.copyWith(
            backgroundColor: bg,
            decoration: isActiveReadalong ? TextDecoration.underline : null,
            decorationColor: isActiveReadalong ? c.accentPrimary : null,
          ),
        ),
      );
    }

    return TextSpan(children: children);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = widget.block;
    final baseSize = widget.bodyStyle.fontSize ?? 18;

    return switch (b.kind) {
      ChapterBlockKind.heading => Padding(
          padding: const EdgeInsets.only(
            top: AppTokens.space5,
            bottom: AppTokens.space3,
          ),
          child: Semantics(
            header: true,
            child: Text.rich(
              _buildSpan(
                c,
                ShelfdTypography.serif(
                  (baseSize + (b.headingLevel <= 2 ? 4 : 2)),
                  color: c.ink,
                  height: 1.3,
                ),
              ),
            ),
          ),
        ),
      ChapterBlockKind.blockquote => Container(
          margin: const EdgeInsets.only(bottom: AppTokens.space4),
          padding: const EdgeInsets.fromLTRB(
            AppTokens.space4,
            AppTokens.space2,
            AppTokens.space2,
            AppTokens.space2,
          ),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: c.accentPrimary, width: 3)),
            color: c.containerLow.withValues(alpha: 0.6),
          ),
          child: Text.rich(
            _buildSpan(
              c,
              widget.bodyStyle.copyWith(
                color: c.secondaryInk,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ),
      ChapterBlockKind.listItem => Padding(
          padding: const EdgeInsets.only(
            left: AppTokens.space4,
            bottom: AppTokens.space2,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: AppTokens.space5,
                child: Text(
                  b.listMarker ?? '•',
                  style: widget.bodyStyle.copyWith(color: c.accentPrimary),
                ),
              ),
              Expanded(child: Text.rich(_buildSpan(c, widget.bodyStyle))),
            ],
          ),
        ),
      ChapterBlockKind.codeBlock => Container(
          margin: const EdgeInsets.only(bottom: AppTokens.space4),
          padding: const EdgeInsets.all(AppTokens.space4),
          decoration: BoxDecoration(
            color: c.containerLow,
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(color: c.border),
          ),
          child: Text.rich(
            _buildSpan(
              c,
              ShelfdTypography.mono(baseSize * 0.8, color: c.ink, height: 1.5),
            ),
          ),
        ),
      ChapterBlockKind.paragraph => Padding(
          padding: const EdgeInsets.only(bottom: AppTokens.space4),
          child: Text.rich(_buildSpan(c, widget.bodyStyle)),
        ),
    };
  }
}
