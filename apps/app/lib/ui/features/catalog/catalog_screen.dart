import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/book.dart';
import '../../../domain/catalog.dart';
import '../../../state/activity_controller.dart';
import '../../../state/catalog_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/shell.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class CatalogScreen extends ConsumerStatefulWidget {
  const CatalogScreen({super.key});

  @override
  ConsumerState<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends ConsumerState<CatalogScreen> {
  late final TextEditingController _searchController;
  final _searchFocusNode = FocusNode();
  Timer? _debounce;

  static const _filterOptions = <FilterPillOption<CatalogFilterTab>>[
    FilterPillOption(value: CatalogFilterTab.all, label: 'All Books'),
    FilterPillOption(value: CatalogFilterTab.unread, label: 'Unread'),
    FilterPillOption(value: CatalogFilterTab.series, label: 'Series'),
    FilterPillOption(value: CatalogFilterTab.authors, label: 'Authors'),
    FilterPillOption(value: CatalogFilterTab.genres, label: 'Genres'),
    FilterPillOption(value: CatalogFilterTab.topics, label: 'Topics'),
  ];

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(text: ref.read(catalogControllerProvider).searchQuery);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) unawaited(ref.read(catalogControllerProvider.notifier).setSearchQuery(value));
    });
  }

  void _submitSearch(String value) {
    _debounce?.cancel();
    unawaited(ref.read(catalogControllerProvider.notifier).setSearchQuery(value));
  }

  void _clearSearch() {
    _debounce?.cancel();
    _searchController.clear();
    setState(() {});
    unawaited(ref.read(catalogControllerProvider.notifier).setSearchQuery(''));
  }

  Future<void> _triggerScan() async {
    try {
      await ref.read(activityControllerProvider.notifier).triggerScan();
      if (mounted) showShelfdToast(context, 'Library scan started.', kind: ShelfdBannerKind.success);
    } catch (e) {
      if (mounted) showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    final state = ref.read(catalogControllerProvider);
    final isBookTab = state.activeTab == CatalogFilterTab.all || state.activeTab == CatalogFilterTab.unread;
    if (isBookTab && state.hasMore && !state.isLoading && !state.isLoadingMore &&
        notification.metrics.pixels >= notification.metrics.maxScrollExtent - 300) {
      unawaited(ref.read(catalogControllerProvider.notifier).loadMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);
    final session = ref.watch(authSessionProvider);
    final state = ref.watch(catalogControllerProvider);
    final activity = ref.watch(activityControllerProvider);
    final isBookTab = state.activeTab == CatalogFilterTab.all || state.activeTab == CatalogFilterTab.unread;
    final bookCount = state.activeTab == CatalogFilterTab.unread
        ? state.filteredBooks.length
        : (state.totalBooks > 0 ? state.totalBooks : state.books.length);
    final countLabel = bookCount == 1 ? '1 Book' : '$bookCount Books';

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop
          ? null
          : ShelfdTopBar(
              title: 'Library',
              connectionOnline: !session.offline,
              onSearchTap: () => _searchFocusNode.requestFocus(),
              actions: [
                IconButton(
                  tooltip: 'Upload EPUB',
                  onPressed: () => context.go('/uploads'),
                  icon: Icon(Icons.upload_file_rounded, color: c.secondaryInk),
                ),
                IconButton(
                  tooltip: activity.isScanning ? 'Scanning library...' : 'Rescan Library',
                  onPressed: activity.isScanning ? null : _triggerScan,
                  icon: activity.isScanning
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: c.accentPrimary),
                        )
                      : Icon(Icons.sync_rounded, color: c.secondaryInk),
                ),
                const BackgroundTasksButton(),
              ],
            ),
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: RefreshIndicator(
          color: c.accentPrimary,
          onRefresh: () => ref.read(catalogControllerProvider.notifier).refresh(),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: AppTokens.maxLibraryWidth),
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, pad, pad, AppTokens.space4),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (desktop) ...[
                            ShelfdPageHeader(
                              title: 'Library',
                              subtitle: countLabel,
                              trailing: Wrap(
                                spacing: AppTokens.space3,
                                runSpacing: AppTokens.space2,
                                children: [
                                  ShelfdSecondaryButton(
                                    label: activity.isScanning ? 'Scanning...' : 'Rescan Library',
                                    icon: Icons.sync_rounded,
                                    onPressed: activity.isScanning ? null : _triggerScan,
                                  ),
                                  ShelfdPrimaryButton(
                                    label: 'Upload EPUB',
                                    icon: Icons.upload_file_rounded,
                                    onPressed: () => context.go('/uploads'),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: AppTokens.space5),
                          ],
                          TextField(
                            controller: _searchController,
                            focusNode: _searchFocusNode,
                            onChanged: _onSearchChanged,
                            onSubmitted: _submitSearch,
                            textInputAction: TextInputAction.search,
                            style: ShelfdTypography.sans(14, color: c.ink),
                            decoration: InputDecoration(
                              hintText: 'Search title, author:, genre:, topic:',
                              prefixIcon: Icon(Icons.search_rounded, size: 20, color: c.mutedInk),
                              suffixIcon: _searchController.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: 'Clear search',
                                      onPressed: _clearSearch,
                                      icon: Icon(Icons.close_rounded, size: 18, color: c.secondaryInk),
                                    ),
                            ),
                          ),
                          const SizedBox(height: AppTokens.space3),
                          Row(
                            children: [
                              Expanded(
                                child: FilterPillsRow<CatalogFilterTab>(
                                  options: _filterOptions,
                                  selected: state.activeTab,
                                  onSelected: (tab) => ref.read(catalogControllerProvider.notifier).setTab(tab),
                                ),
                              ),
                              if (!desktop) ...[
                                const SizedBox(width: AppTokens.space3),
                                Text(countLabel, style: ShelfdTypography.mono(11, color: c.mutedInk)),
                              ],
                            ],
                          ),
                          if (state.errorMessage != null) ...[
                            const SizedBox(height: AppTokens.space4),
                            ShelfdInlineBanner(
                              kind: ShelfdBannerKind.error,
                              message: state.errorMessage!,
                              action: TextButton(
                                onPressed: () => ref.read(catalogControllerProvider.notifier).refresh(),
                                child: const Text('Retry'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  ..._buildContentSlivers(context, state, pad, isBookTab),
                  if (isBookTab && state.isLoadingMore)
                    SliverPadding(
                      padding: const EdgeInsets.only(bottom: AppTokens.space8),
                      sliver: SliverToBoxAdapter(
                        child: Center(
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2, color: c.accentPrimary),
                          ),
                        ),
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: AppTokens.space8)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildContentSlivers(BuildContext context, CatalogState state, double pad, bool isBookTab) {
    final c = context.colors;
    if (state.isLoading && state.books.isEmpty) {
      return [SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator(color: c.accentPrimary)))];
    }
    if (isBookTab) {
      final filtered = state.filteredBooks;
      if (filtered.isEmpty) {
        final hasQuery = state.searchQuery.trim().isNotEmpty;
        final unread = state.activeTab == CatalogFilterTab.unread;
        return [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ShelfdEmptyState(
              icon: hasQuery ? Icons.search_off_rounded : Icons.menu_book_outlined,
              title: hasQuery ? 'No matching books' : (unread ? 'All caught up' : 'Your library is empty'),
              message: hasQuery
                  ? 'Try adjusting your search or clearing active filters.'
                  : (unread
                      ? 'Every loaded book in your library has been finished.'
                      : 'Upload an EPUB, PDF, or audiobook to get started.'),
              action: hasQuery
                  ? ShelfdSecondaryButton(label: 'Clear Search', onPressed: _clearSearch)
                  : ShelfdPrimaryButton(label: 'Upload EPUB', icon: Icons.upload_file_rounded, onPressed: () => context.go('/uploads')),
            ),
          ),
        ];
      }
      final items = groupBooksIntoStacks(filtered);
      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              const spacing = AppTokens.space4;
              final w = constraints.crossAxisExtent;
              final cols = math.max(2, (w / (w < AppTokens.tabletBreakpoint ? 156.0 : 184.0)).floor());
              final tileW = (w - spacing * (cols - 1)) / cols;
              final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
              return SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: AppTokens.space5,
                  mainAxisExtent: tileW * 1.5 + math.max(118.0, 118.0 * textScale),
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => switch (items[index]) {
                    SeriesStackGridItem(:final series, :final books) => _SeriesStackCard(series: series, books: books),
                    SingleBookGridItem(:final book) => CatalogBookCard(book: book),
                  },
                  childCount: items.length,
                ),
              );
            },
          ),
        ),
      ];
    }
    final facets = switch (state.activeTab) {
      CatalogFilterTab.series => state.series.map(CatalogFacet.fromSeries).toList(growable: false),
      CatalogFilterTab.authors => state.authors.map(CatalogFacet.fromAuthor).toList(growable: false),
      CatalogFilterTab.genres => state.genres.map(CatalogFacet.fromGenre).toList(growable: false),
      CatalogFilterTab.topics => state.topics.map(CatalogFacet.fromTopic).toList(growable: false),
      _ => const <CatalogFacet>[],
    };
    if (facets.isEmpty) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: ShelfdEmptyState(
            icon: Icons.collections_bookmark_outlined,
            title: 'Nothing here yet',
            message: 'Scan or upload books with metadata to browse by this view.',
          ),
        ),
      ];
    }
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 300,
            crossAxisSpacing: AppTokens.space4,
            mainAxisSpacing: AppTokens.space3,
            mainAxisExtent: math.max(92.0, 92.0 * textScale),
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) => _FacetCard(facet: facets[index]),
            childCount: facets.length,
          ),
        ),
      ),
    ];
  }
}

