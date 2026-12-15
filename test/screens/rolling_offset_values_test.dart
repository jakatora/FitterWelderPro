// Rolling offset (lib/screens/rolling_offset_screen.dart) — liczby.
//
// Rise = odsadzka pionowa, Spread = odsadzka pozioma (boczna), θ = kąt kolan.
//   True offset = √(Rise² + Spread²);  Travel = True offset / sin θ
//   Obrót płaszczyzny odsadzki (obrót kolana):
//     od pionu   = atan(Spread / Rise)
//     od poziomu = atan(Rise / Spread) = 90° − od pionu
//   Długość cięcia = Travel − 2·T − 2·szczelina,
//     T = take-out kolana LR ASME B16.9-2018: 45° → B (tab. 6.1-1),
//         inny kąt → A·tan(θ/2) (segment kolana 90°, §6.2.4)
//
// a) 300 / 400 / 45°: √(90 000 + 160 000) = 500; 500/sin45° = 707,11
//    obrót od pionu atan(400/300) = 53,13°, od poziomu 36,87°
// b) 250 / 600 / 30°: √(62 500 + 360 000) = 650; 650/sin30° = 1300,0
//    obrót od pionu atan(600/250) = 67,38°, od poziomu atan(250/600) = 22,62°
// c) (a) + DN100, szczelina 3: T = B = 2,5" → 64 mm
//    cięcie = 707,11 − 128 − 6 = 573,11 → 573,1
// d) (b) + DN100, szczelina 0: T = 152·tan15° = 40,73
//    cięcie = 1300 − 81,46 = 1218,54 → 1218,5

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/rolling_offset_screen.dart';

Widget _app(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: child),
    );

Finder _field(String label, {required bool readOnly}) => find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.decoration?.labelText == label &&
          w.readOnly == readOnly,
      description: 'TextField "$label" readOnly=$readOnly',
    );

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final f = _field(label, readOnly: false);
  expect(f, findsOneWidget, reason: label);
  await tester.ensureVisible(f);
  await tester.enterText(f, value);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

String _result(WidgetTester tester, String label) =>
    tester.widget<TextField>(_field(label, readOnly: true)).controller!.text;

const _rise = 'Rise (odchylenie pionowe)';
const _spread = 'Spread (odchylenie boczne)';
const _travel = 'Między osiami kolan (Travel)';
const _rollV = 'Obrót od pionu';
const _rollH = 'Obrót od poziomu';
const _takeout = 'Take-out kolana T';
const _cut = 'Rura do cięcia';

