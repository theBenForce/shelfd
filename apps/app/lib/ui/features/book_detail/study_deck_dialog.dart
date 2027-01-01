import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/book.dart';
import '../../../platform/files/file_saver.dart';
import '../../../state/session_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

enum _StudyDeckOption {
  apkg(
    apiValue: 'apkg',
    label: 'Anki (.apkg)',
    description: 'Ready-to-import Anki package with deck database',
    icon: Icons.style_rounded,
  ),
  csv(
    apiValue: 'csv',
    label: 'CSV (.csv)',
    description: 'Spreadsheet and Anki-compatible UTF-8 flashcards',
    icon: Icons.table_chart_outlined,
  ),
  markdown(
    apiValue: 'markdown',
    label: 'Markdown (.zip)',
    description: 'Obsidian-friendly ZIP vault with linked study notes',
    icon: Icons.description_outlined,
  );

  final String apiValue;
  final String label;
  final String description;
  final IconData icon;

  const _StudyDeckOption({
    required this.apiValue,
    required this.label,
    required this.description,
    required this.icon,
  });
}

/// Dialog for exporting highlights and AI-extracted flashcards as a study deck.
class StudyDeckDialog extends ConsumerStatefulWidget {
  final String bookId;
  final String bookTitle;

  const StudyDeckDialog({
    super.key,
    required this.bookId,
    this.bookTitle = '',
  });

  static Future<void> show(BuildContext context, Book book) {
    return showDialog<void>(
      context: context,
      builder: (_) => StudyDeckDialog(
        bookId: book.id,
        bookTitle: book.title,
      ),
    );
  }

  @override
  ConsumerState<StudyDeckDialog> createState() => _StudyDeckDialogState();
}

class _StudyDeckDialogState extends ConsumerState<StudyDeckDialog> {
  _StudyDeckOption _format = _StudyDeckOption.apkg;
  bool _includeHighlights = true;
  bool _includeAiCards = true;
  bool _isExporting = false;
  String? _error;

  Future<void> _export() async {
    if (!_includeHighlights && !_includeAiCards) {
      setState(() {
        _error = 'Enable highlights, AI cards, or both to export a study deck.';
      });
      return;
    }
    setState(() {
      _isExporting = true;
      _error = null;
    });
    try {
      final res = await ref.read(readerApiProvider).exportStudyDeckBytes(
            widget.bookId,
            format: _format.apiValue,
            includeHighlights: _includeHighlights,
            includeAiCards: _includeAiCards,
          );
      final saved = await saveDownloadedFile(
        res.bytes,
        res.filename,
        mimeType: res.mimeType,
      );
      if (!mounted) return;
      showShelfdToast(
        context,
        saved
            ? 'Exported ${res.filename}'
            : 'Study deck generated (${res.filename}), but saving is unsupported on this device.',
        kind: saved ? ShelfdBannerKind.success : ShelfdBannerKind.warning,
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isExporting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppTokens.space5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Export Study Deck',
                          style: ShelfdTypography.serif(22, color: c.ink),
                        ),
                        if (widget.bookTitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.bookTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ShelfdTypography.sans(
                              13,
                              color: c.mutedInk,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _isExporting
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: c.secondaryInk),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space4),
              Text(
                'Format',
                style: ShelfdTypography.sans(
                  13,
                  color: c.secondaryInk,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppTokens.space2),
              for (final option in _StudyDeckOption.values) ...[
                _FormatOptionTile(
                  option: option,
                  selected: _format == option,
                  onTap: _isExporting
                      ? null
                      : () => setState(() => _format = option),
                ),
                const SizedBox(height: AppTokens.space2),
              ],
              const SizedBox(height: AppTokens.space2),
              Divider(color: c.subtleBorder, height: 1),
              const SizedBox(height: AppTokens.space2),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Include highlights',
                  style: ShelfdTypography.sans(
                    14,
                    color: c.ink,
                    weight: FontWeight.w500,
                  ),
                ),
                subtitle: Text(
                  'Include your saved highlights and notes',
                  style: ShelfdTypography.sans(12, color: c.mutedInk),
                ),
                value: _includeHighlights,
                activeThumbColor: c.accentPrimary,
                onChanged: _isExporting
                    ? null
                    : (v) => setState(() => _includeHighlights = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Include AI cards',
                  style: ShelfdTypography.sans(
                    14,
                    color: c.ink,
                    weight: FontWeight.w500,
                  ),
                ),
                subtitle: Text(
                  'Generate concept flashcards from the book text',
                  style: ShelfdTypography.sans(12, color: c.mutedInk),
                ),
                value: _includeAiCards,
                activeThumbColor: c.accentPrimary,
                onChanged: _isExporting
                    ? null
                    : (v) => setState(() => _includeAiCards = v),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppTokens.space3),
                ShelfdInlineBanner(
                  kind: ShelfdBannerKind.error,
                  message: _error!,
                  onDismiss: () => setState(() => _error = null),
                ),
              ],
              const SizedBox(height: AppTokens.space5),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isExporting
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: AppTokens.space2),
                  ShelfdPrimaryButton(
                    label: 'Export Study Deck',
                    icon: Icons.download_rounded,
                    loading: _isExporting,
                    onPressed: _export,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FormatOptionTile extends StatelessWidget {
  final _StudyDeckOption option;
  final bool selected;
  final VoidCallback? onTap;

  const _FormatOptionTile({
    required this.option,
    required this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.accentContainer : c.containerLow,
      borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.space3,
            vertical: AppTokens.space3,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            border: Border.all(
              color: selected ? c.accentPrimary : c.border,
            ),
          ),
          child: Row(
            children: [
              Icon(
                option.icon,
                size: 20,
                color: selected ? c.accentPrimary : c.secondaryInk,
              ),
              const SizedBox(width: AppTokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.label,
                      style: ShelfdTypography.sans(
                        14,
                        color: selected ? c.accentPrimary : c.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      option.description,
                      style: ShelfdTypography.sans(12, color: c.mutedInk),
                    ),
                  ],
                ),
              ),
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 20,
                color: selected ? c.accentPrimary : c.mutedInk,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
