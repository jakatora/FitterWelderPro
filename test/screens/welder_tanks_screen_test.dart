// Zbiorniki → Tandem na prawdziwej bazie z seedem `tandem_tig_params`
// (poziom na styk: 3/3 → 140/72, 4/4 → 190/100, 3/5 → 180/90).
//  * 3/3 → 140/72 A (punkt startowy);
//  * 1,5/1,5 → „brak danych dla tej grubości”, bez liczby (dawniej 140/72 A
//    opisane jako „wyliczone z zatwierdzonych”);
//  * 4,5/4,5 → 185/95 A z ostrzeżeniem, bo 5 mm ma w danych mniej prądu niż 4 mm;
//  * zdanie o WPS przy wyniku; zakładka „Startowe”, nie „Zatwierdzone”.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/welder_tanks_screen.dart';

import '../support/test_database.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: const MaterialApp(home: WelderTanksScreen()),
  ));
  await _settle(tester);
}

Future<void> _setWalls(WidgetTester tester, String t1, String t2) async {
  await tester.enterText(
      find.widgetWithText(TextField, 'Ścianka 1 (t1) [mm]'), t1);
  await tester.enterText(
      find.widgetWithText(TextField, 'Ścianka 2 (t2) [mm]'), t2);
  await _settle(tester);
}

void expectCurrents(String outside, String inside) {
  expect(
      find.descendant(
          of: find.byKey(const ValueKey('tandem-out')),
          matching: find.text(outside)),
      findsOneWidget);
  expect(
      find.descendant(
          of: find.byKey(const ValueKey('tandem-in')),
          matching: find.text(inside)),
      findsOneWidget);
}

Future<void> _selectPoint(WidgetTester tester, String query) async {
  await tester.tap(find.text('Startowe'));
  await _settle(tester);
  await tester.enterText(find.byType(TextField).first, query);
  await _settle(tester);
  expect(find.byType(ListTile), findsOneWidget);
  expect(find.textContaining('Zatwierdzone:'), findsNothing);
  await tester.tap(find.byType(ListTile));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 80));
    await flushTestDatabase(tester);
  }
  await _settle(tester);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'Punkt fazowany ładuje odwróconą parę, próg i szczelinę. Zmiana szczeliny unieważnia wynik',
      (tester) async {
    await _pump(tester);
    await _selectPoint(tester, '10 × 8,7');
    expect(find.text('8,7'), findsOneWidget);
    expect(find.text('10,0'), findsOneWidget);
    expect(find.text('3,0 mm'), findsOneWidget);
    expectCurrents('175 A', '105 A');
    await tester.enterText(
        find.widgetWithText(TextField, 'Szczelina [mm]'), '3,1');
    await _settle(tester);
    expectCurrents('—', '—');
    await tester.enterText(
        find.widgetWithText(TextField, 'Szczelina [mm]'), '3');
    await _setWalls(tester, '3', '10');
    expectCurrents('—', '—');
    expect(find.textContaining('Próg fazy musi'), findsOneWidget);
  });

  testWidgets('Pozycja i prądy pionu z wyszukiwarki wracają do formularza',
      (tester) async {
    await _pump(tester);
    await _selectPoint(tester, 'pion 70');
    expectCurrents('70 A', '40 A');
    await _setWalls(tester, '3,0001', '3,0001');
    expect(find.textContaining('Pion:'), findsOneWidget);
    await _setWalls(tester, '1', '5');
    expectCurrents('—', '—');
  });

  testWidgets('Wybór szczeliny nie wstawia za użytkownika trzech milimetrów',
      (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Na styk (bez szczeliny)'));
    await _settle(tester);
    await tester.tap(find.text('Na szczelinę').last);
    await _settle(tester);
    expect(find.text('Podaj szczelinę większą od zera.'), findsOneWidget);
    expect(find.text('Kopiuj wynik'), findsNothing);
    expectCurrents('—', '—');
  });

  testWidgets('3/3 → punkt startowy 140/72 A i zdanie o WPS', (tester) async {
    await _pump(tester);
    expect(find.text('Startowe'), findsOneWidget);
    expect(find.text('Zatwierdzone'), findsNothing);
    expectCurrents('140 A', '72 A');
    expect(find.textContaining('Wiąże WPS'), findsOneWidget);
  });

  testWidgets('1,5/1,5 poza zakresem danych → brak liczby', (tester) async {
    await _pump(tester);
    await _setWalls(tester, '1,5', '1,5');
    expectCurrents('—', '—');
    expect(find.textContaining('Brak danych dla tej grubości'), findsOneWidget);
    expect(find.textContaining('140 A'), findsNothing);
  });

  testWidgets('4,5/4,5 → 185/95 A z ostrzeżeniem o niemonotoniczności',
      (tester) async {
    await _pump(tester);
    await _setWalls(tester, '4,5', '4,5');
    expectCurrents('185 A', '95 A');
    expect(find.textContaining('prąd maleje przy rosnącej grubości'),
        findsOneWidget);
  });

  testWidgets('pion 3,5/3,5 → poziom 165/86 × (70/140, 40/72)', (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Pion'));
    await _settle(tester);
    await _setWalls(tester, '3,5', '3,5');
    // 165·70/140 = 82,5 → „83”; 86·40/72 = 47,8 → „48”
    expectCurrents('83 A', '48 A');
  });
}
