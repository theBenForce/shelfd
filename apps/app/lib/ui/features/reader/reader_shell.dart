import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/annotations.dart';
import '../../../domain/book.dart';
import '../../../domain/playback.dart';
import '../../../domain/reader.dart';
import '../../../platform/pdf/pdf_viewport.dart';
import '../../../platform/wake_lock/wake_lock.dart';
import '../../../state/book_detail_controller.dart';
import '../../../state/pip_controller.dart';
import '../../../state/playback_controller.dart';
import '../../../state/reading_session.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import '../audiobook/cast_device_sheet.dart';
import 'fixed_layout/fixed_layout_epub_reader.dart';
import 'pdf/pdf_document_reader.dart';
import 'pdf/pdf_outline_drawer.dart';
import 'reflowable/reflowable_epub_reader.dart';

class ReaderShell extends ConsumerStatefulWidget {
  final String bookId;
  final String? formatParam;
  final int? initialChapter;
  final int? initialPage;

  const ReaderShell({
    super.key,
    required this.bookId,
    this.formatParam,
    this.initialChapter,
    this.initialPage,
  });

  @override
  ConsumerState<ReaderShell> createState() => _ReaderShellState();
}

class _ReaderShellState extends ConsumerState<ReaderShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey<PdfDocumentReaderState> _pdfKey =
      GlobalKey<PdfDocumentReaderState>();
  late final ScreenWakeLock _wakeLock;
  SpreadMode _spreadMode = SpreadMode.auto;
  PdfSpreadMode _pdfSpreadMode = PdfSpreadMode.continuous;
  List<PdfOutlineEntry> _pdfOutline = const [];
  bool _chromeVisible = true;

  ReadingSessionArgs get _sessionArgs => (
        bookId: widget.bookId,
        formatParam: widget.formatParam,
        initialChapter: widget.initialChapter,
        initialPage: widget.initialPage,
      );

  @override
  void initState() {
    super.initState();
    _wakeLock = ref.read(screenWakeLockProvider);
    unawaited(_wakeLock.setEnabled(true));
  }

  @override
  void dispose() {
    unawaited(_wakeLock.setEnabled(false));
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  String _formatSpeed(double speed) =>
      speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';

  Future<void> _openBookmarkDialog(
    Book book,
    ReadingSessionState session,
  ) async {
    final isPdf = session.mode == ReaderMode.pdf;
    final defaultTitle = isPdf
        ? 'Page ${session.activePageNumber}'
        : (session.activeChapter?.title.isNotEmpty == true
            ? session.activeChapter!.title
            : 'Chapter ${session.activeChapterIndex}');
    final controller = TextEditingController(text: defaultTitle);
    final savedTitle = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Add Bookmark'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Bookmark Title'),
          onSubmitted: (v) => Navigator.of(dialogCtx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Cancel'),
          ),
          ShelfdPrimaryButton(
            label: 'Save Bookmark',
            onPressed: () =>
                Navigator.of(dialogCtx).pop(controller.text.trim()),
          ),
        ],
      ),
    );
    controller.dispose();
    if (savedTitle == null || savedTitle.isEmpty || !mounted) return;
    try {
      await ref
          .read(bookDetailControllerProvider(widget.bookId).notifier)
          .createBookmark(
            title: savedTitle,
            chapterId: isPdf ? null : session.activeChapter?.id,
            format: isPdf ? 'pdf' : 'epub',
            bookFileId: isPdf ? session.pdfFileId : null,
            pageNumber: isPdf ? session.activePageNumber : null,
            progress: session.progress,
          );
      if (mounted) {
        showShelfdToast(
          context,
          'Bookmark "$savedTitle" saved.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  void _openAppearanceSheet(ReadingSessionState session) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ReaderAppearanceSheet(
        mode: session.mode,
        spreadMode: _spreadMode,
        pdfSpreadMode: _pdfSpreadMode,
        onSpreadModeChanged: (v) => setState(() => _spreadMode = v),
        onPdfSpreadModeChanged: (v) => setState(() => _pdfSpreadMode = v),
      ),
    );
  }

  void _jumpToChapterOrPage(Book book, ReadingSessionState session, {String? chapterId, int? pageNumber}) {
    Navigator.of(context).pop();
    if (session.mode == ReaderMode.pdf && pageNumber != null) {
      unawaited(_pdfKey.currentState?.goToPage(pageNumber));
      return;
    }
    if (chapterId != null && chapterId.isNotEmpty) {
      final spineMatch = book.spine.where((s) => s.id == chapterId);
      if (spineMatch.isNotEmpty) {
        unawaited(
          ref
              .read(readingSessionProvider(_sessionArgs).notifier)
              .goToChapter(spineMatch.first.chapterIndex),
        );
        return;
      }
      final chMatch = book.chapters.where((c) => c.id == chapterId);
      if (chMatch.isNotEmpty) {
        unawaited(
          ref
              .read(readingSessionProvider(_sessionArgs).notifier)
              .goToChapter(chMatch.first.chapterIndex),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = ref.watch(readingSessionProvider(_sessionArgs));
    final prefs = ref.watch(readerPreferencesProvider);
    final detail = ref.watch(bookDetailControllerProvider(widget.bookId));
    final pip = ref.watch(pipControllerProvider);
    final playback = ref.watch(playbackControllerProvider);
    final book = detail.book ?? session.book;

    if (book == null) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back to book',
            onPressed: () => context.go('/books/${widget.bookId}'),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
        ),
        body: session.errorMessage != null
            ? Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Padding(
                    padding: const EdgeInsets.all(AppTokens.space6),
                    child: ShelfdInlineBanner(
                      kind: ShelfdBannerKind.error,
                      message: session.errorMessage!,
                    ),
                  ),
                ),
              )
            : Center(child: CircularProgressIndicator(color: c.accentPrimary)),
      );
    }

    final barTitle = session.mode == ReaderMode.pdf
        ? '${book.title} · p.${session.activePageNumber}'
        : (session.activeChapter?.title.isNotEmpty == true
            ? session.activeChapter!.title
            : book.title);
    final canReadAlong = book.canReadAlong || book.hasReadalong;

    Widget readerBody = session.isLoading
        ? Center(child: CircularProgressIndicator(color: c.accentPrimary))
        : switch (session.mode) {
      ReaderMode.reflowableEpub => ReflowableEpubReader(
          sessionArgs: _sessionArgs,
          session: session,
          preferences: prefs,
          book: book,
        ),
      ReaderMode.fixedLayoutEpub => FixedLayoutEpubReader(
          sessionArgs: _sessionArgs,
          session: session,
          book: book,
          spreadMode: _spreadMode,
          onToggleControls: () =>
              setState(() => _chromeVisible = !_chromeVisible),
        ),
      ReaderMode.pdf => book.hasPdf
          ? PdfDocumentReader(
              key: _pdfKey,
              sessionArgs: _sessionArgs,
              session: session,
              preferences: prefs,
              book: book,
              spreadMode: _pdfSpreadMode,
              onOutlineLoaded: (entries) {
                if (mounted) setState(() => _pdfOutline = entries);
              },
            )
          : const ShelfdEmptyState(
              icon: Icons.picture_as_pdf_outlined,
              title: 'No PDF File',
              message: 'This title does not have an attached PDF document.',
            ),
    };

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: c.background,
      endDrawer: _ReaderDrawer(
        book: book,
        session: session,
        pdfOutline: _pdfOutline,
        onSelectSpine: (chapterIdx) {
          Navigator.of(context).pop();
          unawaited(
            ref
                .read(readingSessionProvider(_sessionArgs).notifier)
                .goToChapter(chapterIdx),
          );
        },
        onSelectPdfPage: (page) {
          Navigator.of(context).pop();
          unawaited(_pdfKey.currentState?.goToPage(page));
        },
        onJumpBookmark: (bm) => _jumpToChapterOrPage(
          book,
          session,
          chapterId: bm.chapterId,
          pageNumber: bm.pageNumber,
        ),
        onDeleteBookmark: (id) => ref
            .read(bookDetailControllerProvider(widget.bookId).notifier)
            .deleteBookmark(id),
        onJumpHighlight: (h) => _jumpToChapterOrPage(
          book,
          session,
          chapterId: h.chapterId,
          pageNumber: h.pageNumber,
        ),
        onDeleteHighlight: (id) => ref
            .read(bookDetailControllerProvider(widget.bookId).notifier)
            .deleteHighlight(id),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_chromeVisible)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space1,
                  vertical: AppTokens.space1,
                ),
                decoration: BoxDecoration(
                  color: c.surface,
                  border: Border(bottom: BorderSide(color: c.subtleBorder)),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Back to book',
                      onPressed: () => context.go('/books/${widget.bookId}'),
                      icon: Icon(Icons.arrow_back_rounded, color: c.ink),
                    ),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          barTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ShelfdTypography.serif(17, color: c.ink),
                        ),
                      ),
                    ),
                    if (canReadAlong)
                      IconButton(
                        tooltip: 'Switch to Audiobook Player',
                        onPressed: () {
                          ref
                              .read(playbackControllerProvider.notifier)
                              .setPlaybackMode(AudioPlaybackMode.audiobook);
                          context.go('/books/${widget.bookId}/listen');
                        },
                        icon: Icon(
                          Icons.headphones_rounded,
                          color: c.accentPrimary,
                        ),
                      ),
                    if (pip.isSupported)
                      IconButton(
                        tooltip: 'Picture in Picture',
                        onPressed: () {
                          final pipNotifier =
                              ref.read(pipControllerProvider.notifier);
                          if (pip.isOpen) {
                            pipNotifier.close();
                          } else {
                            unawaited(pipNotifier.open());
                          }
                        },
                        icon: Icon(
                          pip.isOpen
                              ? Icons.picture_in_picture_rounded
                              : Icons.picture_in_picture_alt_rounded,
                          color: c.secondaryInk,
                        ),
                      ),
                    IconButton(
                      tooltip: 'Add bookmark',
                      onPressed: () => _openBookmarkDialog(book, session),
                      icon: Icon(
                        Icons.bookmark_add_outlined,
                        color: c.secondaryInk,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Reader appearance',
                      onPressed: () => _openAppearanceSheet(session),
                      icon: Icon(Icons.text_fields_rounded, color: c.secondaryInk),
                    ),
                    IconButton(
                      tooltip: 'Table of contents',
                      onPressed: () =>
                          _scaffoldKey.currentState?.openEndDrawer(),
                      icon: Icon(Icons.toc_rounded, color: c.secondaryInk),
                    ),
                  ],
                ),
              ),
            Expanded(child: readerBody),
            if (canReadAlong && _chromeVisible)
              _ReadalongTransportBar(
                book: book,
                playback: playback,
                formatDuration: _formatDuration,
                formatSpeed: _formatSpeed,
              ),
          ],
        ),
      ),
    );
  }
}

