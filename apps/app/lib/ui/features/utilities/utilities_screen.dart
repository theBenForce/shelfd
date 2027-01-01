import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/book.dart';
import '../../../domain/ingestion.dart';
import '../../../state/utilities_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

String _formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return 'Unknown size';
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  final precision = idx == 0 ? 0 : 1;
  return '${value.toStringAsFixed(precision)} ${units[idx]}';
}

class UtilitiesScreen extends ConsumerStatefulWidget {
  const UtilitiesScreen({super.key});

  @override
  ConsumerState<UtilitiesScreen> createState() => _UtilitiesScreenState();
}

class _UtilitiesScreenState extends ConsumerState<UtilitiesScreen> {
  final Map<String, String> _primaryByGroup = {};
  final Map<String, MergeOptions> _optionsByGroup = {};

  String _primaryForGroup(DuplicateGroup group) {
    final chosen = _primaryByGroup[group.id];
    if (chosen != null && group.books.any((b) => b.id == chosen)) return chosen;
    return group.books.isNotEmpty ? group.books.first.id : '';
  }

  MergeOptions _optionsForGroup(DuplicateGroup group) =>
      _optionsByGroup[group.id] ?? const MergeOptions();

  Future<void> _openOptionsDialog(DuplicateGroup group) async {
    final current = _optionsForGroup(group);
    var transferBookmarks = current.transferBookmarks;
    var transferHighlights = current.transferHighlights;
    var mergeMetadata = current.mergeMetadata;
    var deleteFiles = current.deleteFiles;

    final updated = await showDialog<MergeOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Merge Options'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Transfer bookmarks'),
                  subtitle: const Text('Move bookmarks from duplicates to primary.'),
                  value: transferBookmarks,
                  onChanged: (v) => setLocal(() => transferBookmarks = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Transfer highlights'),
                  subtitle: const Text('Move highlights and notes to primary.'),
                  value: transferHighlights,
                  onChanged: (v) => setLocal(() => transferHighlights = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Merge missing metadata'),
                  subtitle: const Text('Fill blank fields on the primary record.'),
                  value: mergeMetadata,
                  onChanged: (v) => setLocal(() => mergeMetadata = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Delete duplicate files on disk'),
                  subtitle: const Text(
                    'Permanently removes duplicate files after merging.',
                  ),
                  value: deleteFiles,
                  onChanged: (v) => setLocal(() => deleteFiles = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ShelfdPrimaryButton(
              label: 'Save Options',
              onPressed: () => Navigator.pop(
                ctx,
                MergeOptions(
                  transferBookmarks: transferBookmarks,
                  transferHighlights: transferHighlights,
                  mergeMetadata: mergeMetadata,
                  deleteFiles: deleteFiles,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _optionsByGroup[group.id] = updated);
    }
  }

  Future<void> _confirmAndMerge(DuplicateGroup group) async {
    final primaryId = _primaryForGroup(group);
    final primaryBook =
        group.books.where((b) => b.id == primaryId).firstOrNull ?? group.books.first;
    final duplicates = group.books.where((b) => b.id != primaryBook.id).toList();
    if (duplicates.isEmpty) return;
    final options = _optionsForGroup(group);
    final c = context.colors;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Duplicate Merge'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Keep as primary:',
                  style: ShelfdTypography.sans(12, color: c.mutedInk, weight: FontWeight.w600),
                ),
                const SizedBox(height: AppTokens.space1),
                Text(
                  primaryBook.title,
                  style: ShelfdTypography.serif(16, color: c.ink),
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  options.deleteFiles
                      ? 'Books and files to be removed & deleted from disk:'
                      : 'Duplicate records to remove (files will remain on disk):',
                  style: ShelfdTypography.sans(12, color: c.mutedInk, weight: FontWeight.w600),
                ),
                const SizedBox(height: AppTokens.space2),
                for (final dup in duplicates) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: AppTokens.space2),
                    padding: const EdgeInsets.all(AppTokens.space3),
                    decoration: BoxDecoration(
                      color: options.deleteFiles ? c.errorBg : c.containerLow,
                      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                      border: Border.all(
                        color: options.deleteFiles
                            ? c.errorText.withValues(alpha: 0.3)
                            : c.border,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          dup.title,
                          style: ShelfdTypography.sans(
                            13,
                            color: options.deleteFiles ? c.errorText : c.ink,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        for (final entry in _fileSummaries(dup))
                          Text(
                            entry,
                            style: ShelfdTypography.mono(
                              11,
                              color: options.deleteFiles ? c.errorText : c.mutedInk,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: AppTokens.space2),
                ShelfdInlineBanner(
                  kind: options.deleteFiles
                      ? ShelfdBannerKind.error
                      : ShelfdBannerKind.warning,
                  message: options.deleteFiles
                      ? 'Permanent action: ${duplicates.length} duplicate book record(s) and their underlying files listed above will be deleted.'
                      : '${duplicates.length} duplicate book record(s) will be removed. Files on disk will not be deleted.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          if (options.deleteFiles)
            ShelfdDangerButton(
              label: 'Delete Files & Merge',
              icon: Icons.delete_forever_rounded,
              filled: true,
              onPressed: () => Navigator.pop(ctx, true),
            )
          else
            ShelfdPrimaryButton(
              label: 'Confirm Merge',
              icon: Icons.merge_type_rounded,
              onPressed: () => Navigator.pop(ctx, true),
            ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await ref.read(utilitiesControllerProvider.notifier).mergeGroup(
            primaryBookId: primaryBook.id,
            duplicateBookIds: duplicates.map((b) => b.id).toList(),
            options: options,
          );
    }
  }

  List<String> _fileSummaries(Book book) {
    if (book.files.isNotEmpty) {
      return book.files
          .map(
            (f) =>
                '${f.format.toUpperCase()} · ${_formatBytes(f.fileSizeBytes)} · ${f.filePath}',
          )
          .toList();
    }
    final path = book.filePath?.trim();
    return [
      '${book.bookType.toUpperCase()} · ${_formatBytes(book.fileSizeBytes)}'
          '${path != null && path.isNotEmpty ? ' · $path' : ''}',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = ref.watch(utilitiesControllerProvider);
    final desktop = Responsive.isDesktop(context);
    final pad = Responsive.pagePadding(context);
    final scan = state.scanResult;
    final groups = scan?.groups ?? const <DuplicateGroup>[];
    final redundantCopies = scan != null
        ? (scan.totalDuplicateBooks > 0
            ? scan.totalDuplicateBooks
            : groups.fold<int>(
                0,
                (sum, g) => sum + (g.books.length > 1 ? g.books.length - 1 : 0),
              ))
        : 0;

    return Scaffold(
      backgroundColor: c.background,
      appBar: desktop
          ? null
          : ShelfdTopBar(
              title: 'Utilities',
              actions: [
                IconButton(
                  tooltip: 'Scan for Duplicates',
                  icon: Icon(Icons.radar_rounded, color: c.accentPrimary),
                  onPressed: state.isScanning
                      ? null
                      : () => ref
                          .read(utilitiesControllerProvider.notifier)
                          .scanDuplicates(),
                ),
              ],
            ),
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
                    ShelfdPageHeader(
                      title: 'Utilities & Maintenance',
                      subtitle:
                          'Inspect duplicate books, review file paths and sizes, and merge safely.',
                      trailing: ShelfdPrimaryButton(
                        label: 'Scan for Duplicates',
                        icon: Icons.radar_rounded,
                        loading: state.isScanning,
                        onPressed: () => ref
                            .read(utilitiesControllerProvider.notifier)
                            .scanDuplicates(),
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
                  _buildStatusStrip(c, state, groups.length, redundantCopies),
                  const SizedBox(height: AppTokens.space5),
                  if (state.isScanning && scan == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppTokens.space12),
                      child: Center(
                        child: CircularProgressIndicator(color: c.accentPrimary),
                      ),
                    )
                  else if (scan == null)
                    ShelfdEmptyState(
                      icon: Icons.cleaning_services_outlined,
                      title: 'Duplicate Books Finder',
                      message:
                          'Run a scan to detect duplicate editions or overlapping files in your library.',
                      action: ShelfdPrimaryButton(
                        label: 'Scan for Duplicates',
                        icon: Icons.radar_rounded,
                        loading: state.isScanning,
                        onPressed: () => ref
                            .read(utilitiesControllerProvider.notifier)
                            .scanDuplicates(),
                      ),
                    )
                  else if (groups.isEmpty)
                    const ShelfdEmptyState(
                      icon: Icons.verified_outlined,
                      title: 'Library Clean',
                      message: 'No duplicate book groups were found.',
                    )
                  else
                    for (var i = 0; i < groups.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppTokens.space4),
                      _buildGroupCard(c, groups[i], state.isMerging),
                    ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusStrip(
    ShelfdColors c,
    UtilitiesState state,
    int groupCount,
    int redundantCount,
  ) {
    final scanned = state.scanResult != null;
    final badgeLabel = state.isScanning
        ? 'Scanning...'
        : !scanned
            ? 'Not Scanned'
            : (groupCount == 0
                ? 'Library Clean'
                : '$groupCount Groups Found');
    final badgeKind = !scanned || state.isScanning
        ? ShelfdBannerKind.info
        : (groupCount == 0 ? ShelfdBannerKind.success : ShelfdBannerKind.warning);

    return ShelfdSectionCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space5,
        vertical: AppTokens.space4,
      ),
      child: Wrap(
        spacing: AppTokens.space3,
        runSpacing: AppTokens.space2,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.library_books_outlined, size: 18, color: c.accentPrimary),
              const SizedBox(width: AppTokens.space2),
              Text(
                'Duplicate Books Finder',
                style: ShelfdTypography.serif(18, color: c.ink),
              ),
              const SizedBox(width: AppTokens.space3),
              StatusBadge(label: badgeLabel, kind: badgeKind),
            ],
          ),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space1,
            children: [
              StatusBadge(label: 'Groups: $groupCount', kind: ShelfdBannerKind.info),
              StatusBadge(
                label: 'Redundant Copies: $redundantCount',
                kind: redundantCount > 0
                    ? ShelfdBannerKind.warning
                    : ShelfdBannerKind.info,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGroupCard(ShelfdColors c, DuplicateGroup group, bool isMerging) {
    final primaryId = _primaryForGroup(group);
    final options = _optionsForGroup(group);

    return ShelfdSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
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
                    group.matchReason,
                    style: ShelfdTypography.serif(18, color: c.ink),
                  ),
                  StatusBadge(
                    label: '${(group.confidence * 100).round()}% confidence',
                    kind: ShelfdBannerKind.warning,
                  ),
                  if (!options.deleteFiles)
                    const StatusBadge(label: 'Keep Files', kind: ShelfdBannerKind.info),
                ],
              ),
              Wrap(
                spacing: AppTokens.space2,
                runSpacing: AppTokens.space2,
                children: [
                  ShelfdSecondaryButton(
                    label: 'Options',
                    icon: Icons.tune_rounded,
                    onPressed: isMerging ? null : () => _openOptionsDialog(group),
                  ),
                  ShelfdPrimaryButton(
                    label: 'Merge Group',
                    icon: Icons.merge_type_rounded,
                    loading: isMerging,
                    onPressed: group.books.length < 2
                        ? null
                        : () => _confirmAndMerge(group),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space4),
          for (var i = 0; i < group.books.length; i++) ...[
            if (i > 0) const SizedBox(height: AppTokens.space3),
            _CandidateBookCard(
              book: group.books[i],
              isPrimary: group.books[i].id == primaryId,
              fileSummaries: _fileSummaries(group.books[i]),
              onSelectPrimary: () =>
                  setState(() => _primaryByGroup[group.id] = group.books[i].id),
            ),
          ],
        ],
      ),
    );
  }
}

class _CandidateBookCard extends StatelessWidget {
  final Book book;
  final bool isPrimary;
  final List<String> fileSummaries;
  final VoidCallback onSelectPrimary;

  const _CandidateBookCard({
    required this.book,
    required this.isPrimary,
    required this.fileSummaries,
    required this.onSelectPrimary,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: isPrimary ? c.accentContainer : c.containerLow,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      child: InkWell(
        onTap: onSelectPrimary,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Container(
          padding: const EdgeInsets.all(AppTokens.space4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(
              color: isPrimary ? c.accentPrimary : c.border,
              width: isPrimary ? 1.5 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                isPrimary
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: isPrimary ? c.accentPrimary : c.mutedInk,
                size: 20,
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: AppTokens.space2,
                      runSpacing: AppTokens.space1,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          book.title,
                          style: ShelfdTypography.sans(
                            15,
                            color: c.ink,
                            weight: FontWeight.w600,
                          ),
                        ),
                        StatusBadge(
                          label: isPrimary ? 'PRIMARY' : 'DUPLICATE',
                          kind: isPrimary
                              ? ShelfdBannerKind.success
                              : ShelfdBannerKind.info,
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      book.authorDisplay,
                      style: ShelfdTypography.sans(13, color: c.secondaryInk),
                    ),
                    const SizedBox(height: AppTokens.space2),
                    Wrap(
                      spacing: AppTokens.space2,
                      runSpacing: AppTokens.space1,
                      children: [
                        if (book.files.isEmpty)
                          FormatBadge(label: book.bookType)
                        else
                          for (final f in book.files) FormatBadge(label: f.format),
                      ],
                    ),
                    const SizedBox(height: AppTokens.space2),
                    for (final summary in fileSummaries)
                      SelectableText(
                        summary,
                        style: ShelfdTypography.mono(11, color: c.mutedInk),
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
