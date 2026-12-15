import 'package:flutter/material.dart';

/// Strengthen field boundaries without rescaling the user's text, diagrams,
/// or fixed-width toolbars. Preserve the active palette and disabled states.
ThemeData fieldTheme(ThemeData base) {
  final old = base.colorScheme;
  final dark = old.brightness == Brightness.dark;
  final ink = dark ? Colors.white : const Color(0xff101b20);
  final border = dark ? const Color(0xffbad1ca) : const Color(0xff37554c);
  final primary = dark ? const Color(0xff8ce5ce) : const Color(0xff005145);
  final scheme = old.copyWith(
    primary: primary,
    onPrimary: dark ? Colors.black : Colors.white,
    primaryContainer: dark ? const Color(0xff123f38) : old.primaryContainer,
    onPrimaryContainer: dark ? const Color(0xffb5ffed) : old.onPrimaryContainer,
    onSurface: ink,
    onSurfaceVariant: ink,
    outline: border,
  );
  OutlineInputBorder outline(Color color, double width) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: color, width: width),
      );
  ButtonStyle large(ButtonStyle? style) =>
      (style ?? const ButtonStyle()).copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(0, 58)),
        tapTargetSize: MaterialTapTargetSize.padded,
      );
  return base.copyWith(
    colorScheme: scheme,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      enabledBorder: outline(border, 1.8),
      focusedBorder: outline(primary, 3),
      labelStyle: TextStyle(color: ink, fontWeight: FontWeight.w600),
      floatingLabelStyle: TextStyle(color: ink, fontWeight: FontWeight.w700),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 19),
    ),
    elevatedButtonTheme:
        ElevatedButtonThemeData(style: large(base.elevatedButtonTheme.style)),
    filledButtonTheme:
        FilledButtonThemeData(style: large(base.filledButtonTheme.style)),
    outlinedButtonTheme:
        OutlinedButtonThemeData(style: large(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(
        style: (base.textButtonTheme.style ?? const ButtonStyle()).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(48, 52)),
    )),
    chipTheme: base.chipTheme.copyWith(
      side: BorderSide(color: border, width: 1.5),
    ),
    listTileTheme: base.listTileTheme.copyWith(minTileHeight: 64),
  );
}
