import 'package:flutter/material.dart';
import '../../../../platform/pdf/pdf_viewport.dart';
import '../../../design/primitives.dart';
import '../../../design/tokens.dart';
import '../../../design/typography.dart';

class PdfOutlineDrawer extends StatelessWidget {
  final List<PdfOutlineEntry> entries;
  final int currentPage;
  final ValueChanged<int> onSelectPage;

  const PdfOutlineDrawer({
    super.key,
    required this.entries,
    required this.currentPage,
    required this.onSelectPage,
  });

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return const ShelfdEmptyState(
        icon: Icons.account_tree_outlined,
        title: 'No Outline',
        message: 'This PDF does not include an embedded table of contents.',
      );
    }

    final rows = <_FlattenedOutlineRow>[];
    void visit(List<PdfOutlineEntry> nodes, int depth) {
      for (final node in nodes) {
        rows.add(_FlattenedOutlineRow(entry: node, depth: depth));
        if (node.children.isNotEmpty) {
          visit(node.children, depth + 1);
        }
      }
    }

    visit(entries, 0);

    final c = context.colors;
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
      itemCount: rows.length,
      separatorBuilder: (_, _) => Divider(color: c.subtleBorder, height: 1),
      itemBuilder: (context, index) {
        final row = rows[index];
        final page = row.entry.pageNumber;
        final isActive = page != null && page == currentPage;
        final indent =
            AppTokens.space4 + (row.depth.clamp(0, 5) * AppTokens.space4);

        return Material(
          color: isActive ? c.accentContainer : Colors.transparent,
          child: InkWell(
            onTap: page != null ? () => onSelectPage(page) : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppTokens.minTouchTarget,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  indent,
                  AppTokens.space2,
                  AppTokens.space4,
                  AppTokens.space2,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        row.entry.title.trim().isNotEmpty
                            ? row.entry.title.trim()
                            : (page != null ? 'Page $page' : 'Section'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(
                          14,
                          weight:
                              isActive ? FontWeight.w600 : FontWeight.w400,
                          color: isActive
                              ? c.accentPrimary
                              : (page != null ? c.ink : c.mutedInk),
                        ),
                      ),
                    ),
                    if (page != null) ...[
                      const SizedBox(width: AppTokens.space3),
                      Text(
                        '$page',
                        style: ShelfdTypography.mono(
                          11,
                          weight:
                              isActive ? FontWeight.w600 : FontWeight.w500,
                          color: isActive ? c.accentPrimary : c.mutedInk,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FlattenedOutlineRow {
  final PdfOutlineEntry entry;
  final int depth;

  const _FlattenedOutlineRow({required this.entry, required this.depth});
}
