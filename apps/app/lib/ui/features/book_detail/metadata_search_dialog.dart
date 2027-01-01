import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/discovery.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

/// Modal dialog that searches external metadata providers via [CatalogApi].
class MetadataSearchDialog extends ConsumerStatefulWidget {
  final String? initialTitle;
  final String? initialAuthor;
  final String? initialIsbn;

  const MetadataSearchDialog({
    super.key,
    this.initialTitle,
    this.initialAuthor,
    this.initialIsbn,
  });

  static Future<MetadataSearchResult?> show(
    BuildContext context, {
    String? initialTitle,
    String? initialAuthor,
    String? initialIsbn,
  }) {
    return showDialog<MetadataSearchResult>(
      context: context,
      builder: (_) => MetadataSearchDialog(
        initialTitle: initialTitle,
        initialAuthor: initialAuthor,
        initialIsbn: initialIsbn,
      ),
    );
  }

  @override
  ConsumerState<MetadataSearchDialog> createState() =>
      _MetadataSearchDialogState();
}

class _MetadataSearchDialogState extends ConsumerState<MetadataSearchDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _authorCtrl;
  late final TextEditingController _isbnCtrl;

  List<MetadataSearchResult> _results = const [];
  bool _isSearching = false;
  bool _hasSearched = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialTitle ?? '');
    _authorCtrl = TextEditingController(text: widget.initialAuthor ?? '');
    _isbnCtrl = TextEditingController(text: widget.initialIsbn ?? '');
    if (_hasAnyQuery) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _authorCtrl.dispose();
    _isbnCtrl.dispose();
    super.dispose();
  }

  bool get _hasAnyQuery =>
      _titleCtrl.text.trim().isNotEmpty ||
      _authorCtrl.text.trim().isNotEmpty ||
      _isbnCtrl.text.trim().isNotEmpty;

  Future<void> _search() async {
    if (!_hasAnyQuery) {
      setState(() => _error = 'Enter a title, author, or ISBN to search.');
      return;
    }
    setState(() {
      _isSearching = true;
      _hasSearched = true;
      _error = null;
    });
    try {
      final results =
          await ref.read(catalogApiProvider).searchExternalMetadata(
                title: _titleCtrl.text,
                author: _authorCtrl.text,
                isbn: _isbnCtrl.text,
              );
      if (!mounted) return;
      setState(() {
        _results = results;
        _isSearching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isSearching = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Lookup Metadata',
                      style: ShelfdTypography.serif(22, color: c.ink),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: c.secondaryInk),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space3),
              _SearchFields(
                titleCtrl: _titleCtrl,
                authorCtrl: _authorCtrl,
                isbnCtrl: _isbnCtrl,
                isSearching: _isSearching,
                onSubmit: _search,
              ),
              if (_error != null) ...[
                const SizedBox(height: AppTokens.space3),
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _error!,
                  onDismiss: () => setState(() => _error = null),
                ),
              ],
              const SizedBox(height: AppTokens.space4),
              Divider(color: c.subtleBorder, height: 1),
              const SizedBox(height: AppTokens.space3),
              Expanded(child: _buildBody(c)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ShelfdColors c) {
    if (_isSearching) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: c.accentPrimary),
            const SizedBox(height: AppTokens.space3),
            Text(
              'Searching metadata providers...',
              style: ShelfdTypography.sans(13, color: c.mutedInk),
            ),
          ],
        ),
      );
    }
    if (!_hasSearched) {
      return const ShelfdEmptyState(
        icon: Icons.travel_explore_rounded,
        title: 'Find book details',
        message: 'Search by title, author, or ISBN to populate metadata.',
      );
    }
    if (_results.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.search_off_rounded,
        title: 'No matches found',
        message: 'Try loosening the title or searching by author or ISBN.',
      );
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppTokens.space2),
      itemBuilder: (context, index) => _ResultTile(
        result: _results[index],
        onTap: () => Navigator.of(context).pop(_results[index]),
      ),
    );
  }
}

class _SearchFields extends StatelessWidget {
  final TextEditingController titleCtrl;
  final TextEditingController authorCtrl;
  final TextEditingController isbnCtrl;
  final bool isSearching;
  final VoidCallback onSubmit;

  const _SearchFields({
    required this.titleCtrl,
    required this.authorCtrl,
    required this.isbnCtrl,
    required this.isSearching,
    required this.onSubmit,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: titleCtrl,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => onSubmit(),
          decoration: const InputDecoration(labelText: 'Title'),
        ),
        const SizedBox(height: AppTokens.space3),
        LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 460;
            final authorField = TextField(
              controller: authorCtrl,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => onSubmit(),
              decoration: const InputDecoration(labelText: 'Author'),
            );
            final isbnField = TextField(
              controller: isbnCtrl,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => onSubmit(),
              decoration: const InputDecoration(labelText: 'ISBN'),
            );
            final button = ShelfdPrimaryButton(
              label: 'Search',
              icon: Icons.search_rounded,
              loading: isSearching,
              onPressed: onSubmit,
            );
            if (narrow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  authorField,
                  const SizedBox(height: AppTokens.space3),
                  isbnField,
                  const SizedBox(height: AppTokens.space3),
                  button,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: authorField),
                const SizedBox(width: AppTokens.space3),
                SizedBox(width: 150, child: isbnField),
                const SizedBox(width: AppTokens.space3),
                button,
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ResultTile extends StatelessWidget {
  final MetadataSearchResult result;
  final VoidCallback onTap;

  const _ResultTile({required this.result, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final metaParts = [
      if (result.author.trim().isNotEmpty) result.author.trim(),
      if (result.publisher != null && result.publisher!.trim().isNotEmpty)
        result.publisher!.trim(),
      if (result.publishedYear != null) '${result.publishedYear}',
    ];
    return Material(
      color: c.containerLow,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(color: c.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                child: ShelfdAuthenticatedImage(
                  url: result.coverUrl,
                  width: 56,
                  height: 84,
                  fallback: Container(
                    width: 56,
                    height: 84,
                    color: c.container,
                    child: Icon(
                      Icons.menu_book_rounded,
                      color: c.mutedInk,
                      size: 24,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            result.title,
                            style: ShelfdTypography.serif(16, color: c.ink),
                          ),
                        ),
                        const SizedBox(width: AppTokens.space2),
                        FormatBadge(label: result.provider),
                      ],
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: AppTokens.space1),
                      Text(
                        metaParts.join(' · '),
                        style: ShelfdTypography.sans(
                          12,
                          color: c.secondaryInk,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ],
                    if (result.description != null &&
                        result.description!.trim().isNotEmpty) ...[
                      const SizedBox(height: AppTokens.space2),
                      Text(
                        result.description!.trim(),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(12, color: c.mutedInk),
                      ),
                    ],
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
