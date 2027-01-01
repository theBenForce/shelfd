import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/book.dart';
import '../../../domain/discovery.dart';
import '../../../domain/ingestion.dart';
import '../../../platform/files/book_file_picker.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import 'metadata_search_dialog.dart';

/// Editable metadata payload shared by Book Detail editing and Upload Review.
class BookMetadataDraft {
  final String title;
  final List<String> authors;
  final String? series;
  final double? sequenceNumber;
  final String? publisher;
  final String? language;
  final List<String> genres;
  final List<String> topics;
  final String synopsis;

  const BookMetadataDraft({
    required this.title,
    this.authors = const [],
    this.series,
    this.sequenceNumber,
    this.publisher,
    this.language,
    this.genres = const [],
    this.topics = const [],
    this.synopsis = '',
  });

  factory BookMetadataDraft.fromBook(Book book) => BookMetadataDraft(
        title: book.title,
        authors: book.authors.map((a) => a.name).toList(),
        series: book.series?.name,
        sequenceNumber: book.seriesSequence,
        publisher: book.publisher,
        language: book.language,
        genres: book.genres.map((g) => g.name).toList(),
        topics: book.topics.map((t) => t.name).toList(),
        synopsis: book.synopsis,
      );

  factory BookMetadataDraft.fromStaged(StagedMetadata staged) =>
      BookMetadataDraft(
        title: staged.title,
        authors: List<String>.from(staged.authors),
        series: staged.series,
        sequenceNumber: staged.sequenceNumber,
        publisher: staged.publisher,
        language: staged.language,
        genres: List<String>.from(staged.genres),
        topics: List<String>.from(staged.topics),
        synopsis: staged.description ?? '',
      );

  Map<String, dynamic> toBookMetadataJson() {
    final cleanSeries = _nullIfBlank(series);
    final cleanPublisher = _nullIfBlank(publisher);
    final cleanLanguage = _nullIfBlank(language);
    final cleanSynopsis = _nullIfBlank(synopsis);
    return {
      'title': title.trim(),
      'authors': _cleanList(authors),
      'series': cleanSeries,
      'sequence_number': cleanSeries == null ? null : sequenceNumber,
      'description': cleanSynopsis,
      'publisher': cleanPublisher,
      'language': cleanLanguage,
      'genres': _cleanList(genres),
      'topics': _cleanList(topics),
    };
  }

  StagedMetadata applyToStaged(StagedMetadata base) {
    final cleanSeries = _nullIfBlank(series);
    final cleanAuthors = _cleanList(authors);
    return base.copyWith(
      title: title.trim().isEmpty ? 'Untitled' : title.trim(),
      authors: cleanAuthors.isEmpty ? const ['Unknown'] : cleanAuthors,
      series: cleanSeries,
      clearSeries: cleanSeries == null,
      sequenceNumber: cleanSeries == null ? null : sequenceNumber,
      clearSequenceNumber: cleanSeries == null || sequenceNumber == null,
      description: synopsis.trim(),
      publisher: (publisher ?? '').trim(),
      language: (language ?? '').trim(),
      genres: _cleanList(genres),
      topics: _cleanList(topics),
    );
  }

  static String? _nullIfBlank(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _cleanList(List<String> values) =>
      values.map((v) => v.trim()).where((v) => v.isNotEmpty).toList();
}

/// Reusable book metadata editor with external lookup and cover actions.
class BookMetadataForm extends ConsumerStatefulWidget {
  final BookMetadataDraft initialDraft;
  final String? coverUrl;
  final ValueChanged<BookMetadataDraft>? onChanged;
  final Future<void> Function(List<int> bytes, String filename)? onUploadCover;
  final Future<void> Function(String url)? onFetchCoverUrl;
  final Future<void> Function(BookMetadataDraft draft)? onSave;
  final String saveLabel;

  const BookMetadataForm({
    super.key,
    required this.initialDraft,
    this.coverUrl,
    this.onChanged,
    this.onUploadCover,
    this.onFetchCoverUrl,
    this.onSave,
    this.saveLabel = 'Save Metadata',
  });

