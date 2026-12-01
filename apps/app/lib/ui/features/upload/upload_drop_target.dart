import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../core/typography.dart';
import '../../state/providers.dart';
import 'directory_scanner.dart';

/// Helper to navigate to the dedicated Uploads & Ingestion page.
Future<void> pickAndUploadEpub(BuildContext context, WidgetRef ref) async {
  context.go('/uploads');
}

/// A wrapper widget that listens for drag-and-dropped EPUB files and displays
/// the Warm Editorial dashed drop target overlay when files hover over the app.
class ShelfdDropTarget extends ConsumerStatefulWidget {
  final Widget child;

  const ShelfdDropTarget({super.key, required this.child});

  @override
  ConsumerState<ShelfdDropTarget> createState() => _ShelfdDropTargetState();
}

class _ShelfdDropTargetState extends ConsumerState<ShelfdDropTarget> {
  bool _isDragging = false;

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);

    return DropTarget(
      onDragEntered: (_) => setState(() => _isDragging = true),
      onDragExited: (_) => setState(() => _isDragging = false),
      onDragDone: (details) async {
        setState(() => _isDragging = false);
        if (details.files.isEmpty) return;

        final droppedBooks = <PickedEpubFile>[];
        final droppedCovers = <PickedEpubFile>[];

        for (final item in details.files) {
          final path = item.path;
          if (path.isNotEmpty && isDirectoryPath(path)) {
            final nestedBooks = await scanPathForEpubs(path);
            droppedBooks.addAll(nestedBooks);
          } else if (isSupportedBook(item.name)) {
            droppedBooks.add(PickedEpubFile(
              name: item.name,
              path: item.path.isNotEmpty ? item.path : null,
              openRead: () => item.openRead(),
              length: () => item.length(),
              readBytes: () => item.readAsBytes(),
            ));
          } else if (isSupportedCover(item.name)) {
            droppedCovers.add(PickedEpubFile(
              name: item.name,
              path: item.path.isNotEmpty ? item.path : null,
              readBytes: () => item.readAsBytes(),
            ));
          }
        }

        final pickedList = matchLooseFilesWithCovers(droppedBooks, droppedCovers);

        if (pickedList.isEmpty) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('No valid ebook, PDF, or audiobook files detected in dropped items')),
            );
          }
          return;
        }

        if (context.mounted) {
          final count = await ref.read(uploadProvider.notifier).uploadEpubFiles(pickedList);
          if (context.mounted) {
            final snackColors = ShelfdColors.of(context);
            final currentPath = GoRouterState.of(context).uri.path;
            if (currentPath != '/uploads') {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Staged $count item(s) for review'),
                  backgroundColor: snackColors.ink,
                  action: SnackBarAction(
                    label: 'View in Uploads',
                    textColor: snackColors.accentPrimary,
                    onPressed: () => context.go('/uploads'),
                  ),
                ),
              );
            }
          }
        }
      },
      child: Stack(
        children: [
          widget.child,
          if (_isDragging)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: colors.isDark ? 0.65 : 0.45),
                padding: const EdgeInsets.all(AppTokens.space24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Container(
                      padding: const EdgeInsets.all(AppTokens.space32),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
                        border: Border.all(
                          color: colors.accentPrimary,
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: colors.cardShadowColor,
                            blurRadius: 24,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 64,
                            height: 64,
                            decoration: BoxDecoration(
                              color: colors.containerLow,
                              shape: BoxShape.circle,
                              border: Border.all(color: colors.border),
                            ),
                            child: Icon(
                              Icons.cloud_upload_outlined,
                              size: 32,
                              color: colors.accentPrimary,
                            ),
                          ),
                          const SizedBox(height: AppTokens.space16),
                          Text(
                            'Drop books, PDFs, or audiobooks anywhere to upload',
                            textAlign: TextAlign.center,
                            style: AppTypography.titleSerif(
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                          const SizedBox(height: AppTokens.space8),
                          Text(
                            'Supports .epub, .pdf, .m4b, .mp3, .m4a, and .flac formats. Folders and sibling cover art are detected automatically.',
                            textAlign: TextAlign.center,
                            style: AppTypography.bodySans(
                              fontSize: 13,
                              color: colors.mutedInk,
                            ),
                          ),
                          const SizedBox(height: AppTokens.space20),
                          Wrap(
                            spacing: AppTokens.space8,
                            runSpacing: AppTokens.space8,
                            alignment: WrapAlignment.center,
                            children: const [
                              _FormatBadge(label: '.EPUB'),
                              _FormatBadge(label: '.PDF'),
                              _FormatBadge(label: '.M4B'),
                              _FormatBadge(label: '.MP3'),
                              _FormatBadge(label: '.M4A'),
                              _FormatBadge(label: '.FLAC'),
                            ],
                          ),
                          const SizedBox(height: AppTokens.space24),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: colors.ink,
                              side: BorderSide(color: colors.border),
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppTokens.space20,
                                vertical: AppTokens.space12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                              ),
                            ),
                            onPressed: () {
                              setState(() => _isDragging = false);
                              pickAndUploadEpub(context, ref);
                            },
                            icon: const Icon(Icons.folder_open_rounded, size: 18),
                            label: Text(
                              'Browse Local Files',
                              style: AppTypography.bodySans(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: colors.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FormatBadge extends StatelessWidget {
  final String label;

  const _FormatBadge({required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space8,
        vertical: AppTokens.space4,
      ),
      decoration: BoxDecoration(
        color: colors.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        label,
        style: AppTypography.mono(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colors.secondaryInk,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}
