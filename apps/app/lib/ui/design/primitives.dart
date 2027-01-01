import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/http/media_auth.dart';
import '../../domain/book.dart';
import '../../state/session_controller.dart';
import 'tokens.dart';
import 'typography.dart';

class Responsive {
  Responsive._();

  static bool isDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= AppTokens.desktopBreakpoint;

  static bool isTablet(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return w >= AppTokens.tabletBreakpoint && w < AppTokens.desktopBreakpoint;
  }

  static bool isMobile(BuildContext context) =>
      MediaQuery.sizeOf(context).width < AppTokens.tabletBreakpoint;

  static double pagePadding(BuildContext context) =>
      isDesktop(context) ? AppTokens.space6 : AppTokens.space4;
}

class ShelfdPageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;

  const ShelfdPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: ShelfdTypography.serif(28, color: c.ink, letterSpacing: -0.4),
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space1),
                Text(
                  subtitle!,
                  style: ShelfdTypography.sans(14, color: c.mutedInk),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: AppTokens.space4),
          trailing!,
        ],
      ],
    );
  }
}

class ShelfdTopBar extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final List<Widget>? actions;
  final Widget? leading;
  final bool? connectionOnline;
  final VoidCallback? onSearchTap;

  const ShelfdTopBar({
    super.key,
    required this.title,
    this.actions,
    this.leading,
    this.connectionOnline,
    this.onSearchTap,
  });

  @override
  Size get preferredSize => const Size.fromHeight(56);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppBar(
      leading: leading,
      titleSpacing: leading == null ? AppTokens.space4 : 0,
      backgroundColor: c.background,
      surfaceTintColor: Colors.transparent,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(color: c.subtleBorder, height: 1),
      ),
      title: Row(
        children: [
          if (connectionOnline != null) ...[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: connectionOnline! ? c.accentSecondary : c.errorText,
              ),
            ),
            const SizedBox(width: AppTokens.space2),
          ],
          Flexible(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ShelfdTypography.serif(20, color: c.ink),
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (onSearchTap != null)
          IconButton(
            tooltip: 'Search library',
            onPressed: onSearchTap,
            icon: Icon(Icons.search_rounded, color: c.secondaryInk),
          ),
        ...?actions,
        const SizedBox(width: AppTokens.space1),
      ],
    );
  }
}

class ShelfdSectionCard extends StatelessWidget {
  final String? title;
  final IconData? icon;
  final Widget? badge;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  const ShelfdSectionCard({
    super.key,
    this.title,
    this.icon,
    this.badge,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(AppTokens.space5),
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: c.border),
      ),
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || trailing != null || badge != null) ...[
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 18, color: c.accentPrimary),
                  const SizedBox(width: AppTokens.space2),
                ],
                if (title != null)
                  Flexible(
                    child: Text(
                      title!,
                      style: ShelfdTypography.serif(19, color: c.ink),
                    ),
                  ),
                if (badge != null) ...[
                  const SizedBox(width: AppTokens.space2),
                  badge!,
                ],
                const Spacer(),
                ?trailing,
              ],
            ),
            const SizedBox(height: AppTokens.space4),
          ],
          child,
        ],
      ),
    );
  }
}

enum ShelfdBannerKind { error, success, warning, info }

class ShelfdInlineBanner extends StatelessWidget {
  final ShelfdBannerKind kind;
  final String message;
  final VoidCallback? onDismiss;
  final Widget? action;

