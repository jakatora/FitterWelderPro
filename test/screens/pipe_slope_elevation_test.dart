import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/pipe_slope_screen.dart';

void main() {
  testWidgets('a ratio from the drawing works in both directions and clears on invalid input', (tester) async {
    tester.view.physicalSize = const Size(950, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: PipeSlopeScreen()),
    ));
    Finder field(String label, {bool output = false}) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label && w.readOnly == output);
    Future<void> calculate() async {
      await tester.tap(find.text('OBLICZ'));
      await tester.pumpAndSettle();
    }

    await tester.enterText(field('Rzut poziomy'), '6000');
    final shortcut = find.descendant(
      of: find.byType(ActionChip),
      matching: find.textContaining('1:150'),
    );
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.text('6000,13 mm'), findsOneWidget);
    expect(tester.widget<TextField>(field('Wznios', output: true)).controller!.text, '40,0');
    expect(tester.widget<TextField>(field('Nachylenie')).controller!.text, '1:150');
    await tester.enterText(field('Nachylenie'), '0,67');
    await calculate();
    expect(tester.widget<TextField>(field('Wznios', output: true)).controller!.text, '40,2');
    await tester.enterText(field('Nachylenie'), '1:150');
    await calculate();
    expect(tester.widget<TextField>(field('Wznios', output: true)).controller!.text, '40,0');
    await tester.tap(find.text('Oblicz rzut poziomy'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Wznios'), '40');
    await calculate();
    final length = tester.widget<TextField>(field('Rzut poziomy', output: true)).controller!;
    expect(length.text, '6000,0');
    await tester.enterText(field('Nachylenie'), '1:0');
    await calculate();
    expect(length.text, isEmpty);
    expect(find.byKey(const ValueKey('inclined-length')), findsNothing);
  });

  testWidgets('rzędna zmienia kierunek i znika po edycji długości', (tester) async {
    tester.view.physicalSize = const Size(950, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: PipeSlopeScreen()),
    ));
    Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label && !w.readOnly);
    await tester.enterText(field('Rzut poziomy'), '6000');
    await tester.enterText(field('Nachylenie'), '1,25');
    await tester.tap(find.text('OBLICZ'));await tester.pumpAndSettle();
    await tester.tap(find.text('Rzędna końca odcinka'));await tester.pumpAndSettle();
    final start = find.byKey(const ValueKey('slope-start-elevation'));
    await tester.enterText(start, '100');
    await tester.pumpAndSettle();
    expect(find.text('99,925 m'), findsOneWidget);
    await tester.tap(find.text('W górę'));await tester.pumpAndSettle();
    expect(find.text('100,075 m'), findsOneWidget);
    await tester.enterText(start, '-0,025');await tester.pumpAndSettle();
    expect(find.text('0,050 m'), findsOneWidget);
    await tester.enterText(field('Rzut poziomy'), '7000');
    await tester.pumpAndSettle();
    expect(find.text('0,050 m'), findsNothing);
    expect(find.textContaining('Najpierw oblicz'), findsOneWidget);
  });
}
