import 'package:flutter/material.dart';

class AppTheme {
  // Brand / Primary color: Deep Emerald Savings Identity
  static const Color primaryColor = Color(0xFF0D8F4F);
  static const Color primaryDarkColor = Color(0xFF18B56A);
  static const Color accentGold = Color(0xFFF59E0B);

  // Accent color for cheapest option (Green accent)
  static const Color cheapestGreen = Color(0xFF0D8F4F);
  static const Color cheapestGreenLight = Color(0xFFE8F5E9);
  static const Color cheapestGreenDark = Color(0xFF1B5E20);

  // Platform brand colors
  static const Map<String, Color> platformColors = {
    'District': Color(0xFFE23744),
    'Swiggy Dineout': Color(0xFFFC8019),
    'EazyDiner': Color(0xFFE94B3C),
    'Magicpin': Color(0xFF8A2BE2),
    'Other': Color(0xFF475569),
  };

  static Color getPlatformColor(String platformName) {
    for (final key in platformColors.keys) {
      if (platformName.toLowerCase().contains(key.toLowerCase())) {
        return platformColors[key]!;
      }
    }
    return platformColors['Other']!;
  }

  static Color getBrandColor(String appName) => getPlatformColor(appName);

  static ThemeData lightTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: primaryColor,
      brightness: Brightness.light,
      primary: primaryColor,
      secondary: accentGold,
    ),
    scaffoldBackgroundColor: const Color(0xFFF6F8F7),
    cardTheme: CardThemeData(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: Colors.grey.shade200, width: 1),
      ),
      color: Colors.white,
      margin: const EdgeInsets.symmetric(vertical: 8),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      elevation: 4,
      indicatorColor: primaryColor.withValues(alpha: 0.14),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          color: selected ? primaryColor : const Color(0xFF64748B),
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? primaryColor : const Color(0xFF64748B),
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFEFF3F1),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: primaryColor, width: 2),
      ),
      labelStyle: const TextStyle(fontSize: 13, color: Color(0xFF495057)),
    ),
    appBarTheme: const AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      backgroundColor: Color(0xFFF6F8F7),
      foregroundColor: Color(0xFF14201B),
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w800,
        color: Color(0xFF14201B),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: primaryColor,
      foregroundColor: Colors.white,
      elevation: 3,
    ),
  );

  static ThemeData darkTheme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: primaryDarkColor,
      brightness: Brightness.dark,
      primary: primaryDarkColor,
      secondary: accentGold,
      surface: const Color(0xFF171D1A),
    ),
    scaffoldBackgroundColor: const Color(0xFF0E1310),
    cardTheme: CardThemeData(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFF25302A), width: 1),
      ),
      color: const Color(0xFF171D1A),
      margin: const EdgeInsets.symmetric(vertical: 8),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: const Color(0xFF141A17),
      elevation: 4,
      indicatorColor: primaryDarkColor.withValues(alpha: 0.2),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          color: selected ? primaryDarkColor : Colors.white60,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? primaryDarkColor : Colors.white60,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF202824),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFF2E3A33)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFF2E3A33)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: primaryDarkColor, width: 2),
      ),
      labelStyle: const TextStyle(fontSize: 13, color: Color(0xFFAAAAAA)),
    ),
    appBarTheme: const AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      backgroundColor: Color(0xFF0E1310),
      foregroundColor: Colors.white,
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w800,
        color: Colors.white,
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: primaryDarkColor,
      foregroundColor: Colors.white,
      elevation: 3,
    ),
  );
}