  @override
  ConsumerState<BookMetadataForm> createState() => _BookMetadataFormState();
}

class _BookMetadataFormState extends ConsumerState<BookMetadataForm> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _titleCtrl;
  late final TextEditingController _authorsCtrl;
  late final TextEditingController _seriesCtrl;
  late final TextEditingController _seqCtrl;
  late final TextEditingController _publisherCtrl;
  late final TextEditingController _languageCtrl;
  late final TextEditingController _genresCtrl;
  late final TextEditingController _topicsCtrl;
  late final TextEditingController _synopsisCtrl;

  bool _isSaving = false;
  bool _isUpdatingCover = false;
  String? _suggestedCoverUrl;
  bool _suppressNotify = false;

  @override
  void initState() {
    super.initState();
    final d = widget.initialDraft;
    _titleCtrl = TextEditingController(text: d.title);
    _authorsCtrl = TextEditingController(text: d.authors.join(', '));
    _seriesCtrl = TextEditingController(text: d.series ?? '');
    _seqCtrl = TextEditingController(text: _formatSeq(d.sequenceNumber));
    _publisherCtrl = TextEditingController(text: d.publisher ?? '');
    _languageCtrl = TextEditingController(text: d.language ?? '');
    _genresCtrl = TextEditingController(text: d.genres.join(', '));
    _topicsCtrl = TextEditingController(text: d.topics.join(', '));
    _synopsisCtrl = TextEditingController(text: d.synopsis);

    for (final ctrl in _allControllers) {
      ctrl.addListener(_handleChanged);
    }
  }

  List<TextEditingController> get _allControllers => [
        _titleCtrl,
        _authorsCtrl,
        _seriesCtrl,
        _seqCtrl,
        _publisherCtrl,
        _languageCtrl,
        _genresCtrl,
        _topicsCtrl,
        _synopsisCtrl,
      ];

  @override
  void dispose() {
    for (final ctrl in _allControllers) {
      ctrl.removeListener(_handleChanged);
      ctrl.dispose();
    }
    super.dispose();
  }

  static String _formatSeq(double? seq) {
    if (seq == null) return '';
    return seq == seq.roundToDouble() ? seq.toInt().toString() : seq.toString();
  }

  static List<String> _splitCsv(String raw) =>
      raw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  BookMetadataDraft _buildDraft() {
    final seqText = _seqCtrl.text.trim();
    return BookMetadataDraft(
      title: _titleCtrl.text.trim(),
      authors: _splitCsv(_authorsCtrl.text),
      series: _seriesCtrl.text.trim().isEmpty ? null : _seriesCtrl.text.trim(),
      sequenceNumber: seqText.isEmpty ? null : double.tryParse(seqText),
      publisher: _publisherCtrl.text.trim().isEmpty
          ? null
          : _publisherCtrl.text.trim(),
      language:
          _languageCtrl.text.trim().isEmpty ? null : _languageCtrl.text.trim(),
      genres: _splitCsv(_genresCtrl.text),
      topics: _splitCsv(_topicsCtrl.text),
      synopsis: _synopsisCtrl.text.trim(),
    );
  }

  void _handleChanged() {
    if (_suppressNotify) return;
    widget.onChanged?.call(_buildDraft());
  }

  Future<void> _lookupMetadata() async {
    final authors = _splitCsv(_authorsCtrl.text);
    final result = await MetadataSearchDialog.show(
      context,
      initialTitle: _titleCtrl.text.trim(),
      initialAuthor: authors.isNotEmpty ? authors.first : null,
    );
    if (result == null || !mounted) return;
    _applySearchResult(result);
  }

