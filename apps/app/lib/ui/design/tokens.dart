import 'package:flutter/material.dart';

class AppTokens {
  AppTokens._();

  // Strict 4/8px spacing rhythm.
  static const double space1 = 4;
  static const double space2 = 8;
  static const double space3 = 12;
  static const double space4 = 16;
  static const double space5 = 20;
  static const double space6 = 24;
  static const double space8 = 32;
  static const double space12 = 48;
  static const double space16 = 64;

  // Corner radii.
  static const double radiusSm = 4;
  static const double radiusMd = 8;
  static const double radiusLg = 12;
  static const double radiusPill = 999;

  // Content measure caps.
  static const double maxReadingWidth = 720;
  static const double maxWorkspaceWidth = 1040;
  static const double maxLibraryWidth = 1800;

  // Touch target and breakpoints.
  static const double minTouchTarget = 48;
  static const double sidebarWidth = 248;
  static const double desktopBreakpoint = 1024;
  static const double tabletBreakpoint = 680;
}

class ShelfdColors extends ThemeExtension<ShelfdColors> {
  final Color background;
  final Color surface;
  final Color containerLow;
  final Color container;
  final Color containerHigh;
  final Color ink;
  final Color secondaryInk;
  final Color mutedInk;
  final Color border;
  final Color subtleBorder;
  final Color accentPrimary;
  final Color accentContainer;
  final Color accentSecondary;
  final Color accentSecondaryContainer;
  final Color errorBg;
  final Color errorText;
  final Color warningBg;
  final Color warningText;
  final Color infoBg;
  final Color infoText;
  final bool isDark;

  const ShelfdColors({
    required this.background,
    required this.surface,
    required this.containerLow,
    required this.container,
    required this.containerHigh,
    required this.ink,
    required this.secondaryInk,
    required this.mutedInk,
    required this.border,
    required this.subtleBorder,
    required this.accentPrimary,
    required this.accentContainer,
    required this.accentSecondary,
    required this.accentSecondaryContainer,
    required this.errorBg,
    required this.errorText,
    required this.warningBg,
    required this.warningText,
    required this.infoBg,
    required this.infoText,
    required this.isDark,
  });

  static const bone = ShelfdColors(
    background: Color(0xFFFBF9F4),
    surface: Color(0xFFFFFFFF),
    containerLow: Color(0xFFF5F3EE),
    container: Color(0xFFEFECE6),
    containerHigh: Color(0xFFE9E6DF),
    ink: Color(0xFF1E1B18),
    secondaryInk: Color(0xFF53433C),
    mutedInk: Color(0xFF756860),
    border: Color(0xFFE3DDD3),
    subtleBorder: Color(0xFFEDE8DF),
    accentPrimary: Color(0xFF8E4A26),
    accentContainer: Color(0xFFF7ECE6),
    accentSecondary: Color(0xFF3A5A40),
    accentSecondaryContainer: Color(0xFFBCE0C1),
    errorBg: Color(0xFFFEF2F2),
    errorText: Color(0xFFB91C1C),
    warningBg: Color(0xFFFBF3E4),
    warningText: Color(0xFF8A5314),
    infoBg: Color(0xFFEFF3F6),
    infoText: Color(0xFF2F556B),
    isDark: false,
  );

  static const sepia = ShelfdColors(
    background: Color(0xFFF4ECD8),
    surface: Color(0xFFEDE3CB),
    containerLow: Color(0xFFEFE6D1),
    container: Color(0xFFE6DBC2),
    containerHigh: Color(0xFFDCD0B4),
    ink: Color(0xFF5B4636),
    secondaryInk: Color(0xFF6E5644),
    mutedInk: Color(0xFF866D59),
    border: Color(0xFFE0D4BA),
    subtleBorder: Color(0xFFE8DEC6),
    accentPrimary: Color(0xFF8E4A26),
    accentContainer: Color(0xFFDCD0B4),
    accentSecondary: Color(0xFF3A5A40),
    accentSecondaryContainer: Color(0xFFBCE0C1),
    errorBg: Color(0xFFFEF2F2),
    errorText: Color(0xFFB91C1C),
    warningBg: Color(0xFFEFE1C6),
    warningText: Color(0xFF7D4810),
    infoBg: Color(0xFFE6E1D3),
    infoText: Color(0xFF385361),
    isDark: false,
  );

