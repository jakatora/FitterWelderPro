import 'package:flutter/material.dart';

/// Bundled typeface shared by Material text and engineering drawings.
const kWorkshopFontFamily = 'WorkshopRoboto';

// Jasna tablica — wspólna paleta powierzchni, tekstu i stanów.
const Color kBg = Color(0xFFF6F9F7);
const Color kCard = Color(0xFFFFFFFF);
const Color kBorder = Color(0xFFD8E3DD);
const Color kArc = Color(0xFF09695E);
const Color kGold = Color(0xFF75561A);
const Color kText = Color(0xFF203039);
const Color kTextSec = Color(0xFF41594F);
const Color kTextMut = Color(0xFF52685E);
const Color kOnArc = Colors.white;
const Color kPass = Color(0xFF256949);
const Color kWarn = Color(0xFF80580D);
const Color kFail = Color(0xFFB03835);

/// Minimalny cel dotyku. Monter pracuje w rękawicy — nic mniejszego.
/// 48 dp to minimum Material/Androida (iOS: 44 pt); rękawica nie trafia w mniej.
const double kMinTapTarget = 48;

ThemeData buildAppTheme() {
  return ThemeData(
    useMaterial3: true,
    fontFamily: kWorkshopFontFamily,
    colorScheme: ColorScheme.fromSeed(
      seedColor: kArc,
      brightness: Brightness.light,
    ).copyWith(
      primary: kArc,
      onPrimary: kOnArc,
      primaryContainer: const Color(0xFFDEEFE7),
      onPrimaryContainer: const Color(0xFF164E40),
      secondary: const Color(0xFF43675B),
      surface: kCard,
      onSurface: kText,
      onSurfaceVariant: kTextSec,
      outline: kTextMut,
      outlineVariant: kBorder,
      error: kFail,
    ),
    visualDensity: VisualDensity.standard,
    focusColor: kArc.withValues(alpha: 0.22),
    scaffoldBackgroundColor: kBg,
    appBarTheme: const AppBarTheme(
      scrolledUnderElevation: 0,
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
      foregroundColor: kText,
      titleTextStyle: TextStyle(
        fontFamily: kWorkshopFontFamily,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
        color: kText,
      ),
      iconTheme: IconThemeData(color: kTextSec),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: kBorder, width: 1),
      ),
      margin: const EdgeInsets.symmetric(vertical: 4),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kCard,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: kBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: kBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: kArc, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      floatingLabelStyle:
          const TextStyle(color: kText, fontWeight: FontWeight.w600),
      labelStyle: const TextStyle(color: kTextSec, fontSize: 14),
      hintStyle: const TextStyle(color: kTextMut, fontSize: 14),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: kArc,
        foregroundColor: kOnArc,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        minimumSize: const Size(0, kMinTapTarget),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(
          fontFamily: kWorkshopFontFamily,
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kArc,
        side: const BorderSide(color: kArc),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        minimumSize: const Size(0, kMinTapTarget),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(
          fontFamily: kWorkshopFontFamily,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: kTextSec,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: kArc,
      foregroundColor: kOnArc,
      elevation: 2,
      shape: StadiumBorder(),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 66,
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
      indicatorColor: const Color(0xFFDEEFE7),
      elevation: 0,
      labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
            color: states.contains(WidgetState.selected) ? kArc : kTextSec,
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          )),
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: kArc,
      unselectedLabelColor: kTextSec,
      indicatorColor: kArc,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: kBorder,
      labelStyle: TextStyle(
          fontFamily: kWorkshopFontFamily,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3),
      unselectedLabelStyle:
          TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
    ),
    dividerTheme:
        const DividerThemeData(color: kBorder, thickness: 1, space: 0),
    chipTheme: ChipThemeData(
      backgroundColor: kCard,
      side: const BorderSide(color: kBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      labelStyle: const TextStyle(
          fontFamily: kWorkshopFontFamily, color: kText, fontSize: 13),
      deleteIconColor: kTextSec,
    ),
    dialogTheme: DialogThemeData(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: kCard,
      surfaceTintColor: Colors.transparent,
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      collapsedIconColor: kTextSec,
      iconColor: kArc,
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    ),
    dataTableTheme: DataTableThemeData(
      headingTextStyle: const TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 13,
        color: kArc,
      ),
      dataTextStyle: const TextStyle(fontSize: 13, color: kTextSec),
      headingRowColor: WidgetStateProperty.all(kCard),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: kBorder)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: kCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: kBorder,
      contentTextStyle: const TextStyle(fontFamily: kWorkshopFontFamily, color: kText),
      actionTextColor: kArc,
      closeIconColor: kTextSec,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    dropdownMenuTheme: const DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(kCard),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return kArc;
          return kCard;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return kOnArc;
          return kTextSec;
        }),
        side: WidgetStateProperty.all(const BorderSide(color: kBorder)),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
    textTheme: const TextTheme(
      headlineMedium: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        color: kText,
        letterSpacing: -0.3,
      ),
      titleLarge: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        color: kText,
        letterSpacing: -0.2,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: kText,
        letterSpacing: 0.1,
      ),
      titleSmall:
          TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kTextSec),
      bodyLarge:
          TextStyle(fontSize: 15, fontWeight: FontWeight.w400, color: kTextSec),
      bodyMedium:
          TextStyle(fontSize: 14, fontWeight: FontWeight.w400, color: kTextSec),
      bodySmall:
          TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: kTextSec),
      labelLarge: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: kText,
        letterSpacing: 0.3,
      ),
    ),
  );
}