  const ShelfdInlineBanner({
    super.key,
    required this.kind,
    required this.message,
    this.onDismiss,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (bg, fg, icon) = switch (kind) {
      ShelfdBannerKind.error => (c.errorBg, c.errorText, Icons.error_outline_rounded),
      ShelfdBannerKind.success => (
          c.accentSecondaryContainer,
          c.accentSecondary,
          Icons.check_circle_outline_rounded,
        ),
      ShelfdBannerKind.warning => (
          c.warningBg,
          c.warningText,
          Icons.warning_amber_rounded,
        ),
      ShelfdBannerKind.info => (c.infoBg, c.infoText, Icons.info_outline_rounded),
    };
    return Semantics(
      liveRegion: kind == ShelfdBannerKind.error,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space4,
          vertical: AppTokens.space3,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          border: Border.all(color: fg.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: AppTokens.space3),
            Expanded(
              child: Text(
                message,
                style: ShelfdTypography.sans(13, color: fg, weight: FontWeight.w500),
              ),
            ),
            ?action,
            if (onDismiss != null)
              IconButton(
                tooltip: 'Dismiss message',
                onPressed: onDismiss,
                icon: Icon(Icons.close_rounded, size: 18, color: fg),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
      ),
    );
  }
}

class ShelfdEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  const ShelfdEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: c.accentContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 26, color: c.accentPrimary),
              ),
              const SizedBox(height: AppTokens.space4),
              Text(
                title,
                textAlign: TextAlign.center,
                style: ShelfdTypography.serif(22, color: c.ink),
              ),
              const SizedBox(height: AppTokens.space2),
              Text(
                message,
                textAlign: TextAlign.center,
                style: ShelfdTypography.sans(14, color: c.mutedInk),
              ),
              if (action != null) ...[
                const SizedBox(height: AppTokens.space5),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class ShelfdPrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool loading;
  final bool expand;

  const ShelfdPrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.loading = false,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = c.isDark ? const Color(0xFF161412) : Colors.white;
    final child = FilledButton(
      onPressed: loading ? null : onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: c.accentPrimary,
        foregroundColor: fg,
        minimumSize: const Size(0, AppTokens.minTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        textStyle: ShelfdTypography.sans(14, weight: FontWeight.w600),
      ),
      child: loading
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: fg),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 18),
                  const SizedBox(width: AppTokens.space2),
                ],
                Text(label),
              ],
            ),
    );
    return expand ? SizedBox(width: double.infinity, child: child) : child;
  }
}

class ShelfdSecondaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool expand;

  const ShelfdSecondaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final child = OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        backgroundColor: c.surface,
        side: BorderSide(color: c.border),
        minimumSize: const Size(0, AppTokens.minTouchTarget),
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        textStyle: ShelfdTypography.sans(14, weight: FontWeight.w500),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: c.secondaryInk),
            const SizedBox(width: AppTokens.space2),
          ],
          Text(label),
        ],
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: child) : child;
  }
}

class ShelfdDangerButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool filled;

  const ShelfdDangerButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = filled
        ? FilledButton.styleFrom(
            backgroundColor: c.errorText,
            foregroundColor: c.errorBg,
            minimumSize: const Size(0, AppTokens.minTouchTarget),
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            ),
            textStyle: ShelfdTypography.sans(14, weight: FontWeight.w600),
          )
        : OutlinedButton.styleFrom(
            foregroundColor: c.errorText,
            backgroundColor: c.errorBg,
            side: BorderSide(color: c.errorText.withValues(alpha: 0.35)),
            minimumSize: const Size(0, AppTokens.minTouchTarget),
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            ),
            textStyle: ShelfdTypography.sans(14, weight: FontWeight.w600),
          );
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18),
          const SizedBox(width: AppTokens.space2),
        ],
        Text(label),
      ],
    );
    return filled
        ? FilledButton(onPressed: onPressed, style: style, child: content)
        : OutlinedButton(onPressed: onPressed, style: style, child: content);
  }
}

class FilterPillOption<T> {
  final T value;
  final String label;
  final int? count;

  const FilterPillOption({required this.value, required this.label, this.count});
}

