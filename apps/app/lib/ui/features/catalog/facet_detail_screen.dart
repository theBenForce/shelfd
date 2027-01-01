import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/book.dart';
import '../../../domain/catalog.dart';
import '../../../platform/files/book_file_picker.dart';
import '../../../state/catalog_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'catalog_screen.dart';

class FacetDetailScreen extends ConsumerWidget {
  final FacetKind kind;
  final String facetId;
  final Widget Function(
    BuildContext context,
    CatalogFacet facet,
    List<Book> books,
  )? seriesActionsBuilder;

  const FacetDetailScreen({
    super.key,
    required this.kind,
    required this.facetId,
    this.seriesActionsBuilder,
  });

  String get _kindLabel => switch (kind) {
        FacetKind.series => 'Series',
        FacetKind.author => 'Author',
        FacetKind.genre => 'Genre',
        FacetKind.topic => 'Topic',
      };

  Future<void> _uploadAuthorPhoto(BuildContext context, WidgetRef ref) async {
    final file = await pickSingleFile(
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (file == null || !context.mounted) return;
    final bytes = file.bytes ?? await file.readBytes?.call();
    if (bytes == null || bytes.isEmpty) {
      if (context.mounted) {
        showShelfdToast(
          context,
          'Could not read the selected image file.',
          kind: ShelfdBannerKind.error,
        );
      }
      return;
    }
    try {
      await ref.read(catalogApiProvider).uploadAuthorPhoto(
            facetId,
            bytes: bytes,
            filename: file.name,
          );
      ref.invalidate(facetDetailProvider((kind: kind, id: facetId)));
      if (context.mounted) {
        showShelfdToast(
          context,
          'Author photo updated.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (context.mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    }
  }

  String _formatSequence(double seq) {
    final formatted =
        seq == seq.roundToDouble() ? seq.toInt().toString() : seq.toString();
    return 'Book $formatted';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);
    final args = (kind: kind, id: facetId);
    final detailAsync = ref.watch(facetDetailProvider(args));

    final backButton = IconButton(
      tooltip: 'Back to library',
      onPressed: () => context.go('/books'),
      icon: Icon(Icons.arrow_back_rounded, color: c.ink),
    );

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop
          ? null
          : ShelfdTopBar(
              title: detailAsync.value?.facet.name ?? _kindLabel,
              leading: backButton,
            ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppTokens.maxLibraryWidth),
          child: detailAsync.when(
            loading: () => Center(
              child: CircularProgressIndicator(color: c.accentPrimary),
            ),
            error: (err, _) => Padding(
              padding: EdgeInsets.all(pad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (desktop) ...[
                    Align(alignment: Alignment.centerLeft, child: backButton),
                    const SizedBox(height: AppTokens.space4),
                  ],
                  ShelfdInlineBanner(
                    kind: ShelfdBannerKind.error,
                    message: err.toString(),
                    action: TextButton(
                      onPressed: () => ref.invalidate(facetDetailProvider(args)),
                      child: const Text('Retry'),
                    ),
                  ),
                ],
              ),
            ),
            data: (data) => _buildContent(context, ref, data, pad, desktop, backButton),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    WidgetRef ref,
    FacetDetailData data,
    double pad,
    bool desktop,
    Widget backButton,
  ) {
    final c = context.colors;
    final count =
        data.books.isNotEmpty ? data.books.length : data.facet.bookCount;
    final countLabel = count == 1 ? '1 Book' : '$count Books';

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, AppTokens.space5),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (desktop) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: backButton,
                  ),
                  const SizedBox(height: AppTokens.space3),
                ],
                ShelfdSectionCard(
                  padding: const EdgeInsets.all(AppTokens.space5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (kind == FacetKind.author) ...[
                        _buildAuthorPortrait(data.facet),
                        const SizedBox(width: AppTokens.space4),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: AppTokens.space2,
                              runSpacing: AppTokens.space1,
                              children: [
                                StatusBadge(
                                  label: _kindLabel,
                                  kind: ShelfdBannerKind.info,
                                ),
                                StatusBadge(
                                  label: countLabel,
                                  kind: ShelfdBannerKind.info,
                                ),
                              ],
                            ),
                            const SizedBox(height: AppTokens.space2),
                            Semantics(
                              header: true,
                              child: Text(
                                data.facet.name,
                                style: ShelfdTypography.serif(
                                  desktop ? 28 : 24,
                                  color: c.ink,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                            if (kind == FacetKind.author) ...[
                              const SizedBox(height: AppTokens.space3),
                              ShelfdSecondaryButton(
                                label: 'Upload Photo',
                                icon: Icons.photo_camera_outlined,
                                onPressed: () => _uploadAuthorPhoto(context, ref),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (kind == FacetKind.series && seriesActionsBuilder != null) ...[
                  const SizedBox(height: AppTokens.space4),
                  seriesActionsBuilder!(context, data.facet, data.books),
                ],
              ],
            ),
          ),
        ),
        if (data.books.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: ShelfdEmptyState(
              icon: Icons.menu_book_outlined,
              title: 'No books found',
              message:
                  'No books are linked to this ${_kindLabel.toLowerCase()} yet.',
              action: ShelfdSecondaryButton(
                label: 'Back to Library',
                onPressed: () => context.go('/books'),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: SliverLayoutBuilder(
              builder: (context, constraints) {
                const spacing = AppTokens.space4;
                const runSpacing = AppTokens.space5;
                final w = constraints.crossAxisExtent;
                final target = w < AppTokens.tabletBreakpoint ? 156.0 : 184.0;
                final cols = math.max(2, (w / target).floor());
                final tileW = (w - spacing * (cols - 1)) / cols;
                final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final mainExtent =
                    tileW * 1.5 + math.max(118.0, 118.0 * textScale);

                return SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: spacing,
                    mainAxisSpacing: runSpacing,
                    mainAxisExtent: mainExtent,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final book = data.books[index];
                      final seq = book.seriesSequence;
                      return CatalogBookCard(
                        book: book,
                        badgeLabel: (kind == FacetKind.series && seq != null)
                            ? _formatSequence(seq)
                            : null,
                      );
                    },
                    childCount: data.books.length,
                  ),
                );
              },
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: AppTokens.space8)),
      ],
    );
  }

  Widget _buildAuthorPortrait(CatalogFacet facet) {
    if (facet.imageUrl != null && facet.imageUrl!.isNotEmpty) {
      return ClipOval(
        child: ShelfdAuthenticatedImage(
          url: facet.imageUrl,
          width: 72,
          height: 72,
          fallback: AuthorAvatar(name: facet.name, size: 72),
        ),
      );
    }
    return AuthorAvatar(name: facet.name, size: 72);
  }
}