  void _applySearchResult(MetadataSearchResult result) {
    _suppressNotify = true;
    if (result.title.trim().isNotEmpty) {
      _titleCtrl.text = result.title.trim();
    }
    if (result.author.trim().isNotEmpty) {
      _authorsCtrl.text = result.author.trim();
    }
    if (result.series != null && result.series!.trim().isNotEmpty) {
      _seriesCtrl.text = result.series!.trim();
    }
    if (result.seriesSequence != null &&
        result.seriesSequence!.trim().isNotEmpty) {
      _seqCtrl.text = result.seriesSequence!.trim();
    }
    if (result.publisher != null && result.publisher!.trim().isNotEmpty) {
      _publisherCtrl.text = result.publisher!.trim();
    }
    if (result.language != null && result.language!.trim().isNotEmpty) {
      _languageCtrl.text = result.language!.trim();
    }
    if (result.genres.isNotEmpty) {
      _genresCtrl.text = result.genres.join(', ');
    }
    if (result.description != null && result.description!.trim().isNotEmpty) {
      _synopsisCtrl.text = result.description!.trim();
    }
    _suppressNotify = false;
    widget.onChanged?.call(_buildDraft());

    final candidateCover = result.coverUrl?.trim();
    if (candidateCover != null &&
        candidateCover.isNotEmpty &&
        widget.onFetchCoverUrl != null) {
      setState(() => _suggestedCoverUrl = candidateCover);
    }
  }

