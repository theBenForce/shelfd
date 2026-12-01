import 'package:flutter/material.dart';
import '../../../../data/models/highlight.dart';
import '../../../core/theme.dart';
import '../../../core/tokens.dart';
import '../../../core/typography.dart';

class ReaderAddNoteSheet extends StatefulWidget {
  final String selectedText;
  final String? initialNote;
  final KindleHighlightColor? initialColor;
  final void Function(KindleHighlightColor color, String? note) onSave;

  const ReaderAddNoteSheet({
    super.key,
    required this.selectedText,
    this.initialNote,
    this.initialColor,
    required this.onSave,
  });

  @override
  State<ReaderAddNoteSheet> createState() => _ReaderAddNoteSheetState();
}

class _ReaderAddNoteSheetState extends State<ReaderAddNoteSheet> {
  late final TextEditingController _controller;
  late KindleHighlightColor _selectedColor;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialNote ?? '');
    _selectedColor = widget.initialColor ?? KindleHighlightColor.yellow;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(
        left: AppTokens.space24,
        right: AppTokens.space24,
        top: AppTokens.space20,
        bottom: AppTokens.space24 + bottomInset,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  widget.initialNote != null ? 'Edit Note' : 'Add Note',
                  style: AppTypography.titleSerif(fontSize: 18, color: colors.ink),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, size: 20, color: colors.mutedInk),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.space12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: colors.containerLow,
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                border: Border(
                  left: BorderSide(
                    color: _selectedColor.darkColor,
                    width: 3.5,
                  ),
                ),
              ),
              child: Text(
                '“${widget.selectedText.trim()}”',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodySans(
                  fontSize: 13,
                  color: colors.ink,
                ).copyWith(fontStyle: FontStyle.italic),
              ),
            ),
            const SizedBox(height: AppTokens.space16),
            Text('Highlight Color', style: AppTypography.labelCaps(color: colors.mutedInk)),
            const SizedBox(height: AppTokens.space8),
            Row(
              children: KindleHighlightColor.values.map((c) {
                final isSelected = c == _selectedColor;
                return GestureDetector(
                  onTap: () => setState(() => _selectedColor = c),
                  child: Container(
                    margin: const EdgeInsets.only(right: 12),
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isSelected ? colors.accentPrimary : Colors.transparent,
                        width: 2,
                      ),
                    ),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: c.cardColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black.withValues(alpha: 0.2),
                          width: 1.5,
                        ),
                      ),
                      child: isSelected
                          ? Icon(Icons.check_rounded, size: 16, color: c.darkColor)
                          : null,
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: AppTokens.space16),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 3,
              style: AppTypography.bodySans(fontSize: 14, color: colors.ink),
              decoration: InputDecoration(
                hintText: 'Add a personal note or reflection...',
                hintStyle: AppTypography.bodySans(fontSize: 14, color: colors.mutedInk),
                filled: true,
                fillColor: colors.containerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                  borderSide: BorderSide(color: colors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                  borderSide: BorderSide(color: colors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                  borderSide: BorderSide(color: colors.accentPrimary, width: 1.5),
                ),
                contentPadding: const EdgeInsets.all(AppTokens.space12),
              ),
            ),
            const SizedBox(height: AppTokens.space20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(foregroundColor: colors.secondaryInk),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: AppTokens.space12),
                ElevatedButton.icon(
                  onPressed: () {
                    final note = _controller.text.trim();
                    widget.onSave(_selectedColor, note.isNotEmpty ? note : null);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accentPrimary,
                    foregroundColor: colors.onAccent,
                  ),
                  icon: const Icon(Icons.check_rounded, size: 16),
                  label: const Text('Save Note'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class ReaderExistingHighlightSheet extends StatelessWidget {
  final Highlight highlight;
  final VoidCallback onDelete;

  const ReaderExistingHighlightSheet({
    super.key,
    required this.highlight,
    required this.onDelete,
  });

  String? _formatLocationLabel() {
    if (highlight.format == 'pdf' && highlight.pageNumber != null) {
      return 'PDF • Page ${highlight.pageNumber}';
    }
    final loc = highlight.location;
    if (loc == null || loc.isEmpty) return null;
    if (highlight.format == 'pdf') {
      final parsed = highlight.pdfLocation;
      if (parsed != null) return 'PDF • Page ${parsed.page}';
    }
    return 'Location: $loc';
  }

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);
    final color = highlight.highlightColor;
    final locationLabel = _formatLocationLabel();

    return Padding(
      padding: const EdgeInsets.all(AppTokens.space24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: color.cardColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black.withValues(alpha: 0.2)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('Highlight', style: AppTypography.titleSerif(fontSize: 18, color: colors.ink)),
                ],
              ),
              IconButton(
                icon: Icon(Icons.close_rounded, size: 20, color: colors.mutedInk),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppTokens.space12),
            decoration: BoxDecoration(
              color: colors.isDark
                  ? color.darkColor.withValues(alpha: 0.25)
                  : color.cardColor.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
              border: Border(
                left: BorderSide(
                  color: color.darkColor,
                  width: 3.5,
                ),
              ),
            ),
            child: Text(
              '“${highlight.selectedText}”',
              style: AppTypography.bodySans(
                fontSize: 14,
                color: colors.ink,
              ).copyWith(fontStyle: FontStyle.italic),
            ),
          ),
          const SizedBox(height: AppTokens.space16),
          if (highlight.note != null && highlight.note!.isNotEmpty) ...[
            Text('Note', style: AppTypography.labelCaps(color: colors.mutedInk)),
            const SizedBox(height: AppTokens.space8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppTokens.space12),
              decoration: BoxDecoration(
                color: colors.containerLow,
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                border: Border.all(color: colors.subtleBorder),
              ),
              child: Text(
                highlight.note!,
                style: AppTypography.bodySans(fontSize: 14, color: colors.ink),
              ),
            ),
            const SizedBox(height: AppTokens.space16),
          ],
          if (locationLabel != null) ...[
            Text(
              locationLabel,
              style: AppTypography.mono(fontSize: 11, color: colors.mutedInk),
            ),
            const SizedBox(height: AppTokens.space16),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onDelete,
              icon: Icon(Icons.delete_outline_rounded, size: 18, color: colors.errorText),
              label: Text('Delete Highlight', style: TextStyle(color: colors.errorText)),
            ),
          ),
        ],
      ),
    );
  }
}