Future<void> _pickDn(WidgetTester tester, String item) async {
  await _tap(tester, find.byType(DropdownButtonFormField<int>));
  // The menu builds off-screen DNs lazily.
  if (find.text(item).evaluate().isEmpty) {
    await tester.scrollUntilVisible(find.text(item), 150,
        scrollable: find.byType(Scrollable).last);
  }
  await tester.ensureVisible(find.text(item).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('odsadzka pokazuje oba kolana i prowadzi od osi do wstawki',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    const sketch = ValueKey('rolling-sketch');
    const choose = ValueKey('rolling-choose-elbows');
    expect(find.byKey(sketch), findsNothing);
    await _enter(tester, _rise, '300');
    await _enter(tester, _spread, '400');
    await _tap(tester, find.text('OBLICZ'));
    expect(find.byKey(sketch), findsOneWidget);
    expect(find.text('Dwa kolana po 45°'), findsOneWidget);
    expect(_result(tester, _travel), '707.1');
    await _tap(tester, find.byKey(choose));
    expect(find.byType(DropdownButtonFormField<int>).hitTestable(), findsOneWidget);
    await _pickDn(tester, 'DN100 (4")');
    expect(find.byKey(sketch), findsNothing);
    await _enter(tester, 'Szczelina spoiny (mm)', '3');
    await _tap(tester, find.text('OBLICZ'));
    expect(find.byKey(choose), findsNothing);
    expect(_result(tester, _cut), '573.1');
    await _tap(tester, find.text('60°'));
    expect(find.byKey(sketch), findsNothing);
    expect(find.byKey(const ValueKey('rolling-copy')), findsNothing);
    await _tap(tester, find.text('OBLICZ'));
    expect(find.text('Dwa kolana po 60°'), findsOneWidget);
    expect(_result(tester, _travel), '577.4');
    expect(_result(tester, _cut), '395.8');
    await _tap(tester, find.text('Inny'));
    await _enter(tester, 'Kąt kolana (°)', '90');
    await _tap(tester, find.text('OBLICZ'));
    expect(find.text('Dwa kolana po 90°'), findsOneWidget);
    expect(_result(tester, _cut), '190.0');
    await _tap(tester, find.byIcon(Icons.refresh));
    expect(find.byKey(sketch), findsNothing);
  });

  testWidgets('320 dp przy 180% mieści cały wynik cięcia przed jednostką',
      (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _tap(tester, find.text('Inny'));
    final inputs = find.byWidgetPredicate((w) => w is TextField && !w.readOnly);
    await tester.enterText(inputs.at(0), '5,2');
    await tester.enterText(inputs.at(1), '0');
    await tester.enterText(inputs.at(2), '12000');
    await _pickDn(tester, 'DN100 (4")');
    await tester.enterText(inputs.at(3), '3');
    await _tap(tester, find.text('OBLICZ'));
    final number = find.text('132382.9');
    expect(number, findsOneWidget);
    final field = find.ancestor(of: number, matching: find.byType(InputDecorator));
    final unit = find.descendant(of: field, matching: find.text('mm'));
    expect(tester.getTopRight(number).dx + 6, lessThan(tester.getTopLeft(unit).dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('powrót z pomiaru wymaga decyzji i zachowuje T1 po anulowaniu',
      (tester) async {
    await tester.pumpWidget(_app(Builder(
        builder: (context) => Scaffold(
            body: TextButton(
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => const RollingOffsetScreen())),
                child: const Text('Otwórz'))))));
    await _tap(tester, find.text('Otwórz'));
    await _pickDn(tester, 'Własne T1 i T2');
    await _enter(tester, 'Zabudowa T1', '63,25');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Wróć do edycji'));
    expect(find.text('63,25'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Porzuć'));
    expect(find.text('Otwórz'), findsOneWidget);
    expect(find.byType(RollingOffsetScreen), findsNothing);
  });

  testWidgets('błędna szczelina nie pozostawia częściowo poprawnego wyniku',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '300');
    await _enter(tester, _spread, '400');
    await _pickDn(tester, 'DN100 (4")');
    await _enter(tester, 'Szczelina spoiny (mm)', '3');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _cut), '573.1');
    for (final value in ['−2', '2,,5', '9' * 308]) {
      await _enter(tester, 'Szczelina spoiny (mm)', value);
      await _tap(tester, find.text('OBLICZ'));
      expect(_result(tester, _travel), isEmpty);
      expect(find.byKey(const ValueKey('rolling-copy')), findsNothing);
    }
  });

  testWidgets('mierzone zabudowy, dwie szczeliny, kopia i zmiana wymiaru',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '300');
    await _enter(tester, _spread, '400');
    await _pickDn(tester, 'Własne T1 i T2');
    await _enter(tester, 'Zabudowa T1', '63,25');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), isEmpty);
    await _enter(tester, 'Zabudowa T2', '65,75');
    await _enter(tester, 'Szczelina spoiny (mm)', '2,5');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _cut), '573.1');
    await _tap(tester, find.byKey(const ValueKey('rolling-copy')));
    expect(copied, contains('T1 63,25 mm'));
    expect(copied, contains('T2 65,75 mm'));
    expect(copied, contains('2 × 2,5 mm'));
    expect(copied, contains('573,1 mm'));
    expect(copied, isNot(contains('DN')));
    tester.widget<TextField>(_field(_rise, readOnly: false)).controller!.text =
        '620';
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rolling-copy')), findsNothing);
    expect(_result(tester, _travel), isEmpty);
  });

  testWidgets('kąt 37,5° używa połowy 18,75° i zmiana na ujemny czyści wynik',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _tap(tester, find.text('Inny'));
    await _enter(tester, 'Kąt kolana (°)', '37,5');
    await _enter(tester, _rise, '0');
    await _enter(tester, _spread, '700');
    await _pickDn(tester, 'DN100 (4")');
    await _tap(tester, find.text('OBLICZ'));
    expect(find.textContaining('tan(18,75°)'), findsOneWidget);
    expect(_result(tester, _cut), '1046.7');
    expect(find.text('Dwa kolana po 37,5°'), findsOneWidget);
    await _enter(tester, 'Kąt kolana (°)', '-30');
    expect(_result(tester, _travel), isEmpty);
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), isEmpty);
  });

  testWidgets(
      'przy zbyt krótkim odcinku pokazuje niedobór i blokuje kopiowanie cięcia',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _tap(tester, find.text('Inny'));
    await _enter(tester, 'Kąt kolana (°)', '90');
    await _enter(tester, _rise, '0');
    await _enter(tester, _spread, '300');
    await _pickDn(tester, 'DN100 (4")');
    await _enter(tester, 'Szczelina spoiny (mm)', '3');
    await _tap(tester, find.text('OBLICZ'));
    expect(find.textContaining('Brakuje 10 mm'), findsOneWidget);
    for (final value in ['300', '310', '310,04']) {
      await _enter(tester, _spread, value);
      await _tap(tester, find.text('OBLICZ'));
      expect(_result(tester, _cut), isEmpty);
      expect(find.byKey(const ValueKey('rolling-sketch')), findsNothing);
      expect(find.byKey(const ValueKey('rolling-copy')), findsNothing);
    }
    await _tap(tester, find.byIcon(Icons.refresh));
    expect(find.text('DN100 (4")'), findsNothing);
    expect(_field('Szczelina spoiny (mm)', readOnly: false), findsNothing);
  });

  group('czyste funkcje', () {
    test('obrót od pionu atan(Spread/Rise): 250/600 → 67,38°', () {
      expect(rollFromVerticalDeg(250, 600),
          closeTo(math.atan(600 / 250) * 180 / math.pi, 1e-9));
      expect(rollFromVerticalDeg(250, 600), closeTo(67.38, 0.01));
      expect(90 - rollFromVerticalDeg(250, 600), closeTo(22.62, 0.01));
    });

    test('długość cięcia = travel − 2T − 2·szczelina', () {
      expect(rollingCutLengthMm(travelMm: 707.107, takeoutMm: 64, gapMm: 3),
          closeTo(573.107, 1e-9));
    });
  });

  testWidgets('300/400/45° → Travel 707.1, obrót 53.1° od pionu',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '300');
    await _enter(tester, _spread, '400');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), '707.1');
    expect(_result(tester, _rollV), '53.1');
    expect(_result(tester, _rollH), '36.9');
    expect(_field(_cut, readOnly: true), findsNothing,
        reason: 'bez DN nie ma długości cięcia');
  });

  testWidgets('250/600/30° → Travel 1300.0, obrót 22.6° od poziomu',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _tap(tester,
        find.ancestor(of: find.text('30°'), matching: find.byType(InkWell)));
    await _enter(tester, _rise, '250');
    await _enter(tester, _spread, '600');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), '1300.0');
    expect(_result(tester, _rollV), '67.4');
    expect(_result(tester, _rollH), '22.6');
  });

  testWidgets('jedna płaszczyzna: jawne 0 działa, brak pomiaru wymaga wpisu',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '0');
    await _enter(tester, _spread, '400');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), '565.7');
    expect(_result(tester, _rollV), '90.0');
    expect(_result(tester, _rollH), '0.0');
    expect(find.byKey(const ValueKey('rolling-end-view')), findsOneWidget);
    await _tap(tester, find.text('Pokaż jak'));
    expect(find.textContaining('Osie są na tej samej wysokości'), findsOneWidget);
    expect(find.textContaining('atan(Spread / Rise)'), findsNothing);
    await _enter(tester, _rise, '400');
    await _enter(tester, _spread, '0');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _rollV), '0.0');
    expect(_result(tester, _rollH), '90.0');
    expect(find.textContaining('Osie są jedna nad drugą'), findsOneWidget);
    await _enter(tester, _spread, '');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), isEmpty);
  });

  testWidgets('DN100, 45°, szczelina 3 → cięcie 573.1 (T = B = 64)',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '300');
    await _enter(tester, _spread, '400');
    await _pickDn(tester, 'DN100 (4")');
    await _enter(tester, 'Szczelina spoiny (mm)', '3');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _takeout), '64.0');
    expect(_result(tester, _cut), '573.1');
    expect(find.textContaining('tab. 6.1-1'), findsOneWidget);
  });

  testWidgets('zbyt mała odsadzka nie podaje ujemnej rury do skopiowania',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _enter(tester, _rise, '30');
    await _enter(tester, _spread, '40');
    await _pickDn(tester, 'DN100 (4")');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _travel), '70.7');
    expect(_result(tester, _cut), isEmpty);
    expect(find.textContaining('Kolana nachodzą'), findsOneWidget);
    final copy = find.descendant(
        of: _field(_cut, readOnly: true), matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(copy).onPressed, isNull);
  });

  testWidgets('DN100, 30° → T = 152·tan15° = 40.7, cięcie 1218.5',
      (tester) async {
    await tester.pumpWidget(_app(const RollingOffsetScreen()));
    await _tap(tester,
        find.ancestor(of: find.text('30°'), matching: find.byType(InkWell)));
    await _enter(tester, _rise, '250');
    await _enter(tester, _spread, '600');
    await _pickDn(tester, 'DN100 (4")');
    await _tap(tester, find.text('OBLICZ'));
    expect(_result(tester, _takeout), '40.7');
    expect(_result(tester, _cut), '1218.5');
    expect(find.textContaining('§6.2.4'), findsOneWidget);
  });
}
