import 'package:cut_list_app/data/heat_tint.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/heat_tint_screen.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Sample is compared with the selected project limit',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(540, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child:
            MaterialApp(theme: buildAppTheme(), home: const HeatTintScreen())));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Pharma (').first);
    await tester.pumpAndSettle();
    expect(await loadHeatTintLimit(), 2);
    final tile = find.byKey(const ValueKey('heat-tint-sample-3'));
    expect(find.descendant(of: tile, matching: find.text('OK spożywczy')),
        findsNothing);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('Próbka 3'), findsOneWidget);
    expect(find.text('Limit 2'), findsOneWidget);
  });

  for (final (width, scale, language) in [
    (320.0, 1.5, AppLanguage.pl),
    (390.0, 2.0, AppLanguage.pl),
    (980.0, 1.0, AppLanguage.en),
  ]) {
    testWidgets('colour sample stays readable and opens at $width / $scale',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(language),
        child:
            MaterialApp(theme: buildAppTheme(), home: const HeatTintScreen()),
      ));
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('heat-tint-sample-1'));
      await tester.scrollUntilVisible(tile, 190);
      await Scrollable.ensureVisible(tester.element(tile), alignment: 0.1);
      await tester.pumpAndSettle();
      final level = kHeatTintLevels.first;
      final pl = language == AppLanguage.pl;
      final name = find.descendant(
          of: tile, matching: find.text(pl ? level.namePl : level.nameEn));
      final badge = find.descendant(of: tile, matching: find.text('OK pharma'));
      if (width < 400) {
        expect(tester.getSize(name).width, greaterThan(145));
        expect(tester.getTopLeft(badge).dy,
            greaterThan(tester.getBottomLeft(name).dy));
      }
      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining(pl ? 'Poziom 1' : 'Level 1'), findsOneWidget);
      await tester.tap(find.text(pl ? 'Zamknij' : 'Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
