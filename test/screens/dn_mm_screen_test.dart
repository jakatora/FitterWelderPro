// Ekran DN-MM: DN100 musi pokazywać OD 114,3 mm (ASME B36.10M NPS 4 =
// 4.500 in; EN 10220 seria 1 = 114,3). Wcześniej tabela miała dla DN100
// tylko 104,0 i 108,0.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/dn_mm_screen.dart';

void main() {
  testWidgets('pomiar taśmą, zmiana sposobu pomiaru i dwie bliskie serie', (tester) async {
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen(initialDn: 100)),
    ));
    await tester.tap(find.text('Obwód')); await tester.pumpAndSettle();
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    await tester.enterText(input, '189,44'); await tester.pumpAndSettle();
    expect(find.text('60.30'), findsOneWidget);
    expect(find.text('114.30'), findsNothing);
    await tester.enterText(input, '84,2'); await tester.pumpAndSettle();
    expect(find.text('26.70'), findsOneWidget);
    expect(find.text('26.90'), findsOneWidget);
    expect(find.textContaining('Sprawdź serię'), findsOneWidget);
    await tester.tap(find.text('OD')); await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    await tester.enterText(input, '99999'); await tester.pumpAndSettle();
    expect(find.textContaining('Brak'), findsOneWidget);
  });

  testWidgets('malformed inch marks do not silently match another diameter', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen()),
    ));
    final search = find.byType(TextField);
    await tester.enterText(search, '1"2"');
    await tester.pumpAndSettle();
    expect(find.text('323.90'), findsNothing);
    await tester.enterText(search, '12"');
    await tester.pumpAndSettle();
    expect(find.text('323.90'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('oversized inch fraction does not break search and can be corrected', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen()),
    ));
    final search = find.byType(TextField);
    await tester.enterText(search, '99999999999999999999/2"');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('60.30'), findsNothing);
    await tester.enterText(search, '2"');
    await tester.pumpAndSettle();
    expect(find.text('60.30'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('DN100 → wiersz OD 114.30 z R 152.40 i serią ASME / EN s.1',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen()),
    ));
    await tester.enterText(find.byType(TextField).first, '100');
    await tester.pumpAndSettle();

    expect(find.text('114.30'), findsOneWidget);
    expect(find.text('152.40'), findsOneWidget);
    expect(find.text('ASME / EN s.1'), findsOneWidget);
    // Pozostałe OD dla DN100 zostają, z oznaczoną serią.
    expect(find.text('104'), findsOneWidget);
    expect(find.text('108'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('OD 101,6 (NPS 3 1/2") to DN90', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen()),
    ));
    await tester.tap(find.text('OD'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '101,6');
    await tester.pumpAndSettle();
    expect(find.text('3 1/2"'), findsOneWidget);
    expect(find.text('90'), findsOneWidget);
  });

  // Pole „Szukaj” porównywało `odMm.toString()`, więc „60,3” (przecinek)
  // nie znajdowało rury 60,3; `2"` też nie (G2, P3).
  testWidgets('Szukaj: „60,3” z przecinkiem i 2" znajdują NPS 2', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: DnMmScreen()),
    ));
    await tester.enterText(find.byType(TextField), '60,3');
    await tester.pumpAndSettle();
    expect(find.text('60.30'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '2"');
    await tester.pumpAndSettle();
    expect(find.text('60.30'), findsOneWidget);
    expect(find.text('21.30'), findsNothing);
  });
}
