import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/book.dart';
import '../../../platform/files/file_saver.dart';
import '../../../state/book_detail_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'book_chat_pane.dart';
import 'book_metadata_form.dart';
import 'previously_on_dialog.dart';
import 'study_deck_dialog.dart';

/// Book detail workspace with responsive 2-column desktop and NestedScrollView mobile layouts.
class BookDetailScreen extends ConsumerStatefulWidget {
  final String bookId;
  final List<PopupMenuEntry<VoidCallback>> Function(
    BuildContext context,
    Book book,
  )? pluginActionsBuilder;
  final Widget? headerBanner;

  const BookDetailScreen({
    super.key,
    required this.bookId,
    this.pluginActionsBuilder,
    this.headerBanner,
  });

  @override
  ConsumerState<BookDetailScreen> createState() => _BookDetailScreenState();
}

class _BookDetailScreenState extends ConsumerState<BookDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  static const _tabs = [
    Tab(text: 'Overview'),
    Tab(text: 'Table of Contents'),
    Tab(text: 'Highlights & Bookmarks'),
    Tab(text: 'Chat with Book'),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _navigateBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/books');
    }
  }

  Future<void> _downloadBytes(
    Future<List<int>> Function() loader,
    String filename, {
    String? mimeType,
  }) async {
    try {
      final bytes = await loader();
      final saved = await saveDownloadedFile(
        bytes,
        filename,
        mimeType: mimeType,
      );
      if (!mounted) return;
      showShelfdToast(
        context,
        saved
            ? 'Downloaded $filename'
            : 'Saving files is unsupported on this device.',
        kind: saved ? ShelfdBannerKind.success : ShelfdBannerKind.warning,
      );
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    required String successMessage,
  }) async {
    try {
      await action();
      if (mounted) {
        showShelfdToast(
          context,
          successMessage,
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  Future<void> _showAddBookmarkDialog(Book book) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _AddBookmarkDialog(book: book),
    );
    if (saved == true && mounted) {
      showShelfdToast(
        context,
        'Bookmark saved.',
        kind: ShelfdBannerKind.success,
      );
    }
  }

  Future<void> _showEditMetadataDialog(Book book) {
    final notifier = ref.read(bookDetailControllerProvider(widget.bookId).notifier);
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (ctx, dialogRef, _) {
          final liveBook =
              dialogRef.watch(bookDetailControllerProvider(widget.bookId)).book ??
                  book;
          final c = ctx.colors;
          return Dialog(
            insetPadding: const EdgeInsets.all(AppTokens.space4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppTokens.space5,
                      AppTokens.space4,
                      AppTokens.space3,
                      AppTokens.space2,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Edit Metadata',
                            style: ShelfdTypography.serif(22, color: c.ink),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          icon: Icon(Icons.close_rounded, color: c.secondaryInk),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: c.subtleBorder, height: 1),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(AppTokens.space5),
                      child: BookMetadataForm(
                        initialDraft: BookMetadataDraft.fromBook(liveBook),
                        coverUrl: liveBook.coverUrl,
                        onUploadCover: (bytes, name) async {
                          await notifier.uploadCover(bytes, name);
                        },
                        onFetchCoverUrl: (url) async {
                          await notifier.fetchCover(url);
                        },
                        onSave: (draft) async {
                          try {
                            await notifier
                                .updateMetadata(draft.toBookMetadataJson());
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                            if (mounted) {
                              showShelfdToast(
                                context,
                                'Metadata updated.',
                                kind: ShelfdBannerKind.success,
                              );
                            }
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
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _confirmDeleteFile(Book book, BookFile file) async {
    final c = context.colors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Attached File?'),
        content: Text(
          'Remove "${_basename(file.filePath)}" from this book? This cannot be undone.',
          style: ShelfdTypography.sans(14, color: c.secondaryInk),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ShelfdDangerButton(
            label: 'Delete',
            filled: true,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runAction(
      () => ref
          .read(bookDetailControllerProvider(widget.bookId).notifier)
          .deleteFile(file.id),
      successMessage: 'File deleted.',
    );
  }

  Widget _buildActionsMenu(Book book) {
    final c = context.colors;
    final api = ref.read(readerApiProvider);
    final notifier =
        ref.read(bookDetailControllerProvider(widget.bookId).notifier);
    final canMarkdown = book.hasExtractableText || book.highlights.isNotEmpty;
    final pluginItems = widget.pluginActionsBuilder?.call(context, book) ?? const [];
    final safeBase = _slugify(book.title);

    return PopupMenuButton<VoidCallback>(
      tooltip: '',
      onSelected: (callback) => callback(),
      itemBuilder: (ctx) => [
        PopupMenuItem<VoidCallback>(
          value: () => _downloadBytes(
            () => api.downloadBookBytes(book.id),
            '$safeBase.${book.isStandalonePdf && !book.hasReadableEpub ? 'pdf' : (book.isAudiobook && !book.hasReadableEpub ? 'm4b' : 'epub')}',
          ),
          child: const Text('Download Book'),
        ),
        PopupMenuItem<VoidCallback>(
          enabled: canMarkdown,
          value: () => _downloadBytes(
            () => api.exportMarkdownBytes(book.id),
            '$safeBase.md',
            mimeType: 'text/markdown; charset=utf-8',
          ),
          child: const Text('Download Markdown (.md)'),
        ),
        PopupMenuItem<VoidCallback>(
          value: () => StudyDeckDialog.show(context, book),
          child: const Text('Export Study Deck'),
        ),
        PopupMenuItem<VoidCallback>(
          value: () => PreviouslyOnDialog.show(context, book),
          child: const Text('Previously On...'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<VoidCallback>(
          value: () => _showEditMetadataDialog(book),
          child: const Text('Edit Metadata'),
        ),
        PopupMenuItem<VoidCallback>(
          value: () => _runAction(
            notifier.reparse,
            successMessage: 'Book reparsed.',
          ),
          child: const Text('Reparse Book'),
        ),
        if (book.hasAudio && book.hasReadableEpub)
          PopupMenuItem<VoidCallback>(
            value: () => _runAction(
              () async {
                await notifier.regenerateReadalong();
              },
              successMessage: 'Read-along regeneration complete.',
            ),
            child: const Text('Regenerate Read-Along'),
          ),
        if (pluginItems.isNotEmpty) ...[
          const PopupMenuDivider(),
          ...pluginItems,
        ],
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: AppTokens.minTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.download_rounded, size: 18, color: c.secondaryInk),
            const SizedBox(width: AppTokens.space2),
            Text(
              'Download',
              style: ShelfdTypography.sans(
                14,
                color: c.ink,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: AppTokens.space1),
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: c.mutedInk),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildPrimaryCtas(Book book) {
    final ctas = <Widget>[];
    final resumeLabel =
        book.readingProgress > 0.0 ? 'Resume Reading' : 'Start Reading';

    if (book.hasReadableEpub && book.hasAudio) {
      ctas.add(
        ShelfdPrimaryButton(
          label: 'Read EPUB',
          icon: Icons.menu_book_rounded,
          onPressed: () => context.go('/books/${book.id}/read'),
        ),
      );
      ctas.add(
        ShelfdSecondaryButton(
          label: 'Listen Audiobook',
          icon: Icons.headphones_rounded,
          onPressed: () => context.go('/books/${book.id}/listen'),
        ),
      );
    } else if (book.hasReadableEpub) {
      ctas.add(
        ShelfdPrimaryButton(
          label: resumeLabel,
          icon: Icons.menu_book_rounded,
          onPressed: () => context.go('/books/${book.id}/read'),
        ),
      );
    } else if (book.hasAudio) {
      ctas.add(
        ShelfdPrimaryButton(
          label: 'Listen Audiobook',
          icon: Icons.headphones_rounded,
          onPressed: () => context.go('/books/${book.id}/listen'),
        ),
      );
    }

    if (book.hasPdf) {
      final isStandalone = book.isStandalonePdf && !book.hasReadableEpub;
      final label = isStandalone ? resumeLabel : 'Read PDF';
      void onTap() => context.go('/books/${book.id}/read?format=pdf');
      ctas.add(
        ctas.isEmpty
            ? ShelfdPrimaryButton(
                label: label,
                icon: Icons.picture_as_pdf_outlined,
                onPressed: onTap,
              )
            : ShelfdSecondaryButton(
                label: label,
                icon: Icons.picture_as_pdf_outlined,
                onPressed: onTap,
              ),
      );
    }

    return ctas;
  }

  Widget _buildHero(Book book, {required bool isDesktop}) {
    final c = context.colors;
    final cover = SizedBox(
      width: isDesktop ? 220 : 112,
      child: TactileBookCover(book: book),
    );
    final meta = _BookHeroMeta(book: book, isDesktop: isDesktop);
    final ctas = _buildPrimaryCtas(book);
    final secondaryActions = [
      ShelfdSecondaryButton(
        label: 'Add Bookmark',
        icon: Icons.bookmark_add_outlined,
        onPressed: () => _showAddBookmarkDialog(book),
      ),
      _buildActionsMenu(book),
    ];

    if (isDesktop) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(AppTokens.space6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: cover),
            const SizedBox(height: AppTokens.space5),
            meta,
            const SizedBox(height: AppTokens.space5),
            for (var i = 0; i < ctas.length; i++) ...[
              if (i > 0) const SizedBox(height: AppTokens.space2),
              ctas[i],
            ],
            const SizedBox(height: AppTokens.space3),
            Wrap(
              spacing: AppTokens.space2,
              runSpacing: AppTokens.space2,
              children: secondaryActions,
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(AppTokens.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cover,
              const SizedBox(width: AppTokens.space4),
              Expanded(child: meta),
            ],
          ),
          const SizedBox(height: AppTokens.space4),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [...ctas, ...secondaryActions],
          ),
          if (book.readingProgress > 0.0) ...[
            const SizedBox(height: AppTokens.space3),
            _ProgressRow(progress: book.readingProgress, color: c.accentPrimary),
          ],
        ],
      ),
    );
  }

  Widget _buildTabBar({required bool scrollable}) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.background,
        border: Border(bottom: BorderSide(color: c.subtleBorder)),
      ),
      child: TabBar(
        controller: _tabController,
        isScrollable: scrollable,
        tabAlignment: scrollable ? TabAlignment.start : TabAlignment.fill,
        labelColor: c.accentPrimary,
        unselectedLabelColor: c.mutedInk,
        indicatorColor: c.accentPrimary,
        labelStyle: ShelfdTypography.sans(13, weight: FontWeight.w600),
        unselectedLabelStyle: ShelfdTypography.sans(13, weight: FontWeight.w500),
        tabs: _tabs,
      ),
    );
  }

  Widget _buildTabBarView(Book book) {
    return TabBarView(
      controller: _tabController,
      children: [
        _OverviewTab(
          book: book,
          onDownloadFile: (file) => _downloadBytes(
            () => ref
                .read(readerApiProvider)
                .downloadBookFileBytes(book.id, file.id),
            _basename(file.filePath),
            mimeType: file.mimeType,
          ),
          onDeleteFile: (file) => _confirmDeleteFile(book, file),
        ),
        _TocTab(book: book),
        _AnnotationsTab(
          book: book,
          onDeleteBookmark: (id) => _runAction(
            () => ref
                .read(bookDetailControllerProvider(widget.bookId).notifier)
                .deleteBookmark(id),
            successMessage: 'Bookmark deleted.',
          ),
          onDeleteHighlight: (id) => _runAction(
            () => ref
                .read(bookDetailControllerProvider(widget.bookId).notifier)
                .deleteHighlight(id),
            successMessage: 'Highlight deleted.',
          ),
        ),
        BookChatPane(bookId: book.id, embedded: true),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = ref.watch(bookDetailControllerProvider(widget.bookId));
    final book = state.book;

    if (book == null && state.isLoading) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: ShelfdTopBar(
          title: 'Book',
          leading: IconButton(
            tooltip: 'Back',
            onPressed: _navigateBack,
            icon: Icon(Icons.arrow_back_rounded, color: c.ink),
          ),
        ),
        body: Center(child: CircularProgressIndicator(color: c.accentPrimary)),
      );
    }

    if (book == null) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: ShelfdTopBar(
          title: 'Book',
          leading: IconButton(
            tooltip: 'Back',
            onPressed: _navigateBack,
            icon: Icon(Icons.arrow_back_rounded, color: c.ink),
          ),
        ),
        body: ShelfdEmptyState(
          icon: Icons.error_outline_rounded,
          title: 'Book unavailable',
          message: state.errorMessage ?? 'Could not load this book.',
          action: ShelfdPrimaryButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: () => ref
                .read(bookDetailControllerProvider(widget.bookId).notifier)
                .refresh(),
          ),
        ),
      );
    }

    final refreshButton = IconButton(
      tooltip: 'Refresh book',
      onPressed: () => ref
          .read(bookDetailControllerProvider(widget.bookId).notifier)
          .refresh(),
      icon: Icon(Icons.refresh_rounded, color: c.secondaryInk),
    );

    if (Responsive.isDesktop(context)) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: ShelfdTopBar(
          title: book.title,
          leading: IconButton(
            tooltip: 'Back',
            onPressed: _navigateBack,
            icon: Icon(Icons.arrow_back_rounded, color: c.ink),
          ),
          actions: [refreshButton],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.headerBanner != null) widget.headerBanner!,
            if (state.errorMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.space6,
                  AppTokens.space3,
                  AppTokens.space6,
                  0,
                ),
                child: ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: state.errorMessage!,
                ),
              ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 332,
                    child: _buildHero(book, isDesktop: true),
                  ),
                  VerticalDivider(color: c.subtleBorder, width: 1),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildTabBar(scrollable: false),
                        Expanded(child: _buildTabBarView(book)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: NestedScrollView(
        headerSliverBuilder: (context, _) => [
          SliverAppBar(
            pinned: true,
            backgroundColor: c.background,
            surfaceTintColor: Colors.transparent,
            leading: IconButton(
              tooltip: 'Back',
              onPressed: _navigateBack,
              icon: Icon(Icons.arrow_back_rounded, color: c.ink),
            ),
            title: Text(
              book.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ShelfdTypography.serif(20, color: c.ink),
            ),
            actions: [refreshButton],
          ),
          if (widget.headerBanner != null)
            SliverToBoxAdapter(child: widget.headerBanner!),
          if (state.errorMessage != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.space4,
                  AppTokens.space2,
                  AppTokens.space4,
                  0,
                ),
                child: ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: state.errorMessage!,
                ),
              ),
            ),
          SliverToBoxAdapter(child: _buildHero(book, isDesktop: false)),
          SliverPersistentHeader(
            pinned: true,
            delegate: _TabBarHeaderDelegate(
              height: 49,
              child: _buildTabBar(scrollable: true),
            ),
          ),
        ],
        body: _buildTabBarView(book),
      ),
    );
  }
}

