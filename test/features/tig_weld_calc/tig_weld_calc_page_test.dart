// Ekran: przykłady z test/domain/welding/tig_weld_calc_test.dart.

import 'package:cut_list_app/features/tig_weld_calc/tig_weld_calc_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/widgets/readout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/workshop_fonts.dart';

void main() {
  setUpAll(loadWorkshopFonts);

  Future<void> pump(WidgetTester tester,
      {AppLanguage lang = AppLanguage.pl,
      ThemeData? theme,
      double textScale = 1.0,
      Size size = const Size(1080, 2400)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(lang),
      child: MaterialApp(
        theme: theme ?? buildAppTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const TigWeldCalcPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  String readout(WidgetTester tester, String key) =>
      tester.widget<Readout>(find.byKey(ValueKey(key))).value;

  testWidgets('przedmuch 60,3 × 2 × 1000 mm, 15 L/min, 50 ppm', (tester) async {
    await pump(tester);
    expect(readout(tester, 'tig-purge-volume'), '2,489');
    expect(readout(tester, 'tig-purge-n'), '8,34');
    expect(readout(tester, 'tig-purge-time'), '83');
    expect(find.byKey(const ValueKey('tig-purge-disclaimer')), findsOneWidget);
  });

  testWidgets('pomiar O₂ powyżej celu pokazuje ostrzeżenie', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const ValueKey('tig-o2')), '80');
    await tester.pump();
    expect(find.byKey(const ValueKey('tig-o2-high')), findsOneWidget);
  });

  testWidgets('puste OD — komunikat, bez wyniku', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const ValueKey('tig-od')), '');
    await tester.pump();
    expect(find.byKey(const ValueKey('tig-purge-volume')), findsNothing);
    expect(find.byKey(const ValueKey('tig-purge-error')), findsOneWidget);
  });

  testWidgets('TIG 12 V / 100 A / 100 mm/min → 0,432 kJ/mm', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Energia kJ/mm'));
    await tester.pumpAndSettle();
    expect(readout(tester, 'tig-hi-result'), '0,432');
  });

  testWidgets('HI powyżej zakresu WPS', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Energia kJ/mm'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tig-wps-max')), '0,30');
    await tester.pump();
    expect(find.byKey(const ValueKey('tig-hi-wps-out')), findsOneWidget);
  });

  testWidgets('austenit 3 mm: 10 °C / 150 °C i disclaimer WPS', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Preheat / interpass'));
    await tester.pumpAndSettle();
    expect(readout(tester, 'tig-preheat-min'), '10');
    expect(readout(tester, 'tig-interpass-max'), '150');
    expect(find.textContaining('Obowiązuje WPS'), findsOneWidget);
  });

  testWidgets('ciemny motyw i wąski ekran bez wyjątków', (tester) async {
    await pump(
      tester,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
            seedColor: kArc, brightness: Brightness.dark),
      ),
      textScale: 1.3,
      size: const Size(320, 640),
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('tig-purge-volume')),
      200,
      scrollable: find
          .descendant(
              of: find.byKey(const ValueKey('tig-purge-list')),
              matching: find.byType(Scrollable))
          .first,
    );
    expect(find.byKey(const ValueKey('tig-purge-volume')), findsOneWidget);
  });
}