class _ReadalongTransportBar extends ConsumerWidget {
  final Book book;
  final PlaybackSessionState playback;
  final String Function(Duration) formatDuration;
  final String Function(double) formatSpeed;

  const _ReadalongTransportBar({
    required this.book,
    required this.playback,
    required this.formatDuration,
    required this.formatSpeed,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final notifier = ref.read(playbackControllerProvider.notifier);
    final clock = ref.watch(playbackClockProvider);
    final active = playback.book?.id == book.id &&
        playback.status != AudioPlaybackStatus.idle;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space4,
        vertical: AppTokens.space2,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: active
          ? ValueListenableBuilder<Duration>(
              valueListenable: clock,
              builder: (context, pos, _) {
                final durMs = playback.duration.inMilliseconds;
                final posMs = durMs > 0 ? pos.inMilliseconds.clamp(0, durMs) : 0;
                return Row(
                  children: [
                    IconButton(
                      tooltip: playback.isPlaying ? 'Pause' : 'Play',
                      onPressed: () => notifier.togglePlayPause(),
                      icon: Icon(
                        playback.isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                        color: c.accentPrimary,
                        size: 32,
                      ),
                    ),
                    Text(
                      formatDuration(Duration(milliseconds: posMs)),
                      style: ShelfdTypography.mono(11, color: c.secondaryInk),
                    ),
                    Expanded(
                      child: Slider(
                        value: durMs > 0 ? posMs.toDouble() : 0.0,
                        max: durMs > 0 ? durMs.toDouble() : 1.0,
                        activeColor: c.accentPrimary,
                        inactiveColor: c.border,
                        onChanged: durMs > 0
                            ? (v) =>
                                notifier.seek(Duration(milliseconds: v.round()))
                            : null,
                      ),
                    ),
                    Text(
                      formatDuration(playback.duration),
                      style: ShelfdTypography.mono(11, color: c.mutedInk),
                    ),
                    const SizedBox(width: AppTokens.space1),
                    TextButton(
                      onPressed: () => notifier.cycleSpeed(),
                      child: Text(
                        '${formatSpeed(playback.speed)}x',
                        style: ShelfdTypography.mono(11, color: c.ink),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Cast audio',
                      onPressed: () => CastDeviceSheet.show(context),
                      icon: Icon(
                        Icons.cast_rounded,
                        size: 18,
                        color: c.secondaryInk,
                      ),
                    ),
                  ],
                );
              },
            )
          : Row(
              children: [
                Icon(Icons.headphones_rounded, size: 18, color: c.accentPrimary),
                const SizedBox(width: AppTokens.space2),
                Expanded(
                  child: Text(
                    'Synchronized Read-Along available',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ShelfdTypography.sans(13, color: c.secondaryInk),
                  ),
                ),
                ShelfdPrimaryButton(
                  label: 'Start Read-Along',
                  icon: Icons.play_arrow_rounded,
                  onPressed: () => notifier.openOrSyncBook(
                    book,
                    mode: AudioPlaybackMode.readalong,
                    autoPlay: true,
                  ),
                ),
              ],
            ),
    );
  }
}

class _ReaderAppearanceSheet extends ConsumerWidget {
  final ReaderMode mode;
  final SpreadMode spreadMode;
  final PdfSpreadMode pdfSpreadMode;
  final ValueChanged<SpreadMode> onSpreadModeChanged;
  final ValueChanged<PdfSpreadMode> onPdfSpreadModeChanged;

