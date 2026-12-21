// Ekran kalkulatora kołnierzy: wynik z tabeli, ostrzeżenie, walidacja,
// przełączenie na ASME, wąski ekran.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/features/flange_joint/flange_joint_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';

Future<void> _pump(
  WidgetTester tester, {
  Size size = const Size(800, 2400),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: const FlangeJointPage(),
    ),
  ));
  await tester.pumpAndSettle();
}

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  testWidgets('wybór PN16 DN100 pokazuje śruby i ostrzeżenie', (tester) async {
    await _pump(tester);
    expect(find.textContaining('Momenty są orientacyjne'), findsOneWidget);
    expect(find.textContaining('8 × M16'), findsWidgets);
    expect(_key('fj-result-pcd'), findsOneWidget);
    expect(_key('fj-result-torque'), findsOneWidget);
    expect(_key('fj-sequence'), findsOneWidget);
    expect(find.textContaining('1 → 5 → 3 → 7'), findsOneWidget);
    expect(_key('fj-pass-30'), findsOneWidget);
    expect(_key('fj-pass-60'), findsOneWidget);
    expect(_key('fj-pass-100'), findsOneWidget);
  });

  testWidgets('zła uszczelka — komunikat, bez wyniku', (tester) async {
    await _pump(tester);
    await tester.enterText(_key('fj-gasket'), '41');
    await tester.pumpAndSettle();
    expect(_key('fj-error'), findsOneWidget);
    expect(_key('fj-result-torque'), findsNothing);
  });

  testWidgets('przełączenie na ASME Class 150 DN100 — 8 × 5/8', (tester) async {
    await _pump(tester);
    await tester.tap(_key('fj-std-asme'));
    await tester.pumpAndSettle();
    expect(find.textContaining('8 × 5/8'), findsWidgets);
    expect(find.textContaining('Class 150'), findsWidgets);
  });

  testWidgets('wąski ekran 320×640, tekst ×1,3 — bez wyjątków', (tester) async {
    await _pump(tester, size: const Size(320, 640), textScale: 1.3);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Kołnierze'), findsWidgets);
  });
}