// RenderParagraph.systemFontsDidChange omits _textIntrinsicsCache invalidation, leaving RawChip dry-layout widths stale after FontLoader completes.
class _ChipLabelDryLayoutGuard extends SingleChildRenderObjectWidget {
  const _ChipLabelDryLayoutGuard({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChipLabelDryLayoutGuard();
}

class _RenderChipLabelDryLayoutGuard extends RenderProxyBox
    with RelayoutWhenSystemFontsChangeMixin {
  @override
  void systemFontsDidChange() {
    final c = child;
    if (c is RenderParagraph) {
      final originalMaxLines = c.maxLines;
      c.maxLines = (originalMaxLines ?? 0) + 1;
      c.getMinIntrinsicWidth(double.infinity);
      c.maxLines = originalMaxLines;
    }
    super.systemFontsDidChange();
  }
}

/// Uses [ChoiceChip] so Flutter Web exposes accessible `role="checkbox"` states.
class FilterPillsRow<T> extends StatelessWidget {
  final List<FilterPillOption<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;

  const FilterPillsRow({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: AppTokens.space2),
            ChoiceChip(
              label: _ChipLabelDryLayoutGuard(
                child: Text(
                  options[i].count != null
                      ? '${options[i].label} (${options[i].count})'
                      : options[i].label,
                ),
              ),
              selected: options[i].value == selected,
              showCheckmark: false,
              selectedColor: c.accentContainer,
              backgroundColor: c.containerLow,
              side: BorderSide(
                color: options[i].value == selected
                    ? c.accentPrimary
                    : c.border,
              ),
              labelStyle: ShelfdTypography.sans(
                13,
                weight: options[i].value == selected
                    ? FontWeight.w600
                    : FontWeight.w500,
                color: options[i].value == selected
                    ? c.accentPrimary
                    : c.secondaryInk,
              ),
              onSelected: (_) => onSelected(options[i].value),
            ),
          ],
        ],
      ),
    );
  }
}

class ShelfdFilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final double fontSize;

  const ShelfdFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.fontSize = 12,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return FilterChip(
      label: _ChipLabelDryLayoutGuard(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      selected: selected,
      showCheckmark: false,
      selectedColor: c.accentContainer,
      backgroundColor: c.containerLow,
      side: BorderSide(color: selected ? c.accentPrimary : c.border),
      labelStyle: ShelfdTypography.sans(
        fontSize,
        color: selected ? c.accentPrimary : c.secondaryInk,
        weight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
      onSelected: onSelected,
    );
  }
}

class ShelfdActionChip extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final Widget? avatar;
  final TextStyle? labelStyle;
  final Color? backgroundColor;
  final BorderSide? side;

  const ShelfdActionChip({
    super.key,
    required this.label,
    required this.onPressed,
    this.avatar,
    this.labelStyle,
    this.backgroundColor,
    this.side,
  });

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: avatar,
      label: _ChipLabelDryLayoutGuard(child: Text(label)),
      labelStyle: labelStyle,
      backgroundColor: backgroundColor,
      side: side,
      onPressed: onPressed,
    );
  }
}

class StatusBadge extends StatelessWidget {
  final String label;
  final ShelfdBannerKind kind;

  const StatusBadge({
    super.key,
    required this.label,
    this.kind = ShelfdBannerKind.info,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (bg, fg) = switch (kind) {
      ShelfdBannerKind.success => (c.accentSecondaryContainer, c.accentSecondary),
      ShelfdBannerKind.error => (c.errorBg, c.errorText),
      ShelfdBannerKind.warning => (c.warningBg, c.warningText),
      ShelfdBannerKind.info => (c.container, c.secondaryInk),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppTokens.radiusPill),
      ),
      child: Text(
        label,
        style: ShelfdTypography.mono(10, color: fg, weight: FontWeight.w600),
      ),
    );
  }
}

class FormatBadge extends StatelessWidget {
  final String label;

  const FormatBadge({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: c.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        border: Border.all(color: c.border),
      ),
      child: Text(
        label.toUpperCase(),
        style: ShelfdTypography.mono(10, color: c.secondaryInk, weight: FontWeight.w600),
      ),
    );
  }
}

class AuthorAvatar extends StatelessWidget {
  final String name;
  final double size;

