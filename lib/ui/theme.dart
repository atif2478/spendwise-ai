import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:material_ui/material_ui.dart';

/// Colours that Material has no name for. Income and expense shades were checked
/// for colour-blind separation on both card colours; charts also label them.
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.income, required this.expense, required this.warning, required this.info,
    required this.card, required this.border, required this.muted, required this.track, required this.heroStart, required this.heroEnd,
  });
  final Color income, expense, warning, info, card, border, muted, track, heroStart, heroEnd;

  static const dark = AppColors(
    income: Color(0xFF12A588), expense: Color(0xFFF2655C), warning: Color(0xFFF0A93B), info: Color(0xFF5B9BF0),
    card: Color(0xFF141D2F), border: Color(0xFF22304A), muted: Color(0xFF94A3BD), track: Color(0xFF24324C),
    heroStart: Color(0xFF123B3A), heroEnd: Color(0xFF15233C),
  );
  static const light = AppColors(
    income: Color(0xFF0A8A74), expense: Color(0xFFD8463E), warning: Color(0xFFC25E00), info: Color(0xFF2A6FD6),
    card: Color(0xFFFFFFFF), border: Color(0xFFE4E8EC), muted: Color(0xFF5E6B7E), track: Color(0xFFE9EDF0),
    heroStart: Color(0xFF0C6E5E), heroEnd: Color(0xFF0F4A56),
  );

  @override
  AppColors copyWith() => this;
  @override
  AppColors lerp(AppColors? o, double t) {
    if (o == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      income: c(income, o.income), expense: c(expense, o.expense), warning: c(warning, o.warning), info: c(info, o.info),
      card: c(card, o.card), border: c(border, o.border), muted: c(muted, o.muted), track: c(track, o.track),
      heroStart: c(heroStart, o.heroStart), heroEnd: c(heroEnd, o.heroEnd),
    );
  }
}

extension ThemeContext on BuildContext {
  AppColors get colors => Theme.of(this).extension<AppColors>()!;
  ColorScheme get scheme => Theme.of(this).colorScheme;
  TextTheme get text => Theme.of(this).textTheme;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}

const tabular = [FontFeature.tabularFigures()];

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? AppColors.dark : AppColors.light;
  final accent = dark ? const Color(0xFF2CC7A3) : const Color(0xFF0A7D69);
  final ink = dark ? const Color(0xFFEAF0FA) : const Color(0xFF15202E);
  final background = dark ? const Color(0xFF0B1220) : const Color(0xFFF6F7F5);
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness).copyWith(
    primary: accent,
    onPrimary: dark ? const Color(0xFF04211B) : Colors.white,
    primaryContainer: dark ? const Color(0xFF16403A) : const Color(0xFFD6EFE8),
    onPrimaryContainer: dark ? const Color(0xFFB9F1E2) : const Color(0xFF06392F),
    secondaryContainer: dark ? const Color(0xFF16403A) : const Color(0xFFD6EFE8),
    onSecondaryContainer: dark ? const Color(0xFFB9F1E2) : const Color(0xFF06392F),
    surface: background, onSurface: ink, onSurfaceVariant: c.muted,
    surfaceContainerLowest: background, surfaceContainerLow: c.card, surfaceContainer: c.card,
    surfaceContainerHigh: dark ? const Color(0xFF1A2539) : const Color(0xFFFFFFFF),
    surfaceContainerHighest: dark ? const Color(0xFF1E2A41) : const Color(0xFFF0F3F2),
    outline: c.muted, outlineVariant: c.border,
    error: c.expense, onError: dark ? const Color(0xFF2B0503) : Colors.white,
  );
  final base = ThemeData(brightness: brightness, colorScheme: scheme, fontFamily: 'Inter', useMaterial3: true);
  final t = base.textTheme.apply(bodyColor: ink, displayColor: ink);
  final radius = BorderRadius.circular(14);
  return base.copyWith(
    scaffoldBackgroundColor: background,
    extensions: [c],
    textTheme: t.copyWith(
      headlineMedium: t.headlineMedium!.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.6, fontFeatures: tabular),
      headlineSmall: t.headlineSmall!.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4, fontFeatures: tabular),
      titleLarge: t.titleLarge!.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3, fontSize: 20),
      titleMedium: t.titleMedium!.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.1),
      titleSmall: t.titleSmall!.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0),
      bodyLarge: t.bodyLarge!.copyWith(letterSpacing: 0),
      bodyMedium: t.bodyMedium!.copyWith(letterSpacing: 0),
      labelLarge: t.labelLarge!.copyWith(letterSpacing: 0),
      labelMedium: t.labelMedium!.copyWith(letterSpacing: 0),
      bodySmall: t.bodySmall!.copyWith(color: c.muted, letterSpacing: 0.1),
      labelSmall: t.labelSmall!.copyWith(color: c.muted, letterSpacing: 0.1),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: background, surfaceTintColor: Colors.transparent, scrolledUnderElevation: 0, centerTitle: false,
      titleTextStyle: t.titleLarge!.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3, fontSize: 20),
    ),
    dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.card, surfaceTintColor: Colors.transparent, indicatorColor: scheme.primaryContainer, height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontFamily: 'Inter', fontSize: 11, letterSpacing: 0,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? ink : c.muted)),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(size: 23, color: s.contains(WidgetState.selected) ? scheme.onPrimaryContainer : c.muted)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: dark ? const Color(0xFF111A2B) : const Color(0xFFFBFCFB),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: c.border)),
      enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: c.border)),
      focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: accent, width: 1.6)),
      labelStyle: TextStyle(color: c.muted, letterSpacing: 0), hintStyle: TextStyle(color: c.muted, letterSpacing: 0),
    ),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            minimumSize: const Size(64, 50), shape: RoundedRectangleBorder(borderRadius: radius),
            textStyle: const TextStyle(fontFamily: 'Inter', fontWeight: FontWeight.w600, fontSize: 15))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 50), side: BorderSide(color: c.border),
            shape: RoundedRectangleBorder(borderRadius: radius),
            textStyle: const TextStyle(fontFamily: 'Inter', fontWeight: FontWeight.w600, fontSize: 15))),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: c.card, selectedColor: scheme.primaryContainer, side: BorderSide(color: c.border), showCheckmark: false,
      labelStyle: TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w500, color: ink),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(style: ButtonStyle(
      side: WidgetStatePropertyAll(BorderSide(color: c.border)),
      textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w600)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
    )),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.card, surfaceTintColor: Colors.transparent, showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    dialogTheme: DialogThemeData(backgroundColor: c.card, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22))),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary, foregroundColor: scheme.onPrimary, elevation: 3, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating, backgroundColor: dark ? const Color(0xFF26344F) : const Color(0xFF1C2838),
      contentTextStyle: const TextStyle(fontFamily: 'Inter', color: Colors.white), actionTextColor: const Color(0xFF6FE3C6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    }),
  );
}