  const _ReaderAppearanceSheet({
    required this.mode,
    required this.spreadMode,
    required this.pdfSpreadMode,
    required this.onSpreadModeChanged,
    required this.onPdfSpreadModeChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final prefs = ref.watch(readerPreferencesProvider);
    final notifier = ref.read(readerPreferencesProvider.notifier);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.space5),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Reader Appearance',
                style: ShelfdTypography.serif(22, color: c.ink),
              ),
              const SizedBox(height: AppTokens.space4),
              Text('PALETTE', style: ShelfdTypography.mono(10, color: c.mutedInk)),
              const SizedBox(height: AppTokens.space2),
              FilterPillsRow<ReadingPaletteMode>(
                options: const [
                  FilterPillOption(value: ReadingPaletteMode.bone, label: 'Bone'),
                  FilterPillOption(value: ReadingPaletteMode.sepia, label: 'Sepia'),
                  FilterPillOption(value: ReadingPaletteMode.dark, label: 'Dark'),
                ],
                selected: prefs.palette,
                onSelected: notifier.setPalette,
              ),
              const SizedBox(height: AppTokens.space4),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('FONT SIZE', style: ShelfdTypography.mono(10, color: c.mutedInk)),
                        Row(
                          children: [
                            IconButton(
                              tooltip: 'Decrease font size',
                              onPressed: () => notifier.setFontSize(prefs.fontSize - 1),
                              icon: const Icon(Icons.remove_rounded),
                            ),
                            Text('${prefs.fontSize.round()}px', style: ShelfdTypography.mono(13, color: c.ink)),
                            IconButton(
                              tooltip: 'Increase font size',
                              onPressed: () => notifier.setFontSize(prefs.fontSize + 1),
                              icon: const Icon(Icons.add_rounded),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('TYPEFACE', style: ShelfdTypography.mono(10, color: c.mutedInk)),
                      const SizedBox(height: AppTokens.space1),
                      FilterPillsRow<ReaderFontFamily>(
                        options: const [
                          FilterPillOption(value: ReaderFontFamily.serif, label: 'Serif'),
                          FilterPillOption(value: ReaderFontFamily.sans, label: 'Sans'),
                        ],
                        selected: prefs.fontFamily,
                        onSelected: notifier.setFontFamily,
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space3),
              Text('LINE HEIGHT (${prefs.lineHeight.toStringAsFixed(2)})', style: ShelfdTypography.mono(10, color: c.mutedInk)),
              Slider(
                value: prefs.lineHeight,
                min: 1.2,
                max: 2.2,
                divisions: 10,
                activeColor: c.accentPrimary,
                onChanged: notifier.setLineHeight,
              ),
              const SizedBox(height: AppTokens.space3),
              if (mode == ReaderMode.pdf) ...[
                Text('PDF COLOR MODE', style: ShelfdTypography.mono(10, color: c.mutedInk)),
                const SizedBox(height: AppTokens.space2),
                FilterPillsRow<PdfColorMode>(
                  options: const [
                    FilterPillOption(value: PdfColorMode.original, label: 'Original'),
                    FilterPillOption(value: PdfColorMode.sepia, label: 'Sepia'),
                    FilterPillOption(value: PdfColorMode.dark, label: 'Dark'),
                  ],
                  selected: prefs.pdfColorMode,
                  onSelected: notifier.setPdfColorMode,
                ),
                const SizedBox(height: AppTokens.space3),
                Text('PDF LAYOUT', style: ShelfdTypography.mono(10, color: c.mutedInk)),
                const SizedBox(height: AppTokens.space2),
                FilterPillsRow<PdfSpreadMode>(
                  options: const [
                    FilterPillOption(value: PdfSpreadMode.continuous, label: 'Continuous'),
                    FilterPillOption(value: PdfSpreadMode.singlePage, label: 'Single Page'),
                    FilterPillOption(value: PdfSpreadMode.facing, label: 'Facing'),
                  ],
                  selected: pdfSpreadMode,
                  onSelected: onPdfSpreadModeChanged,
                ),
              ],
              if (mode == ReaderMode.fixedLayoutEpub) ...[
                Text('SPREAD MODE', style: ShelfdTypography.mono(10, color: c.mutedInk)),
                const SizedBox(height: AppTokens.space2),
                FilterPillsRow<SpreadMode>(
                  options: const [
                    FilterPillOption(value: SpreadMode.auto, label: 'Auto'),
                    FilterPillOption(value: SpreadMode.twoPage, label: 'Two Page'),
                    FilterPillOption(value: SpreadMode.singlePage, label: 'Single Page'),
                  ],
                  selected: spreadMode,
                  onSelected: onSpreadModeChanged,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReaderDrawer extends StatelessWidget {
  final Book book;
  final ReadingSessionState session;
  final List<PdfOutlineEntry> pdfOutline;
  final ValueChanged<int> onSelectSpine;
  final ValueChanged<int> onSelectPdfPage;
  final ValueChanged<Bookmark> onJumpBookmark;
  final Future<void> Function(String) onDeleteBookmark;
  final ValueChanged<Highlight> onJumpHighlight;
  final Future<void> Function(String) onDeleteHighlight;

  const _ReaderDrawer({
    required this.book,
    required this.session,
    required this.pdfOutline,
    required this.onSelectSpine,
    required this.onSelectPdfPage,
    required this.onJumpBookmark,
    required this.onDeleteBookmark,
    required this.onJumpHighlight,
    required this.onDeleteHighlight,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final drawerWidth = (MediaQuery.sizeOf(context).width * 0.88).clamp(280.0, 380.0);
    return Drawer(
      width: drawerWidth,
      backgroundColor: c.surface,
      child: DefaultTabController(
        length: 3,
        child: SafeArea(
          child: Column(
            children: [
              TabBar(
                labelColor: c.accentPrimary,
                unselectedLabelColor: c.mutedInk,
                indicatorColor: c.accentPrimary,
                tabs: const [
                  Tab(text: 'Chapters'),
                  Tab(text: 'Bookmarks'),
                  Tab(text: 'Highlights'),
                ],
              ),
              Divider(color: c.subtleBorder, height: 1),
              Expanded(
                child: TabBarView(
                  children: [
                    session.mode == ReaderMode.pdf
                        ? PdfOutlineDrawer(
                            entries: pdfOutline,
                            currentPage: session.activePageNumber,
                            onSelectPage: onSelectPdfPage,
                          )
                        : _SpineChaptersList(
                            spine: book.spine,
                            activeChapterIndex: session.activeChapterIndex,
                            onSelectChapter: onSelectSpine,
                          ),
                    book.bookmarks.isEmpty
                        ? const ShelfdEmptyState(
                            icon: Icons.bookmark_border_rounded,
                            title: 'No Bookmarks',
                            message: 'Save a bookmark from the reader bar to return quickly.',
                          )
                        : ListView.separated(
                            itemCount: book.bookmarks.length,
                            separatorBuilder: (_, _) => Divider(color: c.subtleBorder, height: 1),
                            itemBuilder: (_, i) {
                              final bm = book.bookmarks[i];
                              return ListTile(
                                title: Text(bm.title, style: ShelfdTypography.sans(14, color: c.ink)),
                                subtitle: bm.pageNumber != null
                                    ? Text('Page ${bm.pageNumber}', style: ShelfdTypography.mono(11, color: c.mutedInk))
                                    : null,
                                onTap: () => onJumpBookmark(bm),
                                trailing: IconButton(
                                  tooltip: 'Delete bookmark',
                                  icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.mutedInk),
                                  onPressed: () => unawaited(onDeleteBookmark(bm.id)),
                                ),
                              );
                            },
                          ),
                    book.highlights.isEmpty
                        ? const ShelfdEmptyState(
                            icon: Icons.border_color_outlined,
                            title: 'No Highlights',
                            message: 'Select text while reading to create a highlight.',
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(AppTokens.space3),
                            itemCount: book.highlights.length,
                            separatorBuilder: (_, _) => const SizedBox(height: AppTokens.space2),
                            itemBuilder: (_, i) {
                              final h = book.highlights[i];
                              return Material(
                                color: resolveHighlightColor(h.tone, forCard: true, isDark: c.isDark),
                                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                                child: ListTile(
                                  title: Text(
                                    '"${h.selectedText}"',
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: ShelfdTypography.serif(14, color: c.ink),
                                  ),
                                  subtitle: h.pageNumber != null
                                      ? Text('Page ${h.pageNumber}', style: ShelfdTypography.mono(11, color: c.secondaryInk))
                                      : null,
                                  onTap: () => onJumpHighlight(h),
                                  trailing: IconButton(
                                    tooltip: 'Delete highlight',
                                    icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.secondaryInk),
                                    onPressed: () => unawaited(onDeleteHighlight(h.id)),
                                  ),
                                ),
                              );
                            },
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SpineChaptersList extends StatelessWidget {
  final List<SpineItem> spine;
  final int activeChapterIndex;
  final ValueChanged<int> onSelectChapter;

  const _SpineChaptersList({
    required this.spine,
    required this.activeChapterIndex,
    required this.onSelectChapter,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (spine.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.toc_rounded,
        title: 'No Chapters',
        message: 'No table of contents entries are available.',
      );
    }
    return ListView.separated(
      itemCount: spine.length,
      separatorBuilder: (_, _) => Divider(color: c.subtleBorder, height: 1),
      itemBuilder: (_, i) {
        final item = spine[i];
        final active = item.chapterIndex == activeChapterIndex;
        return Material(
          color: active ? c.accentContainer : Colors.transparent,
          child: ListTile(
            title: Text(
              item.title.trim().isNotEmpty
                  ? item.title.trim()
                  : 'Section ${item.chapterIndex}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ShelfdTypography.sans(
                14,
                color: active ? c.accentPrimary : c.ink,
                weight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            trailing: Text(
              '${item.chapterIndex}',
              style: ShelfdTypography.mono(
                11,
                color: active ? c.accentPrimary : c.mutedInk,
              ),
            ),
            onTap: () => onSelectChapter(item.chapterIndex),
          ),
        );
      },
    );
  }
}
