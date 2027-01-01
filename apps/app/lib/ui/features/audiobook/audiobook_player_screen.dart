import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/book.dart';
import '../../../domain/playback.dart';
import '../../../state/book_detail_controller.dart';
import '../../../state/cast_controller.dart';
import '../../../state/playback_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'cast_device_sheet.dart';

class AudiobookPlayerScreen extends ConsumerStatefulWidget {
  final String bookId;

  const AudiobookPlayerScreen({super.key, required this.bookId});

  @override
  ConsumerState<AudiobookPlayerScreen> createState() =>
      _AudiobookPlayerScreenState();
}

class _AudiobookPlayerScreenState extends ConsumerState<AudiobookPlayerScreen> {
  bool _syncedForBook = false;

  @override
  void didUpdateWidget(covariant AudiobookPlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != widget.bookId) {
      _syncedForBook = false;
    }
  }

  void _maybeInitPlayback(Book book) {
    if (_syncedForBook) return;
    _syncedForBook = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final playback = ref.read(playbackControllerProvider);
      final notifier = ref.read(playbackControllerProvider.notifier);
      if (playback.book?.id != widget.bookId ||
          playback.status == AudioPlaybackStatus.idle) {
        unawaited(
          notifier.openOrSyncBook(
            book,
            autoPlay: true,
            mode: AudioPlaybackMode.audiobook,
          ),
        );
      } else if (playback.mode != AudioPlaybackMode.audiobook) {
        notifier.setPlaybackMode(AudioPlaybackMode.audiobook);
      }
    });
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final hours = total ~/ 3600;
    final mins = (total % 3600) ~/ 60;
    final secs = total % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return hours > 0 ? '${two(hours)}:${two(mins)}:${two(secs)}' : '${two(mins)}:${two(secs)}';
  }

  String _formatSpeed(double speed) =>
      speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';

  void _showSleepTimerSheet(BuildContext context, PlaybackSessionState playback) {
    final c = context.colors;
    final notifier = ref.read(playbackControllerProvider.notifier);
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Sleep Timer',
                style: ShelfdTypography.serif(22, color: c.ink),
              ),
              const SizedBox(height: AppTokens.space3),
              for (final option in SleepTimerOption.values)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    option.label,
                    style: ShelfdTypography.sans(
                      15,
                      color: playback.sleepTimer.option == option
                          ? c.accentPrimary
                          : c.ink,
                      weight: playback.sleepTimer.option == option
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  trailing: playback.sleepTimer.option == option
                      ? Icon(Icons.check_rounded, color: c.accentPrimary)
                      : null,
                  onTap: () {
                    notifier.setSleepTimer(option);
                    Navigator.of(sheetCtx).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final detail = ref.watch(bookDetailControllerProvider(widget.bookId));
    final playback = ref.watch(playbackControllerProvider);
    final cast = ref.watch(castControllerProvider);
    final clock = ref.watch(playbackClockProvider);
    final book = detail.book ??
        (playback.book?.id == widget.bookId ? playback.book : null);

    if (book != null) {
      _maybeInitPlayback(book);
    }

    if (book == null) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Minimize Player',
            onPressed: () => context.go('/books/${widget.bookId}'),
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
        ),
        body: detail.errorMessage != null
            ? Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Padding(
                    padding: const EdgeInsets.all(AppTokens.space6),
                    child: ShelfdInlineBanner(
                      kind: ShelfdBannerKind.error,
                      message: detail.errorMessage!,
                    ),
                  ),
                ),
              )
            : Center(child: CircularProgressIndicator(color: c.accentPrimary)),
      );
    }

    final notifier = ref.read(playbackControllerProvider.notifier);
    final chapters = playback.book?.id == widget.bookId &&
            playback.chapters.isNotEmpty
        ? playback.chapters
        : book.audioChapters;
    final canReadAlong = book.canReadAlong || book.hasReadalong;
    final isCurrentBook = playback.book?.id == widget.bookId;

    Widget buildArtworkAndControls() {
      return ValueListenableBuilder<Duration>(
        valueListenable: clock,
        builder: (context, rawPos, _) {
          final pos = isCurrentBook ? rawPos : Duration.zero;
          final dur = isCurrentBook && playback.duration > Duration.zero
              ? playback.duration
              : Duration(milliseconds: ((book.durationSeconds ?? 0) * 1000).round());
          final durMs = dur.inMilliseconds;
          final posMs = durMs > 0 ? pos.inMilliseconds.clamp(0, durMs) : 0;
          final remaining =
              durMs > posMs ? Duration(milliseconds: durMs - posMs) : Duration.zero;
          final activeChapter = isCurrentBook ? playback.activeChapterAt(pos) : null;

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canReadAlong) ...[
                Container(
                  padding: const EdgeInsets.all(AppTokens.space1),
                  decoration: BoxDecoration(
                    color: c.containerLow,
                    borderRadius: BorderRadius.circular(AppTokens.radiusPill),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ModePillButton(
                        label: 'Audiobook',
                        selected: true,
                        onPressed: () {},
                      ),
                      _ModePillButton(
                        label: 'Read-Along',
                        selected: false,
                        onPressed: () {
                          notifier.setPlaybackMode(AudioPlaybackMode.readalong);
                          context.go('/books/${widget.bookId}/read');
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppTokens.space6),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: TactileBookCover(
                  book: book,
                  aspectRatio: 1,
                  borderRadius: AppTokens.radiusLg,
                  showProgress: false,
                ),
              ),
              const SizedBox(height: AppTokens.space5),
              if (playback.isCasting && isCurrentBook) ...[
                StatusBadge(
                  label: 'CASTING · ${playback.castDeviceName ?? 'DEVICE'}',
                  kind: ShelfdBannerKind.success,
                ),
                const SizedBox(height: AppTokens.space2),
              ],
              Text(
                book.title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ShelfdTypography.serif(24, color: c.ink, height: 1.2),
              ),
              const SizedBox(height: AppTokens.space1),
              Text(
                book.authorDisplay,
                textAlign: TextAlign.center,
                style: ShelfdTypography.sans(14, color: c.mutedInk),
              ),
              if (activeChapter != null && activeChapter.title.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space2),
                Text(
                  activeChapter.title,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ShelfdTypography.sans(
                    13,
                    color: c.accentPrimary,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: AppTokens.space5),
              Slider(
                value: durMs > 0 ? posMs.toDouble() : 0.0,
                max: durMs > 0 ? durMs.toDouble() : 1.0,
                activeColor: c.accentPrimary,
                inactiveColor: c.border,
                onChanged: durMs > 0
                    ? (v) => notifier.seek(Duration(milliseconds: v.round()))
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppTokens.space2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _formatDuration(Duration(milliseconds: posMs)),
                      style: ShelfdTypography.mono(12, color: c.secondaryInk),
                    ),
                    Text(
                      durMs > 0
                          ? '-${_formatDuration(remaining)} / ${_formatDuration(dur)}'
                          : '00:00',
                      style: ShelfdTypography.mono(12, color: c.mutedInk),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppTokens.space4),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppTokens.space2,
                runSpacing: AppTokens.space2,
                children: [
                  IconButton(
                    tooltip: 'Previous chapter',
                    onPressed: chapters.isNotEmpty
                        ? () => notifier.skipChapter(-1)
                        : null,
                    iconSize: 28,
                    icon: Icon(Icons.skip_previous_rounded, color: c.ink),
                  ),
                  IconButton(
                    tooltip: 'Skip back 15 seconds',
                    onPressed: () =>
                        notifier.skipBy(const Duration(seconds: -15)),
                    iconSize: 30,
                    icon: Icon(Icons.replay_10_rounded, color: c.ink),
                  ),
                  SizedBox(
                    width: 64,
                    height: 64,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.accentPrimary,
                        shape: BoxShape.circle,
                      ),
                      child: IconButton(
                        tooltip: isCurrentBook && playback.isPlaying
                            ? 'Pause'
                            : 'Play',
                        onPressed: () => notifier.togglePlayPause(),
                        icon: isCurrentBook && playback.isLoading
                            ? SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: c.isDark
                                      ? ShelfdColors.dark.background
                                      : ShelfdColors.bone.surface,
                                ),
                              )
                            : Icon(
                                isCurrentBook && playback.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 34,
                                color: c.isDark
                                    ? ShelfdColors.dark.background
                                    : ShelfdColors.bone.surface,
                              ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Skip forward 30 seconds',
                    onPressed: () =>
                        notifier.skipBy(const Duration(seconds: 30)),
                    iconSize: 30,
                    icon: Icon(Icons.forward_30_rounded, color: c.ink),
                  ),
                  IconButton(
                    tooltip: 'Next chapter',
                    onPressed: chapters.isNotEmpty
                        ? () => notifier.skipChapter(1)
                        : null,
                    iconSize: 28,
                    icon: Icon(Icons.skip_next_rounded, color: c.ink),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space3),
              Wrap(
                spacing: AppTokens.space3,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: () => notifier.cycleSpeed(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.ink,
                      side: BorderSide(color: c.border),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTokens.radiusPill),
                      ),
                    ),
                    child: Text(
                      '${_formatSpeed(playback.speed)}x',
                      style: ShelfdTypography.mono(12, color: c.ink),
                    ),
                  ),
                  if (playback.sleepTimer.isActive)
                    StatusBadge(
                      label: playback.sleepTimer.remaining != null
                          ? 'SLEEP ${_formatDuration(playback.sleepTimer.remaining!)}'
                          : 'SLEEP: CHAPTER END',
                      kind: ShelfdBannerKind.warning,
                    ),
                ],
              ),
            ],
          );
        },
      );
    }

    Widget buildChapterList() {
      if (chapters.isEmpty) {
        return const ShelfdEmptyState(
          icon: Icons.format_list_bulleted_rounded,
          title: 'No Chapters',
          message: 'This audiobook streams as a single continuous track.',
        );
      }
      return ValueListenableBuilder<Duration>(
        valueListenable: clock,
        builder: (context, pos, _) {
          final active = isCurrentBook ? playback.activeChapterAt(pos) : null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: AppTokens.space3),
                child: Text(
                  'CHAPTERS (${chapters.length})',
                  style: ShelfdTypography.mono(
                    11,
                    color: c.mutedInk,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                  border: Border.all(color: c.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: chapters.length,
                  separatorBuilder: (_, _) =>
                      Divider(color: c.subtleBorder, height: 1),
                  itemBuilder: (context, i) {
                    final ch = chapters[i];
                    final isActive = active?.id == ch.id && ch.id.isNotEmpty;
                    return Material(
                      color: isActive ? c.accentContainer : Colors.transparent,
                      child: ListTile(
                        title: Text(
                          ch.title.isNotEmpty
                              ? ch.title
                              : 'Chapter ${ch.chapterIndex}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ShelfdTypography.sans(
                            14,
                            color: isActive ? c.accentPrimary : c.ink,
                            weight:
                                isActive ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                        trailing: Text(
                          _formatDuration(
                            Duration(
                              milliseconds: (ch.startOffsetSec * 1000).round(),
                            ),
                          ),
                          style: ShelfdTypography.mono(
                            11,
                            color: isActive ? c.accentPrimary : c.mutedInk,
                          ),
                        ),
                        onTap: () => notifier.seek(
                          Duration(
                            milliseconds: (ch.startOffsetSec * 1000).round(),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.space2,
                vertical: AppTokens.space2,
              ),
              decoration: BoxDecoration(
                color: c.background,
                border: Border(bottom: BorderSide(color: c.subtleBorder)),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Minimize Player',
                    onPressed: () => context.go('/books/${widget.bookId}'),
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: c.ink,
                    ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      label: 'PLAYING AUDIOBOOK ${book.title}',
                      excludeSemantics: true,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'PLAYING AUDIOBOOK',
                            style: ShelfdTypography.mono(
                              10,
                              color: c.accentPrimary,
                              weight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ShelfdTypography.serif(15, color: c.ink),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cast audio',
                    onPressed: () => CastDeviceSheet.show(context),
                    icon: Icon(
                      cast.isConnected
                          ? Icons.cast_connected_rounded
                          : Icons.cast_rounded,
                      color: cast.isConnected
                          ? c.accentPrimary
                          : c.secondaryInk,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Sleep timer',
                    onPressed: () => _showSleepTimerSheet(context, playback),
                    icon: Icon(
                      playback.sleepTimer.isActive
                          ? Icons.bedtime_rounded
                          : Icons.bedtime_outlined,
                      color: playback.sleepTimer.isActive
                          ? c.accentPrimary
                          : c.secondaryInk,
                    ),
                  ),
                ],
              ),
            ),
            if (playback.errorMessage != null && isCurrentBook)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.space5,
                  AppTokens.space3,
                  AppTokens.space5,
                  0,
                ),
                child: ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: playback.errorMessage!,
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 900;
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(AppTokens.space6),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: AppTokens.maxWorkspaceWidth,
                        ),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 5,
                                    child: buildArtworkAndControls(),
                                  ),
                                  const SizedBox(width: AppTokens.space8),
                                  Expanded(
                                    flex: 4,
                                    child: buildChapterList(),
                                  ),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  buildArtworkAndControls(),
                                  const SizedBox(height: AppTokens.space8),
                                  buildChapterList(),
                                ],
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModePillButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  const _ModePillButton({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        backgroundColor: selected ? c.accentPrimary : Colors.transparent,
        foregroundColor: selected
            ? (c.isDark
                ? ShelfdColors.dark.background
                : ShelfdColors.bone.surface)
            : c.secondaryInk,
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space4,
          vertical: AppTokens.space2,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusPill),
        ),
        textStyle: ShelfdTypography.sans(
          13,
          weight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
      child: Text(label),
    );
  }
}