  Future<void> _uploadCover() async {
    final handler = widget.onUploadCover;
    if (handler == null) return;
    final picked = await pickSingleFile(
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (picked == null || !mounted) return;
    final bytes =
        picked.bytes ?? (picked.readBytes != null ? await picked.readBytes!() : null);
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      showShelfdToast(
        context,
        'Could not read image bytes from that file. Try Cover from URL instead.',
        kind: ShelfdBannerKind.warning,
      );
      return;
    }
    setState(() => _isUpdatingCover = true);
    try {
      await handler(bytes, picked.name);
      if (mounted) {
        showShelfdToast(
          context,
          'Cover updated.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    } finally {
      if (mounted) setState(() => _isUpdatingCover = false);
    }
  }

  Future<void> _fetchCoverByUrl([String? presetUrl]) async {
    final handler = widget.onFetchCoverUrl;
    if (handler == null) return;
    final url = presetUrl ??
        await showDialog<String>(
          context: context,
          builder: (_) => const _CoverUrlDialog(),
        );
    if (url == null || url.trim().isEmpty || !mounted) return;
    setState(() {
      _isUpdatingCover = true;
      _suggestedCoverUrl = null;
    });
    try {
      await handler(url.trim());
      if (mounted) {
        showShelfdToast(
          context,
          'Cover fetched.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    } finally {
      if (mounted) setState(() => _isUpdatingCover = false);
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final handler = widget.onSave;
    if (handler == null) return;
    setState(() => _isSaving = true);
    try {
      await handler(_buildDraft());
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hasCoverControls = widget.coverUrl != null ||
        widget.onUploadCover != null ||
        widget.onFetchCoverUrl != null;

    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppTokens.space3,
            runSpacing: AppTokens.space2,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Book Metadata',
                style: ShelfdTypography.serif(18, color: c.ink),
              ),
              ShelfdSecondaryButton(
                label: 'Lookup Metadata',
                icon: Icons.travel_explore_rounded,
                onPressed: _lookupMetadata,
              ),
            ],
          ),
          if (_suggestedCoverUrl != null && widget.onFetchCoverUrl != null) ...[
            const SizedBox(height: AppTokens.space3),
            ShelfdInlineBanner(
              kind: ShelfdBannerKind.info,
              message: 'A cover image was found for this match.',
              action: TextButton(
                onPressed: _isUpdatingCover
                    ? null
                    : () => _fetchCoverByUrl(_suggestedCoverUrl),
                child: const Text('Use Cover'),
              ),
              onDismiss: () => setState(() => _suggestedCoverUrl = null),
            ),
          ],
          if (hasCoverControls) ...[
            const SizedBox(height: AppTokens.space4),
            _buildCoverRow(c),
          ],
          const SizedBox(height: AppTokens.space4),
          TextFormField(
            controller: _titleCtrl,
            decoration: const InputDecoration(labelText: 'Title'),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Title is required.' : null,
          ),
          const SizedBox(height: AppTokens.space3),
          TextFormField(
            controller: _authorsCtrl,
            decoration: const InputDecoration(
              labelText: 'Authors',
              helperText: 'Comma-separated list',
            ),
          ),
          const SizedBox(height: AppTokens.space3),
          _responsivePair(
            first: TextFormField(
              controller: _seriesCtrl,
              decoration: const InputDecoration(labelText: 'Series'),
            ),
            second: TextFormField(
              controller: _seqCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Sequence #'),
              validator: (v) {
                final t = v?.trim() ?? '';
                if (t.isEmpty) return null;
                return double.tryParse(t) == null ? 'Enter a valid number.' : null;
              },
            ),
            secondWidth: 140,
          ),
          const SizedBox(height: AppTokens.space3),
          _responsivePair(
            first: TextFormField(
              controller: _publisherCtrl,
              decoration: const InputDecoration(labelText: 'Publisher'),
            ),
            second: TextFormField(
              controller: _languageCtrl,
              decoration: const InputDecoration(labelText: 'Language'),
            ),
            secondWidth: 140,
          ),
          const SizedBox(height: AppTokens.space3),
          TextFormField(
            controller: _genresCtrl,
            decoration: const InputDecoration(
              labelText: 'Genres',
              helperText: 'Comma-separated list',
            ),
          ),
          const SizedBox(height: AppTokens.space3),
          TextFormField(
            controller: _topicsCtrl,
            decoration: const InputDecoration(
              labelText: 'Topics',
              helperText: 'Comma-separated list',
            ),
          ),
          const SizedBox(height: AppTokens.space3),
          TextFormField(
            controller: _synopsisCtrl,
            minLines: 4,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: 'Synopsis',
              alignLabelWithHint: true,
            ),
          ),
          if (widget.onSave != null) ...[
            const SizedBox(height: AppTokens.space5),
            Align(
              alignment: Alignment.centerRight,
              child: ShelfdPrimaryButton(
                label: widget.saveLabel,
                icon: Icons.save_outlined,
                loading: _isSaving,
                onPressed: _submit,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCoverRow(ShelfdColors c) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 72,
          height: 108,
          decoration: BoxDecoration(
            color: c.container,
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(color: c.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: ShelfdAuthenticatedImage(url: widget.coverUrl),
        ),
        const SizedBox(width: AppTokens.space4),
        Expanded(
          child: Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              if (widget.onUploadCover != null)
                ShelfdSecondaryButton(
                  label: _isUpdatingCover ? 'Updating...' : 'Upload Cover',
                  icon: Icons.upload_rounded,
                  onPressed: _isUpdatingCover ? null : _uploadCover,
                ),
              if (widget.onFetchCoverUrl != null)
                ShelfdSecondaryButton(
                  label: 'Cover from URL',
                  icon: Icons.link_rounded,
                  onPressed: _isUpdatingCover ? null : () => _fetchCoverByUrl(),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _responsivePair({
    required Widget first,
    required Widget second,
    double secondWidth = 160,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 460) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              first,
              const SizedBox(height: AppTokens.space3),
              second,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: first),
            const SizedBox(width: AppTokens.space3),
            SizedBox(width: secondWidth, child: second),
          ],
        );
      },
    );
  }
}

class _CoverUrlDialog extends StatefulWidget {
  const _CoverUrlDialog();

  @override
  State<_CoverUrlDialog> createState() => _CoverUrlDialogState();
}

class _CoverUrlDialogState extends State<_CoverUrlDialog> {
  final _ctrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.of(context).pop(_ctrl.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Fetch Cover from URL'),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          onFieldSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: 'Image URL',
            hintText: 'https://example.com/cover.jpg',
          ),
          validator: (v) {
            final uri = Uri.tryParse(v?.trim() ?? '');
            if (uri == null ||
                (uri.scheme != 'http' && uri.scheme != 'https') ||
                uri.host.isEmpty) {
              return 'Enter a valid http(s) URL.';
            }
            return null;
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ShelfdPrimaryButton(label: 'Fetch Cover', onPressed: _submit),
      ],
    );
  }
}
