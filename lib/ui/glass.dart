import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// Sand Minimal palette (look 19).
const sand = Color(0xFFEDE6DA);
const _sandLight = sand;
const sandPanel = Color(0xFFF7F2EB);
const _panelLight = sandPanel;
const sandInk = Color(0xFF2B2620);
const _inkLight = sandInk;
const sandMuted = Color(0xFF8C806D);
const sandAccent = Color(0xFFA88452);

/// Warm dark variant.
const nightSand = Color(0xFF1F1B16);
const nightPanel = Color(0xFF2E2821);
const nightInk = Color(0xFFF1E9DC);
const nightGlow = Color(0xFF3A2E22);
const nightAccent = Color(0xFFC9A36B);

bool isDark(BuildContext context) => Theme.of(context).brightness == Brightness.dark;
Color inkOf(BuildContext context) => isDark(context) ? nightInk : sandInk;
Color backdropOf(BuildContext context) => isDark(context) ? nightSand : sand;
Color glowOf(BuildContext context) => isDark(context) ? nightGlow : const Color(0xFFF6EBD7);
Color accentOf(BuildContext context) => isDark(context) ? nightAccent : sandAccent;

ThemeData sandTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final sand = dark ? nightSand : _sandLight;
  final sandPanel = dark ? nightPanel : _panelLight;
  final sandInk = dark ? nightInk : _inkLight;
  final accent = dark ? nightAccent : sandAccent;
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: brightness,
    surface: sand,
  ).copyWith(primary: sandInk, onPrimary: dark ? nightSand : Colors.white, secondary: accent, onSurface: sandInk);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(28));
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: sand,
    fontFamily: 'Segoe UI',
    appBarTheme: AppBarTheme(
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
        foregroundColor: dark ? nightSand : Colors.white,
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
      fillColor: Colors.white.withValues(alpha: dark ? 0.07 : 0.55),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      backgroundColor: Colors.white.withValues(alpha: dark ? 0.08 : 0.5),
      side: BorderSide(color: sandInk.withValues(alpha: 0.12)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: sandInk,
        selectedForegroundColor: dark ? nightSand : Colors.white,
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
    final dark = isDark(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.35 : 0.10),
            blurRadius: 30,
            offset: const Offset(0, 10),
          ),
        ],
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
                colors: dark
                    ? [Colors.white.withValues(alpha: 0.10), Colors.white.withValues(alpha: 0.04)]
                    : [Colors.white.withValues(alpha: 0.62), Colors.white.withValues(alpha: 0.38)],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: dark ? 0.16 : 0.7)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Status colours shared with the Mac app.
Color warningOf(BuildContext c) => isDark(c) ? const Color(0xFFF0B060) : const Color(0xFFA85405);
Color goodOf(BuildContext c) => isDark(c) ? const Color(0xFF86CF93) : const Color(0xFF29733A);
const deleteRed = Color(0xFFA6211A);

/// The Create button: ink-to-gold gradient with white text, same in light and dark.
class CreateButton extends StatelessWidget {
  const CreateButton({super.key, required this.onPressed, required this.icon, required this.label});
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    final on = onPressed != null;
    return Opacity(
      opacity: on ? 1 : 0.45,
      child: DecoratedBox(
        decoration: const ShapeDecoration(
          shape: StadiumBorder(),
          gradient: LinearGradient(colors: [Color(0xFF2B2620), Color(0xFFA88452)]),
        ),
        child: FilledButton.icon(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white,
            shadowColor: Colors.transparent,
          ),
          icon: icon,
          label: label,
        ),
      ),
    );
  }
}
