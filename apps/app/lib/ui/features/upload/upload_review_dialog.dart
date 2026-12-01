import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/models/book.dart';
import '../../../data/models/upload_job.dart';
import '../book_detail/metadata_search_dialog.dart';
import '../../core/responsive.dart';
import '../../core/shared_layout.dart';
import '../../core/shelfd_authenticated_image.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../core/typography.dart';
import '../../state/providers.dart';

/// Shows the metadata review dialog or bottom sheet depending on screen size.
Future<Book?> showUploadReviewModal(
  BuildContext context,
  StagedUploadJob job,
) async {
  final isMobile = Responsive.isMobile(context);
  final colors = ShelfdColors.of(context);

  if (isMobile) {
    return showModalBottomSheet<Book>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: colors.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusLg)),
      ),
      builder: (ctx) {
        final mediaQuery = MediaQuery.of(ctx);
        final maxHeight = mediaQuery.size.height * 0.92;
        return Padding(
          padding: EdgeInsets.only(bottom: mediaQuery.viewInsets.bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: UploadReviewContent(job: job, isBottomSheet: true),
          ),
        );
      },
    );
  }

  return showDialog<Book>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      backgroundColor: colors.background,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 780),
        child: UploadReviewContent(job: job, isBottomSheet: false),
      ),
    ),
  );
}

class UploadReviewContent extends ConsumerStatefulWidget {
  final StagedUploadJob job;
  final bool isBottomSheet;

  const UploadReviewContent({
    super.key,
    required this.job,
    required this.isBottomSheet,
  });

  @override
  ConsumerState<UploadReviewContent> createState() => _UploadReviewContentState();
}