class CatalogBookCard extends StatelessWidget {
  final Book book;
  final String? badgeLabel;

  const CatalogBookCard({super.key, required this.book, this.badgeLabel});

  List<String> _formatLabels() => [
        if (book.hasReadableEpub) 'EPUB',
        if (book.hasPdf) 'PDF',
        if (book.hasAudio) 'AUDIO',
        if (book.hasReadalong) 'READ-ALONG',
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final formats = _formatLabels();
    final label = [book.title, book.authorDisplay, ?badgeLabel, if (formats.isNotEmpty) formats.join(', ')].join(', ');
    final route = '/books/${book.id}';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: () => context.go(route),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        onTap: () => context.go(route),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TactileBookCover(book: book),
            const SizedBox(height: AppTokens.space2),
            Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: ShelfdTypography.serif(15, color: c.ink, height: 1.2)),
            const SizedBox(height: 2),
            Text(book.authorDisplay, maxLines: 1, overflow: TextOverflow.ellipsis, style: ShelfdTypography.sans(12, color: c.mutedInk)),
            if (formats.isNotEmpty || badgeLabel != null) ...[
              const SizedBox(height: AppTokens.space1),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  if (badgeLabel != null) StatusBadge(label: badgeLabel!, kind: ShelfdBannerKind.info),
                  for (final fmt in formats) FormatBadge(label: fmt),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SeriesStackCard extends StatelessWidget {
  final Series series;
  final List<Book> books;

  const _SeriesStackCard({required this.series, required this.books});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final countLabel = books.length == 1 ? '1 Book' : '${books.length} Books';
    final route = '/series/${series.id}';
    return Semantics(
      button: true,
      label: '$countLabel ${series.name} Series',
      excludeSemantics: true,
      onTap: () => context.go(route),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        onTap: () => context.go(route),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                children: [
                  Positioned.fill(
                    left: 8,
                    bottom: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: c.containerHigh, borderRadius: BorderRadius.circular(AppTokens.radiusMd), border: Border.all(color: c.border)),
                    ),
                  ),
                  Positioned.fill(
                    left: 4,
                    top: 4,
                    right: 4,
                    bottom: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: c.containerLow, borderRadius: BorderRadius.circular(AppTokens.radiusMd), border: Border.all(color: c.border)),
                    ),
                  ),
                  Positioned.fill(
                    top: 8,
                    right: 8,
                    child: books.isNotEmpty
                        ? TactileBookCover(book: books.first, showProgress: false)
                        : Container(
                            decoration: BoxDecoration(color: c.container, borderRadius: BorderRadius.circular(AppTokens.radiusMd), border: Border.all(color: c.border)),
                            child: Icon(Icons.collections_bookmark_outlined, color: c.mutedInk),
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppTokens.space2),
            Text(series.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: ShelfdTypography.serif(15, color: c.ink, height: 1.2)),
            const SizedBox(height: AppTokens.space1),
            Wrap(
              spacing: AppTokens.space2,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const StatusBadge(label: 'Series', kind: ShelfdBannerKind.info),
                Text(countLabel, style: ShelfdTypography.sans(12, color: c.mutedInk)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FacetCard extends StatelessWidget {
  final CatalogFacet facet;

  const _FacetCard({required this.facet});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (prefix, kindLabel) = switch (facet.kind) {
      FacetKind.series => ('/series', 'Series'),
      FacetKind.author => ('/authors', 'Author'),
      FacetKind.genre => ('/genres', 'Genre'),
      FacetKind.topic => ('/topics', 'Topic'),
    };
    final countLabel = facet.bookCount == 1 ? '1 Book' : '${facet.bookCount} Books';
    final path = '$prefix/${facet.id}';
    return Semantics(
      button: true,
      label: '${facet.name}, $kindLabel, $countLabel',
      excludeSemantics: true,
      onTap: () => context.go(path),
      child: Material(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          onTap: () => context.go(path),
          child: Container(
            padding: const EdgeInsets.all(AppTokens.space3),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(AppTokens.radiusLg), border: Border.all(color: c.border)),
            child: Row(
              children: [
                _buildLeading(c),
                const SizedBox(width: AppTokens.space3),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(facet.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: ShelfdTypography.serif(16, color: c.ink, height: 1.2)),
                      const SizedBox(height: 2),
                      Text(countLabel, style: ShelfdTypography.sans(12, color: c.mutedInk)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: c.mutedInk, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLeading(ShelfdColors c) {
    if (facet.kind == FacetKind.author) {
      final avatar = AuthorAvatar(name: facet.name, size: 48);
      if (facet.imageUrl == null || facet.imageUrl!.isEmpty) return avatar;
      return ClipOval(child: ShelfdAuthenticatedImage(url: facet.imageUrl, width: 48, height: 48, fallback: avatar));
    }
    if (facet.kind == FacetKind.series) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        child: ShelfdAuthenticatedImage(
          url: facet.imageUrl,
          width: 40,
          height: 60,
          fallback: Container(width: 40, height: 60, color: c.containerLow, child: Icon(Icons.collections_bookmark_outlined, size: 20, color: c.accentPrimary)),
        ),
      );
    }
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(color: c.accentContainer, borderRadius: BorderRadius.circular(AppTokens.radiusMd)),
      child: Icon(facet.kind == FacetKind.genre ? Icons.category_outlined : Icons.label_outline_rounded, size: 20, color: c.accentPrimary),
    );
  }
}
