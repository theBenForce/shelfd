import 'package:flutter/material.dart';
import '../../../../data/models/highlight.dart';
import '../../../core/theme.dart';

class KindleSelectionToolbar extends StatelessWidget {
  final TextSelectionToolbarAnchors anchors;
  final ValueChanged<KindleHighlightColor> onColorSelected;
  final VoidCallback onAddNote;
  final VoidCallback onCopy;
  final VoidCallback? onDelete;
  final KindleHighlightColor? selectedColor;

  const KindleSelectionToolbar({
    super.key,
    required this.anchors,
    required this.onColorSelected,
    required this.onAddNote,
    required this.onCopy,
    this.onDelete,
    this.selectedColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = ShelfdColors.of(context);

    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      toolbarBuilder: (context, child) {
        return Material(
          color: colors.surface,
          elevation: 6,
          shadowColor: colors.cardShadowColor,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: colors.border),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: child,
          ),
        );
      },
      children: [
        for (final color in KindleHighlightColor.values)
          _ColorButton(
            color: color,
            isSelected: color == selectedColor,
            onPressed: () => onColorSelected(color),
          ),
        Container(
          width: 1,
          height: 20,
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          color: colors.subtleBorder,
        ),
        IconButton(
          icon: Icon(Icons.edit_note_rounded, size: 20, color: colors.ink),
          tooltip: selectedColor != null ? 'Edit Note' : 'Add Note',
          padding: const EdgeInsets.symmetric(horizontal: 8),
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          onPressed: onAddNote,
        ),
        IconButton(
          icon: Icon(Icons.copy_rounded, size: 18, color: colors.ink),
          tooltip: 'Copy',
          padding: const EdgeInsets.symmetric(horizontal: 8),
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          onPressed: onCopy,
        ),
        if (onDelete != null) ...[
          Container(
            width: 1,
            height: 20,
            margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            color: colors.subtleBorder,
          ),
          IconButton(
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: colors.errorText),
            tooltip: 'Delete Highlight',
            padding: const EdgeInsets.symmetric(horizontal: 8),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: onDelete,
          ),
        ],
      ],
    );
  }
}

class _ColorButton extends StatelessWidget {
  final KindleHighlightColor color;
  final VoidCallback onPressed;
  final bool isSelected;

  const _ColorButton({
    required this.color,
    required this.onPressed,
    this.isSelected = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '${color.label} Highlight',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: color.cardColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: isSelected
                      ? Colors.black87
                      : Colors.black.withValues(alpha: 0.25),
                  width: isSelected ? 2.5 : 1.5,
                ),
              ),
              child: isSelected
                  ? const Icon(Icons.check, size: 14, color: Colors.black87)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}
