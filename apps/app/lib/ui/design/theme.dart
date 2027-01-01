import 'package:flutter/material.dart';
import '../../domain/annotations.dart';
import '../../state/session_controller.dart';
import 'tokens.dart';
import 'typography.dart';

ShelfdColors paletteForMode(ReadingPaletteMode mode) => switch (mode) {
      ReadingPaletteMode.bone => ShelfdColors.bone,
      ReadingPaletteMode.sepia => ShelfdColors.sepia,
      ReadingPaletteMode.dark => ShelfdColors.dark,
    };

/// Resolves a domain [HighlightTone] to a readable paint color for overlays or cards.
Color resolveHighlightColor(
  HighlightTone tone, {
  bool forCard = false,
  bool isDark = false,
}) {
  if (forCard) {
    return Color(isDark ? tone.darkArgb : tone.cardArgb).withValues(
      alpha: isDark ? 0.35 : 1.0,
    );
  }
  return Color(isDark ? tone.darkArgb : tone.lightArgb).withValues(
    alpha: isDark ? 0.5 : 0.6,
  );
}

ThemeData buildShelfdTheme(ReadingPaletteMode mode) {
  final c = paletteForMode(mode);
  final brightness = c.isDark ? Brightness.dark : Brightness.light;
  final textTheme = ShelfdTypography.buildTextTheme(c);

  final colorScheme = ColorScheme(
    brightness: brightness,
    primary: c.accentPrimary,
    onPrimary: c.isDark ? const Color(0xFF161412) : const Color(0xFFFFFFFF),
    primaryContainer: c.accentContainer,
    onPrimaryContainer: c.accentPrimary,
    secondary: c.accentSecondary,
    onSecondary: c.isDark ? const Color(0xFF161412) : const Color(0xFFFFFFFF),
    secondaryContainer: c.accentSecondaryContainer,
    onSecondaryContainer: c.accentSecondary,
    error: c.errorText,
    onError: c.errorBg,
    errorContainer: c.errorBg,
    onErrorContainer: c.errorText,
    surface: c.surface,
    onSurface: c.ink,
    onSurfaceVariant: c.secondaryInk,
    outline: c.border,
    outlineVariant: c.subtleBorder,
    surfaceContainerLowest: c.surface,
    surfaceContainerLow: c.containerLow,
    surfaceContainer: c.container,
    surfaceContainerHigh: c.containerHigh,
    surfaceContainerHighest: c.containerHigh,
  );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppTokens.radiusMd),
    borderSide: BorderSide(color: c.border),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: c.background,
    textTheme: textTheme,
    extensions: [c],
    dividerTheme: DividerThemeData(color: c.subtleBorder, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      foregroundColor: c.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: ShelfdTypography.serif(20, color: c.ink),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        side: BorderSide(color: c.border),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        side: BorderSide(color: c.border),
      ),
      titleTextStyle: ShelfdTypography.serif(22, color: c.ink),
      contentTextStyle: ShelfdTypography.sans(14, color: c.secondaryInk),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTokens.radiusLg),
        ),
        side: BorderSide(color: c.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.containerLow,
      hintStyle: ShelfdTypography.sans(14, color: c.mutedInk),
      labelStyle: ShelfdTypography.sans(14, color: c.secondaryInk),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space4,
        vertical: AppTokens.space3,
      ),
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        borderSide: BorderSide(color: c.accentPrimary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        borderSide: BorderSide(color: c.errorText),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.containerLow,
      selectedColor: c.accentContainer,
      disabledColor: c.container,
      side: BorderSide(color: c.border),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusPill),
      ),
      labelStyle: ShelfdTypography.sans(13, color: c.secondaryInk, weight: FontWeight.w500),
      secondaryLabelStyle: ShelfdTypography.sans(
        13,
        color: c.accentPrimary,
        weight: FontWeight.w600,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.ink,
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
      ),
      textStyle: ShelfdTypography.sans(12, color: c.background),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.ink,
      contentTextStyle: ShelfdTypography.sans(13, color: c.background),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
    ),
  );
}
