import 'package:flutter/material.dart';

/// Unified design tokens shared by **KEVTUBE** (video) and **KEVTUNE** (music).
///
/// Both modes share the same dark canvas (`#0A0A0A`), card elevation-by-contrast
/// surfaces, crisp hairline rims, and typography hierarchy — while keeping
/// coral (`#FF525E`) as the global state accent and the magenta→violet gradient
/// (`#FF3B6B → #9B5CFF`) as KEVTUNE's signature accent.
abstract final class KevTheme {
  // Core dark surfaces
  static const Color canvas = Color(0xFF0A0A0A);
  static const Color playerBg = Color(0xFF000000);
  static const Color surface = Color(0xFF171717);
  static const Color surfaceElevated = Color(0xFF1E1E1E);
  static const Color surfaceLowest = Color(0xFF050505);

  // Subtle hairlines (fake-glass elevation without shadows or heavy blur)
  static const Color hairline = Color(0x14FFFFFF); // white @ 8%
  static const Color borderSubtle = Color(0x0FFFFFFF); // white @ 6%
  static const Color topSheen = Color(0x0AFFFFFF); // white @ 4%

  // Text
  static const Color textPrimary = Color(0xFFF5F5F5);
  static const Color textSecondary = Color(0xFFA8A8A8);

  // Accents
  static const Color accent = Color(0xFFFF525E);
  static const Color accentSoft = Color(0xFFFFB3B2);
  static const Color musicAccent = Color(0xFFFF3B6B);
  static const Color musicAccentSecondary = Color(0xFF9B5CFF);

  static const LinearGradient musicBrandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [musicAccent, musicAccentSecondary],
  );

  // Geometry
  static const double radiusCard = 14.0;
  static const double radiusDock = 24.0;
  static const BorderRadius borderCard =
      BorderRadius.all(Radius.circular(radiusCard));
  static const BorderRadius borderDock =
      BorderRadius.all(Radius.circular(radiusDock));

  // Performance budget: single light frosted blur strictly on the fixed dock.
  static const double dockBlurSigma = 12.0;
}
