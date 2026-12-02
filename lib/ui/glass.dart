import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// Sand Minimal palette (look 19).
const sand = Color(0xFFEDE6DA);
const sandPanel = Color(0xFFF7F3EC);
const sandInk = Color(0xFF2B2620);
const sandMuted = Color(0xFF8C806D);
const sandAccent = Color(0xFFB08D57);

ThemeData sandTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: sandAccent,
    surface: sand,
  ).copyWith(primary: sandInk, onPrimary: Colors.white, secondary: sandAccent, onSurface: sandInk);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(28));
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: sand,
    fontFamily: 'Segoe UI',
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      foregroundColor: sandInk,
    ),
    cardTheme: CardThemeData(color: sandPanel.withValues(alpha: 0.8), elevation: 0, shape: shape),
    dialogTheme: DialogThemeData(backgroundColor: sandPanel, shape: shape),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: sandInk,
        foregroundColor: Colors.white,
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide(color: sandInk.withValues(alpha: 0.15)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.55),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      backgroundColor: Colors.white.withValues(alpha: 0.5),
      side: BorderSide(color: sandInk.withValues(alpha: 0.12)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: sandInk,
        selectedForegroundColor: Colors.white,
        side: BorderSide(color: sandInk.withValues(alpha: 0.15)),
      ),
    ),
  );
}

/// Frosted glass panel: blurs what's behind it, with a soft light edge.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.radius = 28, this.padding = EdgeInsets.zero, this.blur = 24});
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [BoxShadow(color: sandInk.withValues(alpha: 0.10), blurRadius: 30, offset: const Offset(0, 10))],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: r,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Colors.white.withValues(alpha: 0.62), Colors.white.withValues(alpha: 0.38)],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: 0.7)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
