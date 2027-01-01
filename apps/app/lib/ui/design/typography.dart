import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'tokens.dart';

class ShelfdTypography {
  ShelfdTypography._();

  static TextStyle serif(
    double size, {
    FontWeight weight = FontWeight.w600,
    Color? color,
    double height = 1.25,
    double? letterSpacing,
  }) =>
      GoogleFonts.newsreader(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
      );

  static TextStyle sans(
    double size, {
    FontWeight weight = FontWeight.w400,
    Color? color,
    double height = 1.45,
    double? letterSpacing,
  }) =>
      GoogleFonts.workSans(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
      );

  static TextStyle mono(
    double size, {
    FontWeight weight = FontWeight.w500,
    Color? color,
    double height = 1.35,
  }) =>
      GoogleFonts.jetBrainsMono(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  static TextTheme buildTextTheme(ShelfdColors c) {
    final base = GoogleFonts.workSansTextTheme();
    return base.copyWith(
      displaySmall: serif(32, color: c.ink, letterSpacing: -0.5),
      headlineMedium: serif(26, color: c.ink, letterSpacing: -0.3),
      headlineSmall: serif(22, color: c.ink, letterSpacing: -0.2),
      titleLarge: serif(20, color: c.ink, weight: FontWeight.w600),
      titleMedium: sans(16, color: c.ink, weight: FontWeight.w600),
      titleSmall: sans(14, color: c.secondaryInk, weight: FontWeight.w600),
      bodyLarge: sans(15, color: c.ink, height: 1.55),
      bodyMedium: sans(14, color: c.secondaryInk, height: 1.5),
      bodySmall: sans(12, color: c.mutedInk, height: 1.4),
      labelLarge: sans(14, color: c.ink, weight: FontWeight.w600),
      labelMedium: sans(12, color: c.secondaryInk, weight: FontWeight.w500),
      labelSmall: mono(11, color: c.mutedInk),
    );
  }
}