class _TabBarHeaderDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  const _TabBarHeaderDelegate({required this.height, required this.child});

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      SizedBox.expand(child: child);

  @override
  bool shouldRebuild(_TabBarHeaderDelegate oldDelegate) =>
      oldDelegate.height != height || oldDelegate.child != child;
}

class _BookHeroMeta extends StatelessWidget {
  final Book book;
  final bool isDesktop;

  const _BookHeroMeta({required this.book, required this.isDesktop});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final series = book.series;
    final seq = book.seriesSequence;
    final seqStr = seq == null
        ? ''
        : (seq == seq.roundToDouble() ? seq.toInt().toString() : seq.toString());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppTokens.space1,
          runSpacing: AppTokens.space1,
          children: [
            if (book.hasReadableEpub) const FormatBadge(label: 'EPUB'),
            if (book.hasPdf) const FormatBadge(label: 'PDF'),
            if (book.hasAudio) const FormatBadge(label: 'AUDIO'),
            if (book.canReadAlong) const FormatBadge(label: 'READ-ALONG'),
            if (book.isFixedLayout) const FormatBadge(label: 'FIXED'),
          ],
        ),
        const SizedBox(height: AppTokens.space2),
        Text(
          book.title,
          style: ShelfdTypography.serif(isDesktop ? 28 : 22, color: c.ink),
        ),
        const SizedBox(height: AppTokens.space2),
        if (book.authors.isEmpty)
          Text(
            'Unknown Author',
            style: ShelfdTypography.sans(14, color: c.mutedInk),
          )
        else
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (var i = 0; i < book.authors.length; i++) ...[
                InkWell(
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                  onTap: () => context.go('/authors/${book.authors[i].id}'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                    child: Text(
                      book.authors[i].name,
                      style: ShelfdTypography.sans(
                        14,
                        color: c.accentPrimary,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                if (i < book.authors.length - 1)
                  Text(',', style: ShelfdTypography.sans(14, color: c.mutedInk)),
              ],
            ],
          ),
        if (series != null) ...[
          const SizedBox(height: AppTokens.space2),
          ActionChip(
            avatar: Icon(Icons.layers_outlined, size: 15, color: c.accentPrimary),
            label: Text(
              '${series.name}${seq != null ? ' #$seqStr' : ''}',
              style: ShelfdTypography.sans(
                12,
                color: c.accentPrimary,
                weight: FontWeight.w600,
              ),
            ),
            backgroundColor: c.accentContainer,
            side: BorderSide(color: c.accentPrimary.withValues(alpha: 0.3)),
            onPressed: () => context.go('/series/${series.id}'),
          ),
        ],
        if (isDesktop && book.readingProgress > 0.0) ...[
          const SizedBox(height: AppTokens.space4),
          _ProgressRow(progress: book.readingProgress, color: c.accentPrimary),
        ],
      ],
    );
  }
}

