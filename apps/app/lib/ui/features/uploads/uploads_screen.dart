import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../domain/ingestion.dart';
import '../../../platform/files/book_file_picker.dart';
import '../../../state/session_controller.dart';
import '../../../state/upload_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';
import '../plugins/plugin_action_dialog.dart';

class UploadsScreen extends ConsumerStatefulWidget {
  const UploadsScreen({super.key});

  @override
  ConsumerState<UploadsScreen> createState() => _UploadsScreenState();
}

class _UploadsScreenState extends ConsumerState<UploadsScreen> {
  bool _dragging = false;
  String? _selectedJobId;

  Future<void> _browseFiles() async {
    final files = await pickBookFiles();
    if (files.isNotEmpty && mounted) {
      await ref.read(uploadControllerProvider.notifier).enqueueFiles(files);
    }
  }

  Future<void> _selectFolder() async {
    final files = await pickFolderForBooks();
    if (files.isNotEmpty && mounted) {
      await ref.read(uploadControllerProvider.notifier).enqueueFiles(files);
    }
  }

  Future<void> _handleDrop(DropDoneDetails details) async {
    setState(() => _dragging = false);
    final books = <PickedBookFile>[];
    final covers = <PickedBookFile>[];
    for (final item in details.files) {
      if (!kIsWeb && item.path.isNotEmpty) {
        final scanned = await scanPathForBooks(item.path);
        if (scanned.isNotEmpty) {
          books.addAll(scanned);
          continue;
        }
      }
      final picked = PickedBookFile(
        name: item.name,
        path: item.path.isNotEmpty ? item.path : null,
        readBytes: item.readAsBytes,
      );
      if (isSupportedBookFile(item.name)) {
        books.add(picked);
      } else if (isSupportedCoverFile(item.name)) {
        covers.add(picked);
      }
    }
    if (books.isEmpty || !mounted) return;
    final matched = matchLooseFilesWithCovers(books, covers);
    await ref.read(uploadControllerProvider.notifier).enqueueFiles(matched);
  }