  static const dark = ShelfdColors(
    background: Color(0xFF161412),
    surface: Color(0xFF1E1B18),
    containerLow: Color(0xFF23201C),
    container: Color(0xFF292521),
    containerHigh: Color(0xFF322D28),
    ink: Color(0xFFEDE7DF),
    secondaryInk: Color(0xFFBDB3A7),
    mutedInk: Color(0xFF8C8277),
    border: Color(0xFF332E29),
    subtleBorder: Color(0xFF282420),
    accentPrimary: Color(0xFFD98A5F),
    accentContainer: Color(0xFF3A261B),
    accentSecondary: Color(0xFF81B28A),
    accentSecondaryContainer: Color(0xFF1E3122),
    errorBg: Color(0xFF2D1618),
    errorText: Color(0xFFFCA5A5),
    warningBg: Color(0xFF322514),
    warningText: Color(0xFFE6B57A),
    infoBg: Color(0xFF1B272E),
    infoText: Color(0xFF9AC0D4),
    isDark: true,
  );

  @override
  ShelfdColors copyWith({
    Color? background,
    Color? surface,
    Color? containerLow,
    Color? container,
    Color? containerHigh,
    Color? ink,
    Color? secondaryInk,
    Color? mutedInk,
    Color? border,
    Color? subtleBorder,
    Color? accentPrimary,
    Color? accentContainer,
    Color? accentSecondary,
    Color? accentSecondaryContainer,
    Color? errorBg,
    Color? errorText,
    Color? warningBg,
    Color? warningText,
    Color? infoBg,
    Color? infoText,
    bool? isDark,
  }) {
    return ShelfdColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      containerLow: containerLow ?? this.containerLow,
      container: container ?? this.container,
      containerHigh: containerHigh ?? this.containerHigh,
      ink: ink ?? this.ink,
      secondaryInk: secondaryInk ?? this.secondaryInk,
      mutedInk: mutedInk ?? this.mutedInk,
      border: border ?? this.border,
      subtleBorder: subtleBorder ?? this.subtleBorder,
      accentPrimary: accentPrimary ?? this.accentPrimary,
      accentContainer: accentContainer ?? this.accentContainer,
      accentSecondary: accentSecondary ?? this.accentSecondary,
      accentSecondaryContainer:
          accentSecondaryContainer ?? this.accentSecondaryContainer,
      errorBg: errorBg ?? this.errorBg,
      errorText: errorText ?? this.errorText,
      warningBg: warningBg ?? this.warningBg,
      warningText: warningText ?? this.warningText,
      infoBg: infoBg ?? this.infoBg,
      infoText: infoText ?? this.infoText,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  ShelfdColors lerp(ThemeExtension<ShelfdColors>? other, double t) {
    if (other is! ShelfdColors) return this;
    return ShelfdColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      containerLow: Color.lerp(containerLow, other.containerLow, t)!,
      container: Color.lerp(container, other.container, t)!,
      containerHigh: Color.lerp(containerHigh, other.containerHigh, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      secondaryInk: Color.lerp(secondaryInk, other.secondaryInk, t)!,
      mutedInk: Color.lerp(mutedInk, other.mutedInk, t)!,
      border: Color.lerp(border, other.border, t)!,
      subtleBorder: Color.lerp(subtleBorder, other.subtleBorder, t)!,
      accentPrimary: Color.lerp(accentPrimary, other.accentPrimary, t)!,
      accentContainer: Color.lerp(accentContainer, other.accentContainer, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      accentSecondaryContainer: Color.lerp(
        accentSecondaryContainer,
        other.accentSecondaryContainer,
        t,
      )!,
      errorBg: Color.lerp(errorBg, other.errorBg, t)!,
      errorText: Color.lerp(errorText, other.errorText, t)!,
      warningBg: Color.lerp(warningBg, other.warningBg, t)!,
      warningText: Color.lerp(warningText, other.warningText, t)!,
      infoBg: Color.lerp(infoBg, other.infoBg, t)!,
      infoText: Color.lerp(infoText, other.infoText, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension ShelfdThemeContext on BuildContext {
  ShelfdColors get colors =>
      Theme.of(this).extension<ShelfdColors>() ?? ShelfdColors.bone;
}
