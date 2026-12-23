import 'package:material_ui/material_ui.dart';

class MehndiTheme {
  static const Color bgObsidian = Color(0xFF120C0A);
  static const Color surfaceCard = Color(0xFF1E1411);
  static const Color surfaceGlass = Color(0xCC1A110E);
  static const Color hennaPrimary = Color(0xFF8E2A1A);
  static const Color antiqueGold = Color(0xFFD9A85B);
  static const Color warmCream = Color(0xFFF6EDE4);
  static const Color mutedSand = Color(0xFFB5A396);
  static const Color successJade = Color(0xFF4CAF7D);

  static ThemeData darkTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bgObsidian,
      colorScheme: const ColorScheme.dark(
        primary: antiqueGold,
        secondary: hennaPrimary,
        surface: surfaceCard,
        onPrimary: bgObsidian,
        onSecondary: warmCream,
        onSurface: warmCream,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: antiqueGold,
        inactiveTrackColor: Colors.white12,
        thumbColor: antiqueGold,
        overlayColor: antiqueGold.withValues(alpha: 0.2),
        trackHeight: 3,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surfaceCard,
        contentTextStyle: const TextStyle(color: warmCream),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
