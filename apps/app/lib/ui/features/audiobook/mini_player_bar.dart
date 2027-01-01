import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/playback.dart';
import '../../../state/playback_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class MiniPlayerBar extends ConsumerWidget {
  const MiniPlayerBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackControllerProvider);
    final book = playback.book;
    if (!playback.hasBook || book == null) {
      return const SizedBox.shrink();
    }

    final c = context.colors;
    final notifier = ref.read(playbackControllerProvider.notifier);
    final clock = ref.watch(playbackClockProvider);
    final isReadalong = playback.mode == AudioPlaybackMode.readalong;
    final canToggleMode = playback.hasReadalong || book.canReadAlong;
    final activeChapter = playback.activeChapterAt(clock.value);
    final subtitle = activeChapter != null && activeChapter.title.isNotEmpty
        ? activeChapter.title
        : (playback.isCasting && playback.castDeviceName != null
            ? 'Casting to ${playback.castDeviceName}'
            : book.authorDisplay);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<Duration>(
              valueListenable: clock,
              builder: (context, pos, _) {
                final totalMs = playback.duration.inMilliseconds;
                final ratio = totalMs > 0
                    ? (pos.inMilliseconds / totalMs).clamp(0.0, 1.0)
                    : 0.0;
                return SizedBox(
                  height: 2,
                  width: double.infinity,
                  child: ColoredBox(
                    color: c.subtleBorder,
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio,
                      child: ColoredBox(color: c.accentPrimary),
                    ),
                  ),
                );
              },
            ),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => context.go(
                  isReadalong
                      ? '/books/${book.id}/read'
                      : '/books/${book.id}/listen',
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.space3,
                    vertical: AppTokens.space2,
                  ),
                  child: Row(
                    children: [
                      ExcludeSemantics(
                        child: SizedBox(
                          width: 40,
                          height: 48,
                          child: TactileBookCover(
                            book: book,
                            aspectRatio: 40 / 48,
                            borderRadius: AppTokens.radiusSm,
                            showProgress: false,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.space3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              book.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ShelfdTypography.serif(
                                15,
                                color: c.ink,
                              ),
                            ),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ShelfdTypography.sans(
                                12,
                                color: c.mutedInk,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppTokens.space2),
                      IconButton(
                        tooltip: playback.isPlaying ? 'Pause' : 'Play',
                        onPressed: () => notifier.togglePlayPause(),
                        icon: playback.isLoading
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: c.accentPrimary,
                                ),
                              )
                            : Icon(
                                playback.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: c.accentPrimary,
                              ),
                      ),
                      if (canToggleMode)
                        IconButton(
                          tooltip: isReadalong
                              ? 'Switch to Audiobook'
                              : 'Switch to Read-Along',
                          onPressed: () {
                            final nextMode = isReadalong
                                ? AudioPlaybackMode.audiobook
                                : AudioPlaybackMode.readalong;
                            notifier.setPlaybackMode(nextMode);
                            context.go(
                              isReadalong
                                  ? '/books/${book.id}/listen'
                                  : '/books/${book.id}/read',
                            );
                          },
                          icon: Icon(
                            isReadalong
                                ? Icons.headphones_rounded
                                : Icons.menu_book_rounded,
                            color: c.secondaryInk,
                          ),
                        ),
                      IconButton(
                        tooltip: 'Close player',
                        onPressed: () => notifier.stopAndClear(),
                        icon: Icon(Icons.close_rounded, color: c.mutedInk),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
