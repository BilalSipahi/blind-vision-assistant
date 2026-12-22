import 'package:material_ui/material_ui.dart';

/// Az gören kullanıcılar için yüksek kontrastlı koyu tema.
///
/// Tüm metin renkleri siyah zeminde en az 7:1 (WCAG AAA), kenarlık ve ikonlar
/// en az 3:1 kontrast verir. Yazı boyutları büyük tutulur ve sistemin yazı
/// büyütme ayarı ([MediaQuery.textScalerOf]) sınırlanmaz.
abstract final class AppColors {
  static const Color background = Colors.black;
  static const Color surface = Color(0xFF0E1116);
  static const Color surfaceHigh = Color(0xFF1A1F27);

  /// Ana vurgu: neon yeşil (siyah zeminde ≈ 15:1).
  static const Color accent = Color(0xFF39FF14);
  static const Color onAccent = Colors.black;

  /// İkincil vurgu: sarı (≈ 15:1).
  static const Color secondary = Color(0xFFFFD600);

  /// Acil uyarı kırmızısı (≈ 5,6:1; büyük ve kalın yazıda kullanılır).
  static const Color critical = Color(0xFFFF1744);

  static const Color text = Colors.white;

  /// İkincil metin (≈ 10:1).
  static const Color textSecondary = Color(0xFFB3B3B3);

  /// Seçili olmayan kenarlıklar (≈ 5,9:1; 3:1 sınırının üstünde).
  static const Color outline = Color(0xFF8A8A8A);
}

ThemeData buildAppTheme() {
  const scheme = ColorScheme.dark(
    primary: AppColors.accent,
    onPrimary: AppColors.onAccent,
    secondary: AppColors.secondary,
    onSecondary: Colors.black,
    surface: AppColors.surface,
    onSurface: AppColors.text,
    error: AppColors.critical,
    onError: Colors.black,
    outline: AppColors.outline,
  );
  const textTheme = TextTheme(
    headlineSmall: TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
    titleLarge: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
    titleMedium: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
    bodyLarge: TextStyle(fontSize: 19, height: 1.4),
    bodyMedium: TextStyle(fontSize: 17, height: 1.4),
    bodySmall: TextStyle(fontSize: 15, height: 1.4),
    labelLarge: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
    labelMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    labelSmall: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.background,
    textTheme: textTheme.apply(
      bodyColor: AppColors.text,
      displayColor: AppColors.text,
    ),
    // Dokunma hedefleri en az 48 dp.
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
    // Ekran okuyucu / klavye odağı belirgin olsun.
    focusColor: AppColors.accent.withValues(alpha: 0.35),
    iconTheme: const IconThemeData(color: AppColors.text, size: 28),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.surface,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceHigh,
      contentTextStyle: TextStyle(color: AppColors.text, fontSize: 17),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 56),
        textStyle: textTheme.labelLarge,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(64, 56),
        textStyle: textTheme.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        minimumSize: const Size(48, 48),
        textStyle: textTheme.labelLarge,
      ),
    ),
  );
}