  const AuthorAvatar({super.key, required this.name, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final parts = name.trim().split(RegExp(r'\s+'));
    final initials = parts.isEmpty || parts.first.isEmpty
        ? '?'
        : (parts.length == 1
            ? parts.first.substring(0, 1).toUpperCase()
            : '${parts.first[0]}${parts.last[0]}'.toUpperCase());
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.accentContainer,
        shape: BoxShape.circle,
        border: Border.all(color: c.border),
      ),
      child: Text(
        initials,
        style: ShelfdTypography.serif(size * 0.4, color: c.accentPrimary),
      ),
    );
  }
}

/// Loads authenticated server images using origin-scoped Bearer headers on native
/// and cookie-based same-origin requests on Web (never `?token=` query leaks).
class ShelfdAuthenticatedImage extends ConsumerWidget {
  final String? url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? fallback;

  const ShelfdAuthenticatedImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.fallback,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final raw = url?.trim();
    if (raw == null || raw.isEmpty) {
      return fallback ?? _defaultPlaceholder(context);
    }
    final http = ref.watch(shelfdHttpClientProvider);
    final resolved = raw.startsWith('/') && !raw.startsWith('//')
        ? '${http.baseUrl}$raw'
        : raw;
    final headers = buildOriginScopedHeaders(
      serverBaseUrl: http.baseUrl,
      targetUrl: resolved,
      token: http.token,
    );
    return Image.network(
      resolved,
      width: width,
      height: height,
      fit: fit,
      headers: headers.isNotEmpty ? headers : null,
      errorBuilder: (_, _, _) => fallback ?? _defaultPlaceholder(context),
    );
  }

  Widget _defaultPlaceholder(BuildContext context) {
    final c = context.colors;
    return Container(
      width: width,
      height: height,
      color: c.container,
      child: Icon(Icons.menu_book_rounded, color: c.mutedInk, size: 28),
    );
  }
}

class TactileBookCover extends StatelessWidget {
  final Book book;
  final double aspectRatio;
  final double borderRadius;
  final bool showProgress;

  const TactileBookCover({
    super.key,
    required this.book,
    this.aspectRatio = 2 / 3,
    this.borderRadius = AppTokens.radiusMd,
    this.showProgress = true,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AspectRatio(
      aspectRatio: aspectRatio,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: c.border),
          color: c.container,
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ShelfdAuthenticatedImage(
              url: book.coverUrl,
              fallback: _TypographicCover(book: book),
            ),
            if (showProgress && book.readingProgress > 0.01)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  height: 4,
                  color: c.background.withValues(alpha: 0.7),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: book.readingProgress.clamp(0.0, 1.0),
                    child: ColoredBox(color: c.accentPrimary),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TypographicCover extends StatelessWidget {
  final Book book;

  const _TypographicCover({required this.book});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppTokens.space3),
      color: c.containerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            width: 24,
            height: 2,
            color: c.accentPrimary,
          ),
          Text(
            book.title,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: ShelfdTypography.serif(14, color: c.ink, height: 1.2),
          ),
          Text(
            book.authorDisplay,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ShelfdTypography.sans(11, color: c.mutedInk),
          ),
        ],
      ),
    );
  }
}

void showShelfdToast(
  BuildContext context,
  String message, {
  ShelfdBannerKind kind = ShelfdBannerKind.info,
}) {
  final c = context.colors;
  final (bg, fg) = switch (kind) {
    ShelfdBannerKind.error => (c.errorBg, c.errorText),
    ShelfdBannerKind.success => (c.accentSecondaryContainer, c.accentSecondary),
    ShelfdBannerKind.warning => (c.warningBg, c.warningText),
    ShelfdBannerKind.info => (c.ink, c.background),
  };
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor: bg,
        content: Text(
          message,
          style: ShelfdTypography.sans(13, color: fg, weight: FontWeight.w500),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          side: BorderSide(color: fg.withValues(alpha: 0.25)),
        ),
      ),
    );
}