class _ProgressRow extends StatelessWidget {
  final double progress;
  final Color color;

  const _ProgressRow({required this.progress, required this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final clamped = progress.clamp(0.0, 1.0);
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTokens.radiusPill),
            child: LinearProgressIndicator(
              value: clamped,
              minHeight: 6,
              backgroundColor: c.container,
              color: color,
            ),
          ),
        ),
        const SizedBox(width: AppTokens.space2),
        Text(
          '${(clamped * 100).round()}%',
          style: ShelfdTypography.mono(11, color: c.secondaryInk),
        ),
      ],
    );
  }
}

class _OverviewTab extends StatelessWidget {
  final Book book;
  final ValueChanged<BookFile> onDownloadFile;
  final ValueChanged<BookFile> onDeleteFile;

  const _OverviewTab({
    required this.book,
    required this.onDownloadFile,
    required this.onDeleteFile,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final facts = <(String, String)>[
      if (book.publisher != null && book.publisher!.isNotEmpty)
        ('Publisher', book.publisher!),
      if (book.publishedDate != null && book.publishedDate!.isNotEmpty)
        ('Published', book.publishedDate!),
      if (book.language != null && book.language!.isNotEmpty)
        ('Language', book.language!.toUpperCase()),
      ('Layout', book.layout),
      if (book.durationSeconds != null && book.durationSeconds! > 0)
        ('Duration', _formatDuration(book.durationSeconds!)),
      if (book.fileSizeBytes != null && book.fileSizeBytes! > 0)
        ('Size', _formatBytes(book.fileSizeBytes!)),
      if (book.bitrateKbps != null && book.bitrateKbps! > 0)
        ('Bitrate', '${book.bitrateKbps} kbps'),
    ];

    return ListView(
      padding: const EdgeInsets.all(AppTokens.space5),
      children: [
        ShelfdSectionCard(
          title: 'Synopsis',
          child: Text(
            book.synopsis.trim().isNotEmpty
                ? book.synopsis.trim()
                : 'No synopsis provided for this book.',
            style: ShelfdTypography.sans(
              14,
              color: book.synopsis.trim().isNotEmpty ? c.ink : c.mutedInk,
              height: 1.6,
            ),
          ),
        ),
        if (facts.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          ShelfdSectionCard(
            title: 'Details',
            child: Wrap(
              spacing: AppTokens.space6,
              runSpacing: AppTokens.space3,
              children: [
                for (final fact in facts)
                  SizedBox(
                    width: 160,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          fact.$1.toUpperCase(),
                          style: ShelfdTypography.mono(10, color: c.mutedInk),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          fact.$2,
                          style: ShelfdTypography.sans(
                            14,
                            color: c.ink,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (book.genres.isNotEmpty || book.topics.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          ShelfdSectionCard(
            title: 'Genres & Topics',
            child: Wrap(
              spacing: AppTokens.space2,
              runSpacing: AppTokens.space2,
              children: [
                for (final g in book.genres)
                  ActionChip(
                    label: Text(g.name),
                    onPressed: () => context.go('/genres/${g.id}'),
                  ),
                for (final t in book.topics)
                  ActionChip(
                    label: Text(t.name),
                    backgroundColor: c.container,
                    onPressed: () => context.go('/topics/${t.id}'),
                  ),
              ],
            ),
          ),
        ],
        if (book.files.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          ShelfdSectionCard(
            title: 'Attached Files',
            badge: StatusBadge(label: '${book.files.length}'),
            child: Column(
              children: [
                for (var i = 0; i < book.files.length; i++) ...[
                  if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space4),
                  _BookFileRow(
                    file: book.files[i],
                    onDownload: () => onDownloadFile(book.files[i]),
                    onDelete: () => onDeleteFile(book.files[i]),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _BookFileRow extends StatelessWidget {
  final BookFile file;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  const _BookFileRow({
    required this.file,
    required this.onDownload,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final badgeLabel = file.isAudio && file.format != 'audiobook'
        ? 'AUDIO'
        : file.format.toUpperCase();
    final metaParts = [
      if (file.fileSizeBytes != null) _formatBytes(file.fileSizeBytes!),
      if (file.pageCount != null && file.pageCount! > 0) '${file.pageCount} pages',
      if (file.durationSeconds != null && file.durationSeconds! > 0)
        _formatDuration(file.durationSeconds!),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        FormatBadge(label: badgeLabel),
        const SizedBox(width: AppTokens.space3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                file.filePath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ShelfdTypography.mono(12, color: c.ink),
              ),
              if (metaParts.isNotEmpty)
                Text(
                  metaParts.join(' · '),
                  style: ShelfdTypography.sans(12, color: c.mutedInk),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Download file',
          onPressed: onDownload,
          icon: Icon(Icons.download_rounded, size: 19, color: c.secondaryInk),
        ),
        IconButton(
          tooltip: 'Delete file',
          onPressed: onDelete,
          icon: Icon(Icons.delete_outline_rounded, size: 19, color: c.errorText),
        ),
      ],
    );
  }
}

class _TocTab extends StatelessWidget {
  final Book book;

  const _TocTab({required this.book});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final entries = book.spine.isNotEmpty
        ? book.spine
            .map((s) => (index: s.chapterIndex, title: s.title, summary: s.summary))
            .toList()
        : book.chapters
            .map((ch) => (index: ch.chapterIndex, title: ch.title, summary: ch.summary))
            .toList();

    if (entries.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.format_list_bulleted_rounded,
        title: 'No table of contents',
        message: 'This book does not expose chapter entries yet.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(AppTokens.space5),
      itemCount: entries.length,
      separatorBuilder: (_, _) => Divider(color: c.subtleBorder, height: 1),
      itemBuilder: (context, i) {
        final item = entries[i];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppTokens.space2,
            vertical: AppTokens.space1,
          ),
          leading: Text(
            '${item.index}',
            style: ShelfdTypography.mono(12, color: c.mutedInk),
          ),
          title: Text(
            item.title.trim().isNotEmpty
                ? item.title.trim()
                : 'Chapter ${item.index}',
            style: ShelfdTypography.sans(
              14,
              color: c.ink,
              weight: FontWeight.w500,
            ),
          ),
          subtitle: item.summary.trim().isNotEmpty
              ? Text(
                  item.summary.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ShelfdTypography.sans(12, color: c.mutedInk),
                )
              : null,
          trailing: Icon(Icons.chevron_right_rounded, color: c.mutedInk),
          onTap: () => context.go('/books/${book.id}/read/${item.index}'),
        );
      },
    );
  }
}

class _AnnotationsTab extends StatelessWidget {
  final Book book;
  final ValueChanged<String> onDeleteBookmark;
  final ValueChanged<String> onDeleteHighlight;

  const _AnnotationsTab({
    required this.book,
    required this.onDeleteBookmark,
    required this.onDeleteHighlight,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (book.bookmarks.isEmpty && book.highlights.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.bookmark_border_rounded,
        title: 'No highlights or bookmarks',
        message: 'Save a bookmark or highlight passages while reading.',
      );
    }

    return ListView(
      padding: const EdgeInsets.all(AppTokens.space5),
      children: [
        if (book.bookmarks.isNotEmpty)
          ShelfdSectionCard(
            title: 'Bookmarks',
            badge: StatusBadge(label: '${book.bookmarks.length}'),
            child: Column(
              children: [
                for (var i = 0; i < book.bookmarks.length; i++) ...[
                  if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space3),
                  Row(
                    children: [
                      Icon(Icons.bookmark_rounded, size: 18, color: c.accentPrimary),
                      const SizedBox(width: AppTokens.space3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              book.bookmarks[i].title,
                              style: ShelfdTypography.sans(
                                14,
                                color: c.ink,
                                weight: FontWeight.w500,
                              ),
                            ),
                            Row(
                              children: [
                                FormatBadge(label: book.bookmarks[i].format),
                                const SizedBox(width: AppTokens.space2),
                                Text(
                                  book.bookmarks[i].pageNumber != null
                                      ? 'p. ${book.bookmarks[i].pageNumber}'
                                      : '${(book.bookmarks[i].progress * 100).round()}%',
                                  style: ShelfdTypography.mono(11, color: c.mutedInk),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Delete bookmark',
                        onPressed: () => onDeleteBookmark(book.bookmarks[i].id),
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 19,
                          color: c.errorText,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        if (book.bookmarks.isNotEmpty && book.highlights.isNotEmpty)
          const SizedBox(height: AppTokens.space4),
        if (book.highlights.isNotEmpty)
          ShelfdSectionCard(
            title: 'Highlights',
            badge: StatusBadge(label: '${book.highlights.length}'),
            child: Column(
              children: [
                for (var i = 0; i < book.highlights.length; i++) ...[
                  if (i > 0) const SizedBox(height: AppTokens.space3),
                  Container(
                    padding: const EdgeInsets.all(AppTokens.space3),
                    decoration: BoxDecoration(
                      color: c.containerLow,
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                      border: Border(
                        left: BorderSide(
                          width: 4,
                          color: resolveHighlightColor(
                            book.highlights[i].tone,
                            forCard: true,
                            isDark: c.isDark,
                          ),
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                book.highlights[i].selectedText,
                                style: ShelfdTypography.serif(
                                  15,
                                  color: c.ink,
                                  weight: FontWeight.w400,
                                ),
                              ),
                              if (book.highlights[i].note != null &&
                                  book.highlights[i].note!.trim().isNotEmpty) ...[
                                const SizedBox(height: AppTokens.space2),
                                Text(
                                  book.highlights[i].note!.trim(),
                                  style: ShelfdTypography.sans(
                                    13,
                                    color: c.secondaryInk,
                                  ),
                                ),
                              ],
                              const SizedBox(height: AppTokens.space2),
                              Row(
                                children: [
                                  FormatBadge(label: book.highlights[i].format),
                                  if (book.highlights[i].pageNumber != null) ...[
                                    const SizedBox(width: AppTokens.space2),
                                    Text(
                                      'p. ${book.highlights[i].pageNumber}',
                                      style: ShelfdTypography.mono(
                                        11,
                                        color: c.mutedInk,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Delete highlight',
                          onPressed: () =>
                              onDeleteHighlight(book.highlights[i].id),
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 19,
                            color: c.errorText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _AddBookmarkDialog extends ConsumerStatefulWidget {
  final Book book;

  const _AddBookmarkDialog({required this.book});

  @override
  ConsumerState<_AddBookmarkDialog> createState() => _AddBookmarkDialogState();
}

class _AddBookmarkDialogState extends ConsumerState<_AddBookmarkDialog> {
  final _ctrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _isSaving = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      final format =
          widget.book.isStandalonePdf && !widget.book.hasReadableEpub
              ? 'pdf'
              : 'epub';
      await ref
          .read(bookDetailControllerProvider(widget.book.id).notifier)
          .createBookmark(
            title: _ctrl.text.trim(),
            format: format,
            progress: widget.book.readingProgress,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isSaving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Bookmark'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              controller: _ctrl,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Bookmark Title'),
              onFieldSubmitted: (_) => _save(),
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? 'Bookmark title is required.'
                  : null,
            ),
            if (_error != null) ...[
              const SizedBox(height: AppTokens.space3),
              ShelfdInlineBanner(kind: ShelfdBannerKind.error, message: _error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ShelfdPrimaryButton(
          label: 'Save Bookmark',
          loading: _isSaving,
          onPressed: _save,
        ),
      ],
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _formatDuration(double seconds) {
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  if (h > 0) return '${h}h ${m}m';
  return '${m}m';
}

String _basename(String path) {
  final parts = path.split(RegExp(r'[/\\]'));
  return parts.isNotEmpty && parts.last.isNotEmpty ? parts.last : path;
}

String _slugify(String title) {
  final clean = title
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
  return clean.isEmpty ? 'book' : clean;
}