  Future<void> _confirmClearQueue(List<StagedUploadJob> jobs) async {
    if (jobs.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Upload Queue?'),
        content: Text('Discard all ${jobs.length} staged item(s)?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ShelfdDangerButton(
            label: 'Clear Queue',
            filled: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final notifier = ref.read(uploadControllerProvider.notifier);
    for (final job in List<StagedUploadJob>.of(jobs)) {
      await notifier.discardJob(job.jobId);
    }
  }

  void _openMobileEditor(String jobId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Consumer(
        builder: (ctx, sheetRef, _) {
          final liveJob = sheetRef
              .watch(uploadControllerProvider)
              .stagedJobs
              .where((j) => j.jobId == jobId)
              .firstOrNull;
          if (liveJob == null) return const SizedBox.shrink();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.85,
            maxChildSize: 0.95,
            minChildSize: 0.5,
            builder: (_, scrollCtrl) => SingleChildScrollView(
              controller: scrollCtrl,
              padding: EdgeInsets.fromLTRB(
                AppTokens.space4,
                AppTokens.space4,
                AppTokens.space4,
                MediaQuery.viewInsetsOf(ctx).bottom + AppTokens.space6,
              ),
              child: _StagedMetadataEditor(
                key: ValueKey(liveJob.jobId),
                job: liveJob,
                onCloseAfterAction: () => Navigator.pop(ctx),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = ref.watch(uploadControllerProvider);
    final autoCommit = ref.watch(
      readerPreferencesProvider.select((p) => p.autoCommitUploads),
    );
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);

    final selectedJob = state.stagedJobs
            .where((j) => j.jobId == _selectedJobId)
            .firstOrNull ??
        state.stagedJobs.firstOrNull;
    final queueEmpty = state.stagedJobs.isEmpty && state.pending.isEmpty;

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop
          ? null
          : ShelfdTopBar(
              title: 'Uploads',
              actions: [
                _AutoAddControl(
                  value: autoCommit,
                  compact: true,
                  onChanged: (v) => ref
                      .read(readerPreferencesProvider.notifier)
                      .setAutoCommitUploads(v),
                ),
              ],
            ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: AppTokens.maxLibraryWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (desktop) ...[
                    ShelfdPageHeader(
                      title: 'Uploads & Ingestion',
                      subtitle:
                          'Drop ebooks or audiobooks to stage metadata before adding to your library.',
                      trailing: _AutoAddControl(
                        value: autoCommit,
                        onChanged: (v) => ref
                            .read(readerPreferencesProvider.notifier)
                            .setAutoCommitUploads(v),
                      ),
                    ),
                    const SizedBox(height: AppTokens.space6),
                  ],
                  if (state.errorMessage != null) ...[
                    ShelfdInlineBanner(
                      kind: ShelfdBannerKind.error,
                      message: state.errorMessage!,
                    ),
                    const SizedBox(height: AppTokens.space4),
                  ],
                  if (state.lastNotice != null) ...[
                    ShelfdInlineBanner(
                      kind: ShelfdBannerKind.success,
                      message: state.lastNotice!,
                    ),
                    const SizedBox(height: AppTokens.space4),
                  ],
                  const PluginJobsBanner(),
                  _buildDropzone(c, queueEmpty: queueEmpty),
                  if (state.pending.isNotEmpty) ...[
                    const SizedBox(height: AppTokens.space4),
                    _buildPendingRows(c, state.pending),
                  ],
                  if (state.stagedJobs.isNotEmpty) ...[
                    const SizedBox(height: AppTokens.space5),
                    _buildQueueToolbar(c, state),
                    const SizedBox(height: AppTokens.space4),
                    if (desktop)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: _buildStagedList(
                              c,
                              state.stagedJobs,
                              selectedJob?.jobId,
                              desktop: true,
                            ),
                          ),
                          const SizedBox(width: AppTokens.space5),
                          if (selectedJob != null)
                            Expanded(
                              flex: 6,
                              child: _StagedMetadataEditor(
                                key: ValueKey(selectedJob.jobId),
                                job: selectedJob,
                              ),
                            ),
                        ],
                      )
                    else
                      _buildStagedList(
                        c,
                        state.stagedJobs,
                        selectedJob?.jobId,
                        desktop: false,
                      ),
                  ],
                  if (state.recentJobs.isNotEmpty) ...[
                    const SizedBox(height: AppTokens.space6),
                    _buildRecentJobs(c, state.recentJobs),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDropzone(ShelfdColors c, {required bool queueEmpty}) {
    final actions = Wrap(
      spacing: AppTokens.space2,
      runSpacing: AppTokens.space2,
      alignment: queueEmpty ? WrapAlignment.center : WrapAlignment.end,
      children: [
        ShelfdPrimaryButton(
          label: 'Browse Files',
          icon: Icons.upload_file_rounded,
          onPressed: _browseFiles,
        ),
        ShelfdSecondaryButton(
          label: 'Select Folder',
          icon: Icons.folder_open_rounded,
          onPressed: _selectFolder,
        ),
        ShelfdSecondaryButton(
          label: 'Browse Storefronts',
          icon: Icons.explore_outlined,
          onPressed: () => context.go('/plugins/catalog'),
        ),
      ],
    );

    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: _handleDrop,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: EdgeInsets.all(queueEmpty ? AppTokens.space8 : AppTokens.space4),
        decoration: BoxDecoration(
          color: _dragging ? c.accentContainer : c.surface,
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          border: Border.all(
            color: _dragging ? c.accentPrimary : c.border,
            width: _dragging ? 2 : 1,
          ),
        ),
        child: queueEmpty
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: c.accentContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.cloud_upload_outlined,
                      size: 28,
                      color: c.accentPrimary,
                    ),
                  ),
                  const SizedBox(height: AppTokens.space4),
                  Text(
                    'Drop EPUB, PDF, or Audiobook files here',
                    textAlign: TextAlign.center,
                    style: ShelfdTypography.serif(22, color: c.ink),
                  ),
                  const SizedBox(height: AppTokens.space2),
                  Text(
                    'Drag files or folders from your device, or pick a source below.',
                    textAlign: TextAlign.center,
                    style: ShelfdTypography.sans(14, color: c.mutedInk),
                  ),
                  const SizedBox(height: AppTokens.space5),
                  actions,
                ],
              )
            : Wrap(
                spacing: AppTokens.space3,
                runSpacing: AppTokens.space3,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.cloud_upload_outlined,
                        color: c.accentPrimary,
                        size: 20,
                      ),
                      const SizedBox(width: AppTokens.space2),
                      Text(
                        'Drop more files or add from:',
                        style: ShelfdTypography.sans(
                          14,
                          color: c.secondaryInk,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  actions,
                ],
              ),
      ),
    );
  }

  Widget _buildPendingRows(ShelfdColors c, List<PendingUploadItem> items) {
    return ShelfdSectionCard(
      title: 'Uploading (${items.length})',
      icon: Icons.upload_rounded,
      padding: const EdgeInsets.all(AppTokens.space4),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space3),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        items[i].filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(
                          13,
                          color: c.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (items[i].errorMessage != null)
                        Text(
                          items[i].errorMessage!,
                          style: ShelfdTypography.sans(12, color: c.errorText),
                        )
                      else ...[
                        LinearProgressIndicator(
                          value: items[i].bytesTotal > 0 ? items[i].progress : null,
                          color: c.accentPrimary,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          items[i].bytesTotal > 0
                              ? '${(items[i].progress * 100).round()}%'
                              : 'Streaming...',
                          style: ShelfdTypography.mono(11, color: c.mutedInk),
                        ),
                      ],
                    ],
                  ),
                ),
                if (items[i].errorMessage != null)
                  IconButton(
                    tooltip: 'Dismiss upload error',
                    icon: Icon(Icons.close_rounded, color: c.errorText),
                    onPressed: () => ref
                        .read(uploadControllerProvider.notifier)
                        .dismissPending(items[i].id),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQueueToolbar(ShelfdColors c, UploadState state) {
    final readyCount = state.readyJobs.length;
    final incompleteCount = state.stagedJobs.length - readyCount;
    return Wrap(
      spacing: AppTokens.space3,
      runSpacing: AppTokens.space2,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Wrap(
          spacing: AppTokens.space2,
          runSpacing: AppTokens.space1,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Queue (${state.stagedJobs.length})',
              style: ShelfdTypography.serif(20, color: c.ink),
            ),
            StatusBadge(
              label: '$readyCount Ready',
              kind: ShelfdBannerKind.success,
            ),
            if (incompleteCount > 0)
              StatusBadge(
                label: '$incompleteCount Incomplete',
                kind: ShelfdBannerKind.warning,
              ),
          ],
        ),
        Wrap(
          spacing: AppTokens.space2,
          runSpacing: AppTokens.space2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              tooltip: 'Refresh queue',
              icon: Icon(Icons.refresh_rounded, color: c.secondaryInk),
              onPressed: () =>
                  ref.read(uploadControllerProvider.notifier).refreshStagedJobs(),
            ),
            ShelfdSecondaryButton(
              label: 'Clear Queue',
              onPressed: state.isCommitting
                  ? null
                  : () => _confirmClearQueue(state.stagedJobs),
            ),
            ShelfdPrimaryButton(
              label: 'Approve All Ready ($readyCount)',
              icon: Icons.done_all_rounded,
              loading: state.isCommitting,
              onPressed: readyCount == 0
                  ? null
                  : () => ref
                      .read(uploadControllerProvider.notifier)
                      .approveAllReady(),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStagedList(
    ShelfdColors c,
    List<StagedUploadJob> jobs,
    String? selectedId, {
    required bool desktop,
  }) {
    return Column(
      children: [
        for (var i = 0; i < jobs.length; i++) ...[
          if (i > 0) const SizedBox(height: AppTokens.space3),
          _StagedJobCard(
            job: jobs[i],
            selected: desktop && jobs[i].jobId == selectedId,
            coverUrl: jobs[i].hasCover
                ? ref
                    .read(uploadControllerProvider.notifier)
                    .buildJobCoverUrl(jobs[i].jobId)
                : null,
            onTap: () {
              setState(() => _selectedJobId = jobs[i].jobId);
              if (!desktop) _openMobileEditor(jobs[i].jobId);
            },
          ),
        ],
      ],
    );
  }

  Widget _buildRecentJobs(ShelfdColors c, List<StagedUploadJob> jobs) {
    return ShelfdSectionCard(
      title: 'Recent Jobs',
      icon: Icons.history_rounded,
      padding: const EdgeInsets.all(AppTokens.space4),
      child: Column(
        children: [
          for (var i = 0; i < jobs.length; i++) ...[
            if (i > 0) Divider(color: c.subtleBorder, height: AppTokens.space3),
            Row(
              children: [
                FormatBadge(label: jobs[i].formatBadgeLabel),
                const SizedBox(width: AppTokens.space3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        jobs[i].metadata.title.isNotEmpty &&
                                jobs[i].metadata.title != 'Untitled'
                            ? jobs[i].metadata.title
                            : jobs[i].filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(
                          13,
                          color: c.ink,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        jobs[i].filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.mono(11, color: c.mutedInk),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppTokens.space2),
                StatusBadge(
                  label: jobs[i].status.toUpperCase(),
                  kind: _jobStatusKind(jobs[i].status),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  ShelfdBannerKind _jobStatusKind(String status) => switch (status.toLowerCase()) {
        'completed' || 'committed' => ShelfdBannerKind.success,
        'failed' || 'error' => ShelfdBannerKind.error,
        'queued' || 'processing' => ShelfdBannerKind.info,
        _ => ShelfdBannerKind.warning,
      };
}

class _AutoAddControl extends StatelessWidget {
  final bool value;
  final bool compact;
  final ValueChanged<bool> onChanged;

  const _AutoAddControl({
    required this.value,
    this.compact = false,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Auto-add',
          style: ShelfdTypography.sans(
            compact ? 12 : 13,
            color: c.secondaryInk,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: AppTokens.space1),
        Switch(
          value: value,
          activeThumbColor: c.accentPrimary,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _StagedJobCard extends StatelessWidget {
  final StagedUploadJob job;
  final bool selected;
  final String? coverUrl;
  final VoidCallback onTap;

  const _StagedJobCard({
    required this.job,
    required this.selected,
    required this.coverUrl,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.accentContainer : c.surface,
      borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusLg),
            border: Border.all(
              color: selected ? c.accentPrimary : c.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                child: SizedBox(
                  width: 48,
                  height: 72,
                  child: ShelfdAuthenticatedImage(url: coverUrl),
                ),
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        FormatBadge(label: job.formatBadgeLabel),
                        const SizedBox(width: AppTokens.space2),
                        if (job.isDuplicate)
                          const StatusBadge(
                            label: 'DUPLICATE',
                            kind: ShelfdBannerKind.warning,
                          )
                        else if (job.warnings.isNotEmpty)
                          StatusBadge(
                            label: '${job.warnings.length} WARN',
                            kind: ShelfdBannerKind.warning,
                          ),
                      ],
                    ),
                    const SizedBox(height: AppTokens.space1),
                    Text(
                      job.metadata.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ShelfdTypography.serif(16, color: c.ink),
                    ),
                    Text(
                      job.metadata.primaryAuthor,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ShelfdTypography.sans(13, color: c.secondaryInk),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      job.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ShelfdTypography.mono(10, color: c.mutedInk),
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

class _StagedMetadataEditor extends ConsumerStatefulWidget {
  final StagedUploadJob job;
  final VoidCallback? onCloseAfterAction;

  const _StagedMetadataEditor({
    super.key,
    required this.job,
    this.onCloseAfterAction,
  });

  @override
  ConsumerState<_StagedMetadataEditor> createState() =>
      _StagedMetadataEditorState();
}

class _StagedMetadataEditorState extends ConsumerState<_StagedMetadataEditor> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _authorsCtrl;
  late final TextEditingController _seriesCtrl;
  late final TextEditingController _seqCtrl;
  late final TextEditingController _genresCtrl;
  late final TextEditingController _topicsCtrl;
  late final TextEditingController _synopsisCtrl;
  bool _uploadingCover = false;

  @override
  void initState() {
    super.initState();
    final m = widget.job.metadata;
    _titleCtrl = TextEditingController(text: m.title);
    _authorsCtrl = TextEditingController(text: m.authors.join(', '));
    _seriesCtrl = TextEditingController(text: m.series ?? '');
    _seqCtrl = TextEditingController(
      text: m.sequenceNumber != null ? m.sequenceNumber.toString() : '',
    );
    _genresCtrl = TextEditingController(text: m.genres.join(', '));
    _topicsCtrl = TextEditingController(text: m.topics.join(', '));
    _synopsisCtrl = TextEditingController(text: m.description ?? '');
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _authorsCtrl.dispose();
    _seriesCtrl.dispose();
    _seqCtrl.dispose();
    _genresCtrl.dispose();
    _topicsCtrl.dispose();
    _synopsisCtrl.dispose();
    super.dispose();
  }

  List<String> _splitCsv(String raw) =>
      raw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  StagedMetadata _buildDraft() {
    final base = widget.job.metadata;
    final series = _seriesCtrl.text.trim();
    final seq = double.tryParse(_seqCtrl.text.trim());
    final authors = _splitCsv(_authorsCtrl.text);
    return base.copyWith(
      title: _titleCtrl.text.trim().isEmpty ? 'Untitled' : _titleCtrl.text.trim(),
      authors: authors.isEmpty ? const ['Unknown'] : authors,
      series: series.isEmpty ? null : series,
      clearSeries: series.isEmpty,
      sequenceNumber: seq,
      clearSequenceNumber: seq == null,
      genres: _splitCsv(_genresCtrl.text),
      topics: _splitCsv(_topicsCtrl.text),
      description: _synopsisCtrl.text.trim(),
    );
  }

  void _syncDraft() {
    ref
        .read(uploadControllerProvider.notifier)
        .updateJobMetadata(widget.job.jobId, _buildDraft());
  }

  Future<void> _uploadCover() async {
    try {
      List<int>? bytes;
      String? filename;
      if (kIsWeb) {
        final f = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        );
        if (f == null) return;
        filename = f.name;
        bytes = await f.readAsBytes();
      } else {
        final f = await pickSingleFile(
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        );
        if (f == null) return;
        filename = f.name;
        bytes = f.bytes ?? (f.readBytes != null ? await f.readBytes!() : null);
      }
      if (bytes == null || bytes.isEmpty) return;
      setState(() => _uploadingCover = true);
      await ref
          .read(uploadControllerProvider.notifier)
          .uploadJobCover(widget.job.jobId, bytes, filename);
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    } finally {
      if (mounted) setState(() => _uploadingCover = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final job = widget.job;
    final isCommitting =
        ref.watch(uploadControllerProvider.select((s) => s.isCommitting));
    final coverUrl = job.hasCover
        ? ref.read(uploadControllerProvider.notifier).buildJobCoverUrl(job.jobId)
        : null;

    return ShelfdSectionCard(
      title: 'Metadata Inspector',
      badge: FormatBadge(label: job.formatBadgeLabel),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (job.isDuplicate || job.matchedBook != null) ...[
            ShelfdInlineBanner(
              kind: ShelfdBannerKind.warning,
              message: job.matchedBook != null
                  ? 'Possible match with "${job.matchedBook!.title}" in your library.'
                  : 'This file may duplicate an existing book in your library.',
            ),
            const SizedBox(height: AppTokens.space3),
          ],
          for (final w in job.warnings) ...[
            ShelfdInlineBanner(kind: ShelfdBannerKind.warning, message: w),
            const SizedBox(height: AppTokens.space2),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                child: SizedBox(
                  width: 56,
                  height: 84,
                  child: ShelfdAuthenticatedImage(url: coverUrl),
                ),
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.destinationPath,
                      style: ShelfdTypography.mono(11, color: c.mutedInk),
                    ),
                    const SizedBox(height: AppTokens.space2),
                    ShelfdSecondaryButton(
                      label: _uploadingCover ? 'Uploading...' : 'Upload Cover',
                      icon: Icons.image_outlined,
                      onPressed: _uploadingCover ? null : _uploadCover,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space4),
          TextField(
            controller: _titleCtrl,
            decoration: const InputDecoration(labelText: 'Title'),
            onChanged: (_) => _syncDraft(),
          ),
          const SizedBox(height: AppTokens.space3),
          TextField(
            controller: _authorsCtrl,
            decoration: const InputDecoration(
              labelText: 'Authors (comma-separated)',
            ),
            onChanged: (_) => _syncDraft(),
          ),
          const SizedBox(height: AppTokens.space3),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _seriesCtrl,
                  decoration: const InputDecoration(labelText: 'Series'),
                  onChanged: (_) => _syncDraft(),
                ),
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _seqCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Sequence'),
                  onChanged: (_) => _syncDraft(),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space3),
          TextField(
            controller: _genresCtrl,
            decoration: const InputDecoration(
              labelText: 'Genres (comma-separated)',
            ),
            onChanged: (_) => _syncDraft(),
          ),
          const SizedBox(height: AppTokens.space3),
          TextField(
            controller: _topicsCtrl,
            decoration: const InputDecoration(
              labelText: 'Topics (comma-separated)',
            ),
            onChanged: (_) => _syncDraft(),
          ),
          const SizedBox(height: AppTokens.space3),
          TextField(
            controller: _synopsisCtrl,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Synopsis'),
            onChanged: (_) => _syncDraft(),
          ),
          const SizedBox(height: AppTokens.space5),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            alignment: WrapAlignment.spaceBetween,
            children: [
              ShelfdDangerButton(
                label: 'Discard',
                icon: Icons.delete_outline_rounded,
                onPressed: isCommitting
                    ? null
                    : () async {
                        await ref
                            .read(uploadControllerProvider.notifier)
                            .discardJob(job.jobId);
                        widget.onCloseAfterAction?.call();
                      },
              ),
              ShelfdPrimaryButton(
                label: 'Approve & Add',
                icon: Icons.check_rounded,
                loading: isCommitting,
                onPressed: () async {
                  final draft = _buildDraft();
                  await ref
                      .read(uploadControllerProvider.notifier)
                      .commitJob(job.jobId, override: draft);
                  widget.onCloseAfterAction?.call();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
