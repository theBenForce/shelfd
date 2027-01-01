import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/discovery.dart';
import '../../../state/book_detail_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

/// Grounded Q&A pane for chatting with a single book and jumping to citations.
class BookChatPane extends ConsumerStatefulWidget {
  final String bookId;
  final bool embedded;
  final ScrollPhysics? physics;

  const BookChatPane({
    super.key,
    required this.bookId,
    this.embedded = false,
    this.physics,
  });

  @override
  ConsumerState<BookChatPane> createState() => _BookChatPaneState();
}

class _BookChatPaneState extends ConsumerState<BookChatPane> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  int _lastCount = 0;

  static const List<String> _starterPrompts = [
    'Summarize the main themes',
    'Who are the key characters?',
    'What happens early in the book?',
  ];

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _send([String? preset]) {
    final text = (preset ?? _inputCtrl.text).trim();
    if (text.isEmpty) return;
    if (preset == null) _inputCtrl.clear();
    ref.read(bookChatControllerProvider(widget.bookId).notifier).sendMessage(text);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chatState = ref.watch(bookChatControllerProvider(widget.bookId));
    if (chatState.messages.length != _lastCount) {
      _lastCount = chatState.messages.length;
      _scrollToBottom();
    }

    final pad = widget.embedded ? AppTokens.space4 : AppTokens.space5;

    return LayoutBuilder(
      builder: (context, constraints) {
        final bounded = constraints.hasBoundedHeight;
        final messageList = _buildMessages(c, chatState, pad, bounded: bounded);
        final inputBar = _buildInputBar(c, chatState, pad);

        if (bounded) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: messageList),
              if (chatState.errorMessage != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(pad, 0, pad, AppTokens.space2),
                  child: ShelfdInlineBanner(
                    kind: ShelfdBannerKind.error,
                    message: chatState.errorMessage!,
                  ),
                ),
              inputBar,
            ],
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            messageList,
            if (chatState.errorMessage != null)
              Padding(
                padding: EdgeInsets.fromLTRB(pad, 0, pad, AppTokens.space2),
                child: ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: chatState.errorMessage!,
                ),
              ),
            inputBar,
          ],
        );
      },
    );
  }

  Widget _buildMessages(
    ShelfdColors c,
    BookChatState chatState,
    double pad, {
    required bool bounded,
  }) {
    final effectivePhysics = bounded
        ? widget.physics
        : (widget.physics ?? const NeverScrollableScrollPhysics());
    if (chatState.messages.isEmpty && !chatState.isSending) {
      return SingleChildScrollView(
        controller: bounded ? _scrollCtrl : null,
        physics: effectivePhysics,
        padding: EdgeInsets.all(pad),
        child: ShelfdEmptyState(
          icon: Icons.chat_bubble_outline_rounded,
          title: 'Ask this book anything',
          message:
              'Get answers grounded in the text with clickable chapter citations.',
          action: Wrap(
            alignment: WrapAlignment.center,
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              for (final prompt in _starterPrompts)
                ActionChip(
                  label: Text(prompt),
                  onPressed: () => _send(prompt),
                ),
            ],
          ),
        ),
      );
    }

    final itemCount = chatState.messages.length + (chatState.isSending ? 1 : 0);
    return ListView.separated(
      controller: bounded ? _scrollCtrl : null,
      shrinkWrap: !bounded ||
          (widget.embedded && effectivePhysics is NeverScrollableScrollPhysics),
      physics: effectivePhysics,
      padding: EdgeInsets.all(pad),
      itemCount: itemCount,
      separatorBuilder: (_, _) => const SizedBox(height: AppTokens.space3),
      itemBuilder: (context, index) {
        if (index >= chatState.messages.length) {
          return const _ThinkingBubble();
        }
        return _MessageBubble(
          bookId: widget.bookId,
          message: chatState.messages[index],
        );
      },
    );
  }

  Widget _buildInputBar(
    ShelfdColors c,
    BookChatState chatState,
    double pad,
  ) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        pad,
        AppTokens.space3,
        pad,
        pad,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.subtleBorder)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _inputCtrl,
                enabled: !chatState.isSending,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: const InputDecoration(
                  hintText: 'Ask a question about this book...',
                ),
              ),
            ),
            const SizedBox(width: AppTokens.space2),
            IconButton(
              tooltip: 'Send message',
              onPressed: chatState.isSending ? null : _send,
              style: IconButton.styleFrom(
                backgroundColor: c.accentPrimary,
                foregroundColor: c.isDark ? c.background : c.surface,
                disabledBackgroundColor: c.container,
                disabledForegroundColor: c.mutedInk,
                minimumSize: const Size(
                  AppTokens.minTouchTarget,
                  AppTokens.minTouchTarget,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                ),
              ),
              icon: const Icon(Icons.send_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final String bookId;
  final BookChatMessage message;

  const _MessageBubble({required this.bookId, required this.message});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isUser = message.role == 'user';
    final bg = isUser ? c.accentContainer : c.containerLow;
    final borderColor =
        isUser ? c.accentPrimary.withValues(alpha: 0.25) : c.border;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space3),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(AppTokens.radiusLg),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isUser)
                SelectableText(
                  message.content,
                  style: ShelfdTypography.sans(14, color: c.ink),
                )
              else
                MarkdownBody(
                  data: message.content,
                  selectable: true,
                  styleSheet: MarkdownStyleSheet(
                    p: ShelfdTypography.sans(14, color: c.ink, height: 1.5),
                    listBullet: ShelfdTypography.sans(14, color: c.ink),
                    h3: ShelfdTypography.serif(16, color: c.ink),
                    strong: ShelfdTypography.sans(
                      14,
                      color: c.ink,
                      weight: FontWeight.w600,
                    ),
                    blockquote: ShelfdTypography.sans(13, color: c.secondaryInk),
                    blockquoteDecoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(color: c.accentPrimary, width: 3),
                      ),
                    ),
                  ),
                ),
              if (message.citations.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space3),
                Wrap(
                  spacing: AppTokens.space2,
                  runSpacing: AppTokens.space2,
                  children: [
                    for (final citation in message.citations)
                      _CitationChip(bookId: bookId, citation: citation),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CitationChip extends StatelessWidget {
  final String bookId;
  final BookCitation citation;

  const _CitationChip({required this.bookId, required this.citation});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final title = citation.chapterTitle?.trim();
    final base = (title != null && title.isNotEmpty)
        ? title
        : 'Ch. ${citation.chapterIndex}';
    final page = citation.pageLabel;
    final label = page != null ? '$base · $page' : base;

    return Tooltip(
      message: citation.summary.isNotEmpty ? citation.summary : label,
      child: ActionChip(
        avatar: Icon(Icons.bookmark_outline_rounded, size: 15, color: c.accentPrimary),
        label: Text(
          label,
          style: ShelfdTypography.sans(
            12,
            color: c.accentPrimary,
            weight: FontWeight.w600,
          ),
        ),
        backgroundColor: c.surface,
        side: BorderSide(color: c.accentPrimary.withValues(alpha: 0.35)),
        onPressed: () =>
            context.go('/books/$bookId/read/${citation.chapterIndex}'),
      ),
    );
  }
}

class _ThinkingBubble extends StatelessWidget {
  const _ThinkingBubble();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space4,
          vertical: AppTokens.space3,
        ),
        decoration: BoxDecoration(
          color: c.containerLow,
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: c.accentPrimary,
              ),
            ),
            const SizedBox(width: AppTokens.space2),
            Text(
              'Reading relevant passages...',
              style: ShelfdTypography.sans(13, color: c.mutedInk),
            ),
          ],
        ),
      ),
    );
  }
}
