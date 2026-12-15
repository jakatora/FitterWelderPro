// Orbital TIG: poza zakresem modelu autogenicznego komunikat zamiast liczby
// (przegląd G4: 168,3 × 6,0 → 308 A); HI z konwencją EN i wartością ASME.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/orbital_tig_screen.dart';

Finder _field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
    );

Future<void> _enter(WidgetTester tester, String od, String wall) async {
  await tester.enterText(_field('Tube OD (mm)'), od);
  await tester.enterText(_field('Wall (mm)'), wall);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
}

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 3400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.en),
    child: const MaterialApp(home: OrbitalTigScreen()),
  ));
}

void main() {
  testWidgets(
      'Wynik i akcja kopiowania znikają zaraz po zmianie, przed końcem opóźnienia',
      (tester) async {
    await _pump(tester);
    await _enter(tester, '25.4', '1.65');
    expect(find.text('Copy all parameters'), findsOneWidget);
    await tester.enterText(_field('Tube OD (mm)'), '3.3');
    await tester.pump(const Duration(milliseconds: 5));
    expect(find.text('Copy all parameters'), findsNothing);
    expect(find.text('Sector 1 (start)'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('less than half'), findsOneWidget);
    await _enter(tester, '50', '1.5');
    await tester.enterText(_field('Arc voltage (V)'), '20.01');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Copy all parameters'), findsNothing);
    await tester.enterText(_field('Arc voltage (V)'), '');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('·  10 V'), findsOneWidget);
    await tester.enterText(_field('Tube OD (mm)'), '60');
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Copy all parameters'), findsNothing);
  });

  testWidgets(
      'Schowek zawiera dokładne wymiary, napięcie, czasy i oba rodzaje energii',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? report;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (report != null) throw PlatformException(code: 'clipboard-denied');
        report = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _pump(tester);
    await _enter(tester, '50,85', '2,75');
    await tester.enterText(_field('Arc voltage (V)'), '10,55');
    await tester.enterText(_field('Welder stamp / WPS (opt.)'), 'QA-X');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Copy all parameters'));
    await tester.pumpAndSettle();
    for (final expected in [
      'OD 50.85 × t 2.75 mm',
      '10.55 V',
      '80.5 mm/min',
      '0.504 rpm',
      '119.1 s',
      '238.1 s',
      '0.65 kJ/mm',
      '1.09 kJ/mm',
      'QA-X',
      'follow the WPS'
    ]) {
      expect(report, contains(expected));
    }
    await tester.tap(find.text('Copy all parameters'));
    await tester.pumpAndSettle();
    expect(find.textContaining('clipboard is unavailable'), findsOneWidget);
  });

  testWidgets('168,3 × 6,0 → komunikat, bez prądu; 50,8 × 1,65 → wynik',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: const MaterialApp(home: OrbitalTigScreen()),
    ));

    await _enter(tester, '168.3', '6');
    expect(find.textContaining('outside autogenous'), findsOneWidget);
    expect(find.text('308 A'), findsNothing);
    expect(find.text('Sector 1 (start)'), findsNothing);

    await _enter(tester, '50.8', '1.65');
    expect(find.textContaining('outside autogenous'), findsNothing);
    expect(find.text('Sector 1 (start)'), findsOneWidget);
    expect(
        find.text('Heat input (approx.) — EN 1011-1, η 0.6'), findsOneWidget);
    expect(find.text('0.31 kJ/mm'), findsOneWidget);
    expect(find.text('0.51 kJ/mm'), findsOneWidget);
  });
}