class _UploadReviewContentState extends ConsumerState<UploadReviewContent>
    with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _scrollController = ScrollController();

  late final TextEditingController _titleController;
  late final TextEditingController _authorController;
  late final TextEditingController _narratorController;
  late final TextEditingController _seriesController;
  late final TextEditingController _sequenceController;
  late final TextEditingController _genresController;
  late final TextEditingController _publisherController;
  late final TextEditingController _languageController;
  late final TextEditingController _descriptionController;

  bool _isSaving = false;
  bool _isDiscarding = false;
  bool _isUploadingCover = false;
  bool _hasCover = false;
  String? _errorMessage;
  double _lastViewInsetsBottom = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_onFocusChanged);
    _hasCover = widget.job.hasCover;
    final m = widget.job.metadata;
    _titleController = TextEditingController(text: m.title);
    _authorController = TextEditingController(
      text: m.authors.isNotEmpty ? m.authors.join(', ') : '',
    );
    _narratorController = TextEditingController(text: m.narrator ?? '');
    _seriesController = TextEditingController(text: m.series ?? '');
    _sequenceController = TextEditingController(
      text: m.sequenceNumber != null ? m.sequenceNumber.toString() : '',
    );
    _genresController = TextEditingController(text: m.genres.join(', '));
    _publisherController = TextEditingController(text: m.publisher ?? '');
    _languageController = TextEditingController(text: m.language ?? '');
    _descriptionController = TextEditingController(text: m.description ?? '');

    _titleController.addListener(_onTextChanged);
    _authorController.addListener(_onTextChanged);
    _narratorController.addListener(_onTextChanged);
    _seriesController.addListener(_onTextChanged);
    _sequenceController.addListener(_onTextChanged);
    _genresController.addListener(_onTextChanged);
    _publisherController.addListener(_onTextChanged);
    _languageController.addListener(_onTextChanged);
    _descriptionController.addListener(_onTextChanged);
  }

  void _onFocusChanged() {
    if (!mounted) return;
    if (widget.isBottomSheet || Responsive.isMobile(context)) {
      _ensureFocusedFieldVisible();
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final insetsBottom = view.viewInsets.bottom / view.devicePixelRatio;
    if (insetsBottom > _lastViewInsetsBottom &&
        (widget.isBottomSheet || Responsive.isMobile(context))) {
      _ensureFocusedFieldVisible();
    }
    _lastViewInsetsBottom = insetsBottom;
  }

  void _ensureFocusedFieldVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focusContext = FocusManager.instance.primaryFocus?.context;
      final formContext = _formKey.currentContext;
      if (focusContext == null || formContext == null) return;

      var isDescendant = false;
      focusContext.visitAncestorElements((element) {
        if (element == formContext) {
          isDescendant = true;
          return false;
        }
        return true;
      });
      if (!isDescendant) return;

      Scrollable.ensureVisible(
        focusContext,
        alignment: 0.25,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  void _onTextChanged() {
    final authorsList = _authorController.text
        .split(',')
        .map((a) => a.trim())
        .where((a) => a.isNotEmpty)
        .toList();

    final genresList = _genresController.text
        .split(',')
        .map((g) => g.trim())
        .where((g) => g.isNotEmpty)
        .toList();

    final seq = double.tryParse(_sequenceController.text.trim());

    final update = widget.job.metadata.copyWith(
      title: _titleController.text.trim().isNotEmpty ? _titleController.text.trim() : 'Untitled',
      authors: authorsList.isNotEmpty ? authorsList : ['Unknown'],
      series: _seriesController.text.trim().isNotEmpty ? _seriesController.text.trim() : null,
      sequenceNumber: seq,
      genres: genresList,
      publisher: _publisherController.text.trim().isNotEmpty ? _publisherController.text.trim() : null,
      language: _languageController.text.trim().isNotEmpty ? _languageController.text.trim() : null,
      description: _descriptionController.text.trim().isNotEmpty ? _descriptionController.text.trim() : null,
      narrator: _narratorController.text.trim().isNotEmpty ? _narratorController.text.trim() : null,
    );

    ref.read(uploadProvider.notifier).updateStagedMetadata(widget.job.jobId, update);
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_onFocusChanged);
    _scrollController.dispose();
    _titleController.removeListener(_onTextChanged);
    _authorController.removeListener(_onTextChanged);
    _narratorController.removeListener(_onTextChanged);
    _seriesController.removeListener(_onTextChanged);
    _sequenceController.removeListener(_onTextChanged);
    _genresController.removeListener(_onTextChanged);
    _publisherController.removeListener(_onTextChanged);
    _languageController.removeListener(_onTextChanged);
    _descriptionController.removeListener(_onTextChanged);
    _titleController.dispose();
    _authorController.dispose();
    _narratorController.dispose();
    _seriesController.dispose();
    _sequenceController.dispose();
    _genresController.dispose();
    _publisherController.dispose();
    _languageController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  bool _forceSeparateBook = false;

  String get _currentDestinationPreview {
    final authors = _authorController.text
        .split(',')
        .map((a) => a.trim())
        .where((a) => a.isNotEmpty)
        .toList();
    final updatedMeta = widget.job.metadata.copyWith(
      title: _titleController.text.trim().isEmpty
          ? 'Untitled'
          : _titleController.text.trim(),
      authors: authors.isEmpty ? const ['Unknown'] : authors,
    );
    return widget.job.copyWith(metadata: updatedMeta).formatDestinationPreview();
  }

  bool get _hasMissingAuthorWarning {
    final authorText = _authorController.text.trim();
    return authorText.isEmpty || authorText.toLowerCase() == 'unknown';
  }

  bool get _isDuplicateWarning {
    final libraryBooks = ref.read(libraryProvider).books;
    final currentTitle = _titleController.text.trim().toLowerCase();
    final rawAuthor = _authorController.text.trim().toLowerCase();
    final primaryAuthor = rawAuthor.isNotEmpty ? rawAuthor.split(',').first.trim() : 'unknown';

    final matchesLibrary = libraryBooks.any((b) =>
        b.title.trim().toLowerCase() == currentTitle &&
        (b.authors.isEmpty
            ? primaryAuthor == 'unknown'
            : b.authors.any((a) => a.name.trim().toLowerCase() == primaryAuthor)));

    if (matchesLibrary) return true;

    final initialTitle = widget.job.metadata.title.trim().toLowerCase();
    final initialAuthor = widget.job.metadata.primaryAuthor.trim().toLowerCase();
    if (widget.job.isDuplicate && currentTitle == initialTitle && primaryAuthor == initialAuthor) {
      return true;
    }

    return false;
  }

  Future<void> _discard() async {
    setState(() {
      _isDiscarding = true;
      _errorMessage = null;
    });

    try {
      await ref.read(bookRepositoryProvider).deleteUploadJob(widget.job.jobId);
      if (mounted) {
        Navigator.of(context).pop(null);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDiscarding = false;
          _errorMessage = 'Failed to discard: $e';
        });
      }
    }
  }

  Future<void> _commit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    if (_isDuplicateWarning) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Book Already Exists'),
          content: Text(
            'A book titled "${_titleController.text.trim()}" already exists in your library. Do you want to proceed with uploading and replacing it?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Upload Anyway'),
            ),
          ],
        ),
      );

      if (confirmed != true) {
        return;
      }
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final authorsList = _authorController.text
          .split(',')
          .map((a) => a.trim())
          .where((a) => a.isNotEmpty)
          .toList();

      final genresList = _genresController.text
          .split(',')
          .map((g) => g.trim())
          .where((g) => g.isNotEmpty)
          .toList();

      final seq = double.tryParse(_sequenceController.text.trim());

      final update = widget.job.metadata.copyWith(
        title: _titleController.text.trim(),
        authors: authorsList.isNotEmpty ? authorsList : ['Unknown'],
        series: _seriesController.text.trim().isNotEmpty ? _seriesController.text.trim() : null,
        sequenceNumber: seq,
        genres: genresList,
        publisher: _publisherController.text.trim().isNotEmpty ? _publisherController.text.trim() : null,
        language: _languageController.text.trim().isNotEmpty ? _languageController.text.trim() : null,
        description: _descriptionController.text.trim().isNotEmpty ? _descriptionController.text.trim() : null,
        narrator: _narratorController.text.trim().isNotEmpty ? _narratorController.text.trim() : null,
        attachToBookId: _forceSeparateBook ? null : widget.job.matchedBook?.id,
        forceSeparateBook: _forceSeparateBook,
      );

      final book = await ref.read(bookRepositoryProvider).commitUpload(widget.job.jobId, update);
      ref.read(libraryProvider.notifier).loadLibrary();

      if (mounted) {
        if (book == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('PDF queued for background processing')),
          );
        }
        Navigator.of(context).pop(book);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = 'Failed to save: $e';
        });
      }
    }
  }

  Future<void> _pickAndUploadCover() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      );
      if (result.isEmpty) return;

      final file = result.first;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return;

      setState(() => _isUploadingCover = true);
      await ref.read(uploadProvider.notifier).replaceJobCover(
        jobId: widget.job.jobId,
        filename: file.name,
        bytes: bytes,
      );

      if (mounted) {
        final colors = ShelfdColors.of(context);
        setState(() {
          _isUploadingCover = false;
          _hasCover = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Cover image updated successfully'),
            backgroundColor: colors.ink,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isUploadingCover = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to upload cover: $e'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    }
  }

  Future<void> _searchAndAutoPopulate() async {
    final result = await showMetadataSearchDialog(
      context,
      initialTitle: _titleController.text.trim().isNotEmpty
          ? _titleController.text.trim()
          : widget.job.metadata.title,
      initialAuthor: _authorController.text.trim().isNotEmpty
          ? _authorController.text.trim()
          : widget.job.metadata.authors.join(', '),
    );

    if (result == null) return;

    if (result.title.isNotEmpty) {
      _titleController.text = result.title;
    }
    if (result.author.isNotEmpty) {
      _authorController.text = result.author;
    }
    if (result.description != null && result.description!.isNotEmpty) {
      _descriptionController.text = result.description!;
    }
    if (result.publisher != null && result.publisher!.isNotEmpty) {
      _publisherController.text = result.publisher!;
    }
    if (result.language != null && result.language!.isNotEmpty) {
      _languageController.text = result.language!;
    }
    if (result.series != null && result.series!.isNotEmpty) {
      _seriesController.text = result.series!;
    }
    if (result.seriesSequence != null && result.seriesSequence!.isNotEmpty) {
      _sequenceController.text = result.seriesSequence!;
    }
    if (result.genres.isNotEmpty) {
      _genresController.text = result.genres.join(', ');
    }

    if (result.coverUrl != null && result.coverUrl!.isNotEmpty) {
      try {
        setState(() {
          _isUploadingCover = true;
          _errorMessage = null;
        });
        final repo = ref.read(bookRepositoryProvider);
        await repo.fetchJobCoverFromUrl(widget.job.jobId, result.coverUrl!);
        if (mounted) {
          setState(() {
            _hasCover = true;
            _isUploadingCover = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _isUploadingCover = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to fetch cover from URL: $e'),
              backgroundColor: Colors.red.shade700,
            ),
          );
        }
      }
    }

    if (mounted) {
      final colors = ShelfdColors.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Auto-populated metadata from ${result.provider}!'),
          backgroundColor: colors.ink,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final isMobile = widget.isBottomSheet || Responsive.isMobile(context);
    final bookRepo = ref.watch(bookRepositoryProvider);
    final coverVersion = ref.watch(uploadProvider.select((s) => s.coverVersions[widget.job.jobId])) ??
        widget.job.updatedAt?.millisecondsSinceEpoch;
    final hasCover = _hasCover || widget.job.hasCover;
    final coverUrl = hasCover ? bookRepo.getUploadJobCoverUrl(widget.job.jobId, version: coverVersion) : null;

    final header = Padding(
      padding: isMobile
          ? const EdgeInsets.fromLTRB(
              AppTokens.space16,
              AppTokens.space8,
              AppTokens.space8,
              AppTokens.space12,
            )
          : const EdgeInsets.fromLTRB(
              AppTokens.space24,
              AppTokens.space20,
              AppTokens.space24,
              AppTokens.space12,
            ),
      child: Row(
        children: [
          if (!isMobile) ...[
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: colors.containerLow,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                border: Border.all(color: colors.border),
              ),
              child: Icon(Icons.edit_note_rounded, color: colors.accentPrimary, size: 20),
            ),
            const SizedBox(width: AppTokens.space12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.job.metadata.bookType == 'audiobook'
                      ? 'Review Staged Audiobook'
                      : (widget.job.metadata.bookType == 'pdf'
                          ? 'Review Staged PDF'
                          : 'Review Staged EPUB'),
                  maxLines: isMobile ? 1 : null,
                  overflow: isMobile ? TextOverflow.ellipsis : null,
                  style: AppTypography.titleSerif(
                    fontSize: isMobile ? 16 : 18,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                  ),
                ),
                if (!isMobile)
                  Text(
                    'Verify and adjust metadata before adding to /library',
                    style: AppTypography.bodySans(fontSize: 12, color: colors.mutedInk),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppTokens.space8),
          OutlinedButton.icon(
            icon: const Icon(Icons.auto_fix_high, size: 16),
            label: const Text('Auto-Fill'),
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.ink,
              side: BorderSide(color: colors.border),
              padding: EdgeInsets.symmetric(
                horizontal: isMobile ? 10 : 12,
                vertical: isMobile ? 6 : 8,
              ),
            ),
            onPressed: _isSaving || _isDiscarding ? null : _searchAndAutoPopulate,
          ),
          const SizedBox(width: AppTokens.space4),
          IconButton(
            icon: Icon(Icons.close_rounded, size: 20, color: colors.mutedInk),
            onPressed: _isSaving || _isDiscarding ? null : () => Navigator.of(context).pop(null),
            tooltip: 'Cancel',
          ),
        ],
      ),
    );

    final leftSummaryColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Cover card
        Tooltip(
          message: 'Click to upload replacement cover',
          child: InkWell(
            onTap: _isUploadingCover ? null : _pickAndUploadCover,
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: isMobile ? 160 : 260,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: colors.containerLow,
                    borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    border: Border.all(color: colors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: coverUrl != null
                      ? ShelfdAuthenticatedImage(
                          imageUrl: coverUrl,
                          fit: BoxFit.contain,
                          errorBuilder: (ctx, err, stack) => _CoverPlaceholder(title: widget.job.metadata.title),
                        )
                      : _CoverPlaceholder(title: widget.job.metadata.title),
                ),
                if (_isUploadingCover)
                  Container(
                    height: isMobile ? 160 : 260,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: Colors.black45,
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                    ),
                    child: const Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      ),
                    ),
                  )
                else
                  Positioned(
                    bottom: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.ink.withValues(alpha: 0.8),
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.camera_alt_outlined, size: 14, color: colors.surface),
                          const SizedBox(width: 4),
                          Text(
                            'Change',
                            style: AppTypography.bodySans(
                              color: colors.surface,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppTokens.space8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.upload_file, size: 14),
                label: const Text('Upload', style: TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.ink,
                  side: BorderSide(color: colors.border),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: _isUploadingCover ? null : _pickAndUploadCover,
              ),
            ),
            const SizedBox(width: AppTokens.space8),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.search, size: 14),
                label: const Text('Search', style: TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.ink,
                  side: BorderSide(color: colors.border),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onPressed: _isSaving || _isDiscarding || _isUploadingCover ? null : _searchAndAutoPopulate,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.space12),

        // File info card
        Container(
          padding: const EdgeInsets.all(AppTokens.space12),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.insert_drive_file_outlined, size: 16, color: colors.mutedInk),
                  const SizedBox(width: AppTokens.space8),
                  Expanded(
                    child: Text(
                      widget.job.filename,
                      style: AppTypography.mono(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  StatusBadge(
                    label: 'Staged',
                    backgroundColor: colors.container,
                    textColor: colors.mutedInk,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppTokens.space12),

        // Amber warning if author missing
        if (_hasMissingAuthorWarning)
          Container(
            padding: const EdgeInsets.all(AppTokens.space12),
            decoration: BoxDecoration(
              color: colors.isDark ? const Color(0xFF3A261B) : const Color(0xFFFFF4E6),
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              border: Border.all(
                color: colors.isDark
                    ? AppTokens.siennaDarkAccent.withValues(alpha: 0.5)
                    : const Color(0xFFFFD8A8),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: colors.isDark ? AppTokens.siennaDarkAccent : const Color(0xFFD9480F),
                ),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Missing Author',
                        style: AppTypography.bodySans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: colors.isDark ? AppTokens.siennaDarkAccent : const Color(0xFFB13600),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'EPUB metadata did not specify an author. Please provide one to ensure proper folder structure.',
                        style: AppTypography.bodySans(
                          fontSize: 11,
                          color: colors.isDark ? colors.secondaryInk : const Color(0xFF8F2A00),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

        // Amber warning if duplicate book
        if (_isDuplicateWarning) ...[
          if (_hasMissingAuthorWarning) const SizedBox(height: AppTokens.space8),
          Container(
            padding: const EdgeInsets.all(AppTokens.space12),
            decoration: BoxDecoration(
              color: colors.isDark ? const Color(0xFF3A261B) : const Color(0xFFFFF4E6),
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              border: Border.all(
                color: colors.isDark
                    ? AppTokens.siennaDarkAccent.withValues(alpha: 0.5)
                    : const Color(0xFFFFD8A8),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: colors.isDark ? AppTokens.siennaDarkAccent : const Color(0xFFD9480F),
                ),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Duplicate Book Detected',
                        style: AppTypography.bodySans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: colors.isDark ? AppTokens.siennaDarkAccent : const Color(0xFFB13600),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'A book with this title and author already exists in your library. Saving will prompt to confirm overwriting.',
                        style: AppTypography.bodySans(
                          fontSize: 11,
                          color: colors.isDark ? colors.secondaryInk : const Color(0xFF8F2A00),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppTokens.space12),

        // Live destination preview box
        Container(
          padding: const EdgeInsets.all(AppTokens.space12),
          decoration: BoxDecoration(
            color: colors.containerLow,
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.folder_outlined, size: 14, color: colors.mutedInk),
                  const SizedBox(width: 6),
                  Text(
                    'DESTINATION PATH',
                    style: AppTypography.labelCaps(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: colors.mutedInk,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SelectableText(
                _currentDestinationPreview,
                style: AppTypography.mono(
                  fontSize: 11,
                  color: colors.accentSecondary,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    const fieldScrollPadding = EdgeInsets.fromLTRB(20, 20, 20, 120);

    final formFields = Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Title
          TextFormField(
            controller: _titleController,
            scrollPadding: fieldScrollPadding,
            decoration: const InputDecoration(
              labelText: 'Title *',
              hintText: 'Enter book title',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Title is required' : null,
          ),
          const SizedBox(height: AppTokens.space16),

          // Author
          TextFormField(
            controller: _authorController,
            scrollPadding: fieldScrollPadding,
            decoration: const InputDecoration(
              labelText: 'Author(s) *',
              hintText: 'e.g. Ursula K. Le Guin',
              helperText: 'Separate multiple authors with commas',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Author is required' : null,
          ),
          const SizedBox(height: AppTokens.space16),

          if (widget.job.metadata.bookType == 'audiobook') ...[
            TextFormField(
              controller: _narratorController,
              scrollPadding: fieldScrollPadding,
              decoration: const InputDecoration(
                labelText: 'Narrator',
                hintText: 'e.g. Frank Muller, Ray Porter',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: AppTokens.space16),
          ],
          if (widget.job.metadata.pageCount != null &&
              widget.job.metadata.pageCount! > 0) ...[
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.space12,
                vertical: AppTokens.space8,
              ),
              decoration: BoxDecoration(
                color: colors.containerLow,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                border: Border.all(color: colors.subtleBorder),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.picture_as_pdf_outlined,
                    size: 16,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Text(
                    '${widget.job.metadata.pageCount} pages',
                    style: AppTypography.mono(fontSize: 12, color: colors.ink),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppTokens.space16),
          ],
          if (widget.job.matchedBook != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTokens.space12,
                vertical: AppTokens.space8,
              ),
              decoration: BoxDecoration(
                color: colors.containerLow,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                border: Border.all(
                  color: colors.accentPrimary.withValues(alpha: 0.4),
                ),
              ),
              child: SwitchListTile(
                key: const Key('upload_dialog_force_separate_toggle'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Attach as companion to "${widget.job.matchedBook!.title}"',
                  style: AppTypography.bodySans(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                  ),
                ),
                subtitle: Text(
                  _forceSeparateBook
                      ? 'Will be imported as a separate book'
                      : 'Turn off to import as a separate book',
                  style: AppTypography.captionSans(
                    fontSize: 11,
                    color: colors.mutedInk,
                  ),
                ),
                value: !_forceSeparateBook,
                onChanged: (attach) =>
                    setState(() => _forceSeparateBook = !attach),
              ),
            ),
            const SizedBox(height: AppTokens.space16),
          ],

          // Series & Sequence row
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  controller: _seriesController,
                  scrollPadding: fieldScrollPadding,
                  decoration: const InputDecoration(
                    labelText: 'Series',
                    hintText: 'e.g. Earthsea Cycle',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space12),
              Expanded(
                flex: 2,
                child: TextFormField(
                  controller: _sequenceController,
                  scrollPadding: fieldScrollPadding,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Volume #',
                    hintText: 'e.g. 1.0',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space16),

          // Genres & Tags
          TextFormField(
            controller: _genresController,
            scrollPadding: fieldScrollPadding,
            decoration: const InputDecoration(
              labelText: 'Genres / Tags',
              hintText: 'e.g. Fantasy, Classic, Magic',
              helperText: 'Comma separated',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: AppTokens.space16),

          // Publisher & Language row
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _publisherController,
                  scrollPadding: fieldScrollPadding,
                  decoration: const InputDecoration(
                    labelText: 'Publisher',
                    hintText: 'e.g. Parnassus Press',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space12),
              Expanded(
                child: TextFormField(
                  controller: _languageController,
                  scrollPadding: fieldScrollPadding,
                  decoration: const InputDecoration(
                    labelText: 'Language',
                    hintText: 'e.g. en',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space16),

          // Description
          TextFormField(
            controller: _descriptionController,
            scrollPadding: fieldScrollPadding,
            maxLines: 4,
            minLines: 2,
            decoration: const InputDecoration(
              labelText: 'Description / Synopsis',
              hintText: 'Brief summary of the work',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
        ],
      ),
    );

    final mediaQuery = MediaQuery.of(context);
    final bottomSafePadding = widget.isBottomSheet && mediaQuery.viewInsets.bottom == 0
        ? mediaQuery.padding.bottom
        : 0.0;

    final discardButton = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.errorText,
        side: BorderSide(color: colors.errorBorder),
        minimumSize: Size(isMobile ? 0 : 100, AppTokens.minTouchTarget),
        padding: EdgeInsets.symmetric(horizontal: isMobile ? AppTokens.space12 : AppTokens.space16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        ),
      ),
      onPressed: _isSaving || _isDiscarding ? null : _discard,
      icon: _isDiscarding
          ? SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: colors.errorText),
            )
          : const Icon(Icons.delete_outline_rounded, size: 18),
      label: const Text('Discard'),
    );

    final saveButton = PrimaryButton(
      label: 'Save & Add to Library',
      icon: Icons.check_circle_outline_rounded,
      isLoading: _isSaving,
      onPressed: _isDiscarding ? null : _commit,
    );

    final actions = Container(
      padding: EdgeInsets.fromLTRB(
        isMobile ? AppTokens.space16 : AppTokens.space24,
        isMobile ? AppTokens.space12 : AppTokens.space16,
        isMobile ? AppTokens.space16 : AppTokens.space24,
        (isMobile ? AppTokens.space12 : AppTokens.space16) + bottomSafePadding,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          discardButton,
          if (isMobile) ...[
            const SizedBox(width: AppTokens.space12),
            Expanded(child: saveButton),
          ] else ...[
            const Spacer(),
            saveButton,
          ],
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.max,
      children: [
        if (widget.isBottomSheet)
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 8, bottom: 4),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        header,
        Divider(color: colors.border, height: 1),
        if (_errorMessage != null)
          Container(
            margin: const EdgeInsets.all(AppTokens.space16),
            padding: const EdgeInsets.all(AppTokens.space12),
            decoration: BoxDecoration(
              color: colors.errorBg,
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              border: Border.all(color: colors.errorBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 18, color: colors.errorText),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Text(
                    _errorMessage!,
                    style: AppTypography.bodySans(fontSize: 12, color: colors.errorText),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scrollController,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.all(isMobile ? AppTokens.space16 : AppTokens.space24),
            child: isMobile
                ? Column(
                    children: [
                      leftSummaryColumn,
                      const SizedBox(height: AppTokens.space20),
                      Divider(color: colors.border),
                      const SizedBox(height: AppTokens.space20),
                      formFields,
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 300,
                        child: leftSummaryColumn,
                      ),
                      const SizedBox(width: AppTokens.space24),
                      Expanded(
                        child: formFields,
                      ),
                    ],
                  ),
          ),
        ),
        actions,
      ],
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  final String title;

  const _CoverPlaceholder({required this.title});

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);

    return Container(
      color: colors.containerLow,
      padding: const EdgeInsets.all(AppTokens.space16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.auto_stories_rounded, size: 48, color: colors.mutedInk),
          const SizedBox(height: AppTokens.space8),
          Text(
            title,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.titleSerif(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: colors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'No cover extracted',
            style: AppTypography.bodySans(fontSize: 11, color: colors.mutedInk),
          ),
        ],
      ),
    );
  }
}
