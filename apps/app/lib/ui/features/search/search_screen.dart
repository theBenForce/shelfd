import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/book.dart';
import '../../../domain/discovery.dart';
import '../../../state/book_store.dart';
import '../../../state/catalog_controller.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

enum _SearchMode { passages, synoptic }

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _queryCtrl = TextEditingController();
  _SearchMode _mode = _SearchMode.passages;
  bool _isSearching = false;
  bool _hasSearched = false;
  String? _error;
  List<SemanticSearchHit> _hits = const [];
  SynopticResult? _synopticResult;
  final Set<String> _selectedBookIds = {};

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  List<Book> _availableBooks() {
    final catalogBooks = ref.read(catalogControllerProvider).books;
    final storedBooks = ref.read(bookStoreProvider).values;
    final byId = <String, Book>{};
    for (final book in catalogBooks) {
      if (book.id.isNotEmpty) byId[book.id] = book;
    }
    for (final book in storedBooks) {
      if (book.id.isNotEmpty) byId.putIfAbsent(book.id, () => book);
    }
    final list = byId.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  Future<void> _runSearch() async {
    final query = _queryCtrl.text.trim();
    if (query.isEmpty) return;
    setState(() {
      _isSearching = true;
      _hasSearched = true;
      _error = null;
    });

    try {
      final api = ref.read(searchApiProvider);
      if (_mode == _SearchMode.passages) {
        final results = await api.semanticSearch(query);
        if (!mounted) return;
        setState(() {
          _hits = results;
          _isSearching = false;
        });
      } else {
        final books = _availableBooks();
        final targetIds = _selectedBookIds.isNotEmpty
            ? _selectedBookIds.toList()
            : books.map((b) => b.id).take(20).toList();
        if (targetIds.isEmpty) {
          setState(() {
            _error = 'Load at least one book in your library to run a synoptic search.';
            _isSearching = false;
          });
          return;
        }
        final result = await api.querySynoptic(query: query, bookIds: targetIds);
        if (!mounted) return;
        setState(() {
          _synopticResult = result;
          _isSearching = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isSearching = false;
      });
    }
  }

  void _openChapter(String bookId, int chapterIndex) {
    if (bookId.isEmpty) return;
    context.push('/books/$bookId/read/$chapterIndex');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);
    // Watch both providers so book chips populate when catalog finishes loading.
    final catalogBooks = ref.watch(catalogControllerProvider.select((s) => s.books));
    final storeBooks = ref.watch(bookStoreProvider);
    final byId = <String, Book>{
      for (final b in catalogBooks)
        if (b.id.isNotEmpty) b.id: b,
      for (final b in storeBooks.values)
        if (b.id.isNotEmpty) b.id: b,
    };
    final books = byId.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop ? null : const ShelfdTopBar(title: 'Search'),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: AppTokens.maxWorkspaceWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (desktop) ...[
                    const ShelfdPageHeader(
                      title: 'Semantic Search',
                      subtitle:
                          'Search passages by meaning or synthesize themes across multiple books.',
                    ),
                    const SizedBox(height: AppTokens.space6),
                  ],
                  _buildQueryCard(c, books),
                  if (_error != null) ...[
                    const SizedBox(height: AppTokens.space4),
                    ShelfdInlineBanner(
                      kind: ShelfdBannerKind.error,
                      message: _error!,
                      onDismiss: () => setState(() => _error = null),
                    ),
                  ],
                  const SizedBox(height: AppTokens.space5),
                  if (_isSearching)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppTokens.space12),
                      child: Center(
                        child: CircularProgressIndicator(color: c.accentPrimary),
                      ),
                    )
                  else if (_mode == _SearchMode.passages)
                    _buildPassagesSection(c)
                  else
                    _buildSynopticSection(c),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQueryCard(ShelfdColors c, List<Book> books) {
    return ShelfdSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _queryCtrl,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _runSearch(),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Ask your library anything in natural language...',
              hintText: 'Ask your library anything in natural language...',
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_queryCtrl.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear search',
                      icon: Icon(Icons.close_rounded, color: c.mutedInk),
                      onPressed: () {
                        _queryCtrl.clear();
                        setState(() {});
                      },
                    ),
                  IconButton(
                    tooltip: 'Search',
                    icon: Icon(Icons.search_rounded, color: c.accentPrimary),
                    onPressed: _isSearching ? null : _runSearch,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppTokens.space4),
          Wrap(
            spacing: AppTokens.space3,
            runSpacing: AppTokens.space2,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              FilterPillsRow<_SearchMode>(
                options: const [
                  FilterPillOption(value: _SearchMode.passages, label: 'Passages'),
                  FilterPillOption(value: _SearchMode.synoptic, label: 'Synoptic'),
                ],
                selected: _mode,
                onSelected: (next) => setState(() {
                  _mode = next;
                  _error = null;
                }),
              ),
              ShelfdPrimaryButton(
                label: _mode == _SearchMode.passages ? 'Search' : 'Compare Books',
                icon: _mode == _SearchMode.passages
                    ? Icons.manage_search_rounded
                    : Icons.compare_arrows_rounded,
                loading: _isSearching,
                onPressed: _queryCtrl.text.trim().isEmpty ? null : _runSearch,
              ),
            ],
          ),
          if (_mode == _SearchMode.synoptic) ...[
            const SizedBox(height: AppTokens.space4),
            Divider(color: c.subtleBorder),
            const SizedBox(height: AppTokens.space3),
            Row(
              children: [
                Text(
                  _selectedBookIds.isEmpty
                      ? 'Books to compare (defaults to ${books.length.clamp(0, 20)} loaded)'
                      : '${_selectedBookIds.length} book(s) selected',
                  style: ShelfdTypography.sans(12, color: c.mutedInk, weight: FontWeight.w500),
                ),
                const Spacer(),
                if (_selectedBookIds.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _selectedBookIds.clear()),
                    child: const Text('Use all loaded'),
                  ),
              ],
            ),
            const SizedBox(height: AppTokens.space2),
            if (books.isEmpty)
              Text(
                'No library books loaded yet. Open Library first or add books in Uploads.',
                style: ShelfdTypography.sans(13, color: c.mutedInk),
              )
            else
              Wrap(
                spacing: AppTokens.space2,
                runSpacing: AppTokens.space2,
                children: [
                  for (final book in books.take(24))
                    FilterChip(
                      label: Text(
                        book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      selected: _selectedBookIds.contains(book.id),
                      showCheckmark: false,
                      selectedColor: c.accentContainer,
                      backgroundColor: c.containerLow,
                      side: BorderSide(
                        color: _selectedBookIds.contains(book.id)
                            ? c.accentPrimary
                            : c.border,
                      ),
                      labelStyle: ShelfdTypography.sans(
                        12,
                        color: _selectedBookIds.contains(book.id)
                            ? c.accentPrimary
                            : c.secondaryInk,
                        weight: _selectedBookIds.contains(book.id)
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                      onSelected: (selected) => setState(() {
                        if (selected) {
                          _selectedBookIds.add(book.id);
                        } else {
                          _selectedBookIds.remove(book.id);
                        }
                      }),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPassagesSection(ShelfdColors c) {
    if (!_hasSearched) {
      return const ShelfdEmptyState(
        icon: Icons.manage_search_rounded,
        title: 'Explore by Meaning',
        message:
            'Enter a concept, question, or theme to find matching passages across your indexed chapters.',
      );
    }
    if (_hits.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.search_off_rounded,
        title: 'No Matching Passages',
        message: 'Try rephrasing your question or verify that your books are indexed.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${_hits.length} passage${_hits.length == 1 ? '' : 's'} found',
          style: ShelfdTypography.mono(11, color: c.mutedInk, weight: FontWeight.w600),
        ),
        const SizedBox(height: AppTokens.space3),
        for (var i = 0; i < _hits.length; i++) ...[
          if (i > 0) const SizedBox(height: AppTokens.space3),
          _SearchHitCard(
            hit: _hits[i],
            onTap: () => _openChapter(_hits[i].bookId, _hits[i].chapterIndex),
          ),
        ],
      ],
    );
  }

  Widget _buildSynopticSection(ShelfdColors c) {
    final result = _synopticResult;
    if (result == null) {
      return const ShelfdEmptyState(
        icon: Icons.compare_arrows_rounded,
        title: 'Synoptic Comparison',
        message:
            'Ask a cross-book question to see where your books agree, diverge, and cite each passage.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ShelfdSectionCard(
          title: 'Synthesis',
          icon: Icons.auto_stories_rounded,
          badge: StatusBadge(
            label: '${result.booksCovered} books',
            kind: ShelfdBannerKind.info,
          ),
          child: Text(
            result.summary,
            style: ShelfdTypography.sans(14, color: c.ink, height: 1.55),
          ),
        ),
        if (result.consensusPoints.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          _SynopticPointsCard(
            title: 'Consensus',
            icon: Icons.check_circle_outline_rounded,
            badgeKind: ShelfdBannerKind.success,
            points: result.consensusPoints,
            citations: result.citations,
            onOpenCitation: (cit) => _openChapter(cit.bookId, cit.chapterIndex),
          ),
        ],
        if (result.divergencePoints.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          _SynopticPointsCard(
            title: 'Divergence',
            icon: Icons.call_split_rounded,
            badgeKind: ShelfdBannerKind.warning,
            points: result.divergencePoints,
            citations: result.citations,
            onOpenCitation: (cit) => _openChapter(cit.bookId, cit.chapterIndex),
          ),
        ],
        if (result.citations.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space4),
          ShelfdSectionCard(
            title: 'Citations (${result.citations.length})',
            icon: Icons.format_quote_rounded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < result.citations.length; i++) ...[
                  if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space4),
                  _CitationRow(
                    index: i + 1,
                    citation: result.citations[i],
                    onTap: () => _openChapter(
                      result.citations[i].bookId,
                      result.citations[i].chapterIndex,
                    ),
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

class _SearchHitCard extends StatelessWidget {
  final SemanticSearchHit hit;
  final VoidCallback onTap;

  const _SearchHitCard({required this.hit, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pct = hit.matchPercentage;
    final chapterMeta = hit.isPdf && hit.pageLabel != null
        ? '${hit.chapterTitle.isNotEmpty ? '${hit.chapterTitle} · ' : ''}${hit.pageLabel}'
        : (hit.chapterTitle.isNotEmpty
            ? hit.chapterTitle
            : 'Chapter ${hit.chapterIndex + 1}');

    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusLg),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hit.bookTitle.isNotEmpty ? hit.bookTitle : 'Untitled Book',
                          style: ShelfdTypography.serif(19, color: c.ink),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (hit.authorName.isNotEmpty) hit.authorName,
                            chapterMeta,
                          ].join(' · '),
                          style: ShelfdTypography.sans(13, color: c.mutedInk),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppTokens.space3),
                  Wrap(
                    spacing: AppTokens.space2,
                    runSpacing: AppTokens.space1,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (hit.isPdf) const FormatBadge(label: 'PDF'),
                      StatusBadge(
                        label: '$pct% match',
                        kind: pct >= 75
                            ? ShelfdBannerKind.success
                            : ShelfdBannerKind.info,
                      ),
                    ],
                  ),
                ],
              ),
              if (hit.summary.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space3),
                Text(
                  hit.summary,
                  style: ShelfdTypography.sans(14, color: c.secondaryInk, height: 1.55),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SynopticPointsCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final ShelfdBannerKind badgeKind;
  final List<SynopticPoint> points;
  final List<SynopticCitation> citations;
  final ValueChanged<SynopticCitation> onOpenCitation;

  const _SynopticPointsCard({
    required this.title,
    required this.icon,
    required this.badgeKind,
    required this.points,
    required this.citations,
    required this.onOpenCitation,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ShelfdSectionCard(
      title: title,
      icon: icon,
      badge: StatusBadge(label: '${points.length}', kind: badgeKind),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < points.length; i++) ...[
            if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space5),
            Text(
              points[i].topic,
              style: ShelfdTypography.serif(16, color: c.ink),
            ),
            const SizedBox(height: AppTokens.space1),
            Text(
              points[i].description,
              style: ShelfdTypography.sans(14, color: c.secondaryInk),
            ),
            if (points[i].citationIndices.isNotEmpty) ...[
              const SizedBox(height: AppTokens.space2),
              Wrap(
                spacing: AppTokens.space2,
                runSpacing: AppTokens.space2,
                children: [
                  for (final idx in points[i].citationIndices)
                    if (idx >= 0 && idx < citations.length)
                      ActionChip(
                        label: Text(citations[idx].chipLabel),
                        labelStyle: ShelfdTypography.mono(10, color: c.accentPrimary),
                        backgroundColor: c.accentContainer,
                        side: BorderSide(color: c.border),
                        onPressed: () => onOpenCitation(citations[idx]),
                      ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _CitationRow extends StatelessWidget {
  final int index;
  final SynopticCitation citation;
  final VoidCallback onTap;

  const _CitationRow({
    required this.index,
    required this.citation,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppTokens.space1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusBadge(label: '[$index]', kind: ShelfdBannerKind.info),
                const SizedBox(width: AppTokens.space2),
                Expanded(
                  child: Text(
                    citation.chipLabel,
                    style: ShelfdTypography.sans(13, color: c.ink, weight: FontWeight.w600),
                  ),
                ),
                Icon(Icons.open_in_new_rounded, size: 16, color: c.mutedInk),
              ],
            ),
            if (citation.excerpt.isNotEmpty) ...[
              const SizedBox(height: AppTokens.space2),
              Text(
                citation.excerpt,
                style: ShelfdTypography.sans(13, color: c.secondaryInk),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
