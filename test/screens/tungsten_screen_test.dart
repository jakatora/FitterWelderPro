import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/tungsten_screen.dart';

Future<void> _pump(WidgetTester tester, AppLanguage lang) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(lang),
    child: const MaterialApp(home: TungstenScreen()),
  ));
  await tester.pumpAndSettle();
}

Finder _ampsField() => find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.labelText == 'Welding current (A, DC-)' ||
              w.decoration?.labelText == 'Prąd spawania (A, DC-)'),
      description: 'amps field',
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Dobór średnicy to zwykły odczyt z tabeli DC− (lib/data/tungsten.dart),
  // nie model AI — etykieta „AI sugeruje” wprowadzała w błąd.
  testWidgets('EN: override dialog says "From table", not "AI suggests"',
      (tester) async {
    await _pump(tester, AppLanguage.en);
    await tester.enterText(_ampsField(), '90');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ø 2.4 mm'));
    await tester.pumpAndSettle();

    expect(find.textContaining('AI suggests'), findsNothing);
    expect(find.text('From table: Ø 1.6 mm — you are picking Ø 2.4 mm.'),
        findsOneWidget);
  });

  testWidgets('PL: okno nadpisania mówi „Z tabeli”, nie „AI sugeruje”',
      (tester) async {
    await _pump(tester, AppLanguage.pl);
    await tester.enterText(_ampsField(), '90');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ø 2.4 mm'));
    await tester.pumpAndSettle();

    expect(find.textContaining('AI sugeruje'), findsNothing);
    expect(
        find.text('Z tabeli: Ø 1.6 mm — wybierasz Ø 2.4 mm.'), findsOneWidget);
  });

  Finder k(String code) => find.byKey(ValueKey('tungsten-$code'));
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('exact limits, invalid input and no extrapolation', (t) async {
    await _pump(t, AppLanguage.pl);
    for (final value in ['400,01', '14,95', '0', ',', '']) {
      await t.enterText(_ampsField(), value);
      await t.pumpAndSettle();
      expect(k('result'), findsNothing);
      expect(k('copy'), findsNothing);
      if (value.contains(',') && value.length > 1) {
        expect(find.textContaining('$value A poza'), findsOneWidget);
      }
    }
    await t.enterText(_ampsField(), '400');
    await t.pumpAndSettle();
    expect(k('result'), findsOneWidget);
    expect(t.widget<Text>(k('dia')).data, 'Ø 3.2 mm');
    await tap(t, k('row-1.6'));
    expect(k('mismatch'), findsOneWidget);
    expect(find.text('Zapisz'), findsNothing);
    await tap(t, find.text('Wróć'));
    expect(k('history'), findsNothing);
  });
  testWidgets('two sizes, override, notes, stock, clipboard and restart',
      (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _pump(t, AppLanguage.pl);
    await t.enterText(_ampsField(), '75,5');
    await t.pumpAndSettle();
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.6 mm');
    await tap(t, find.byKey(const ValueKey('stock-1.0')));
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.6 mm');
    await tap(t, k('row-1.0'));
    await t.enterText(k('reason'), '  ');
    await t.pumpAndSettle();
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Zapisz'))
            .onPressed,
        isNull);
    await tap(t, find.text('Cienka ścianka'));
    await t.enterText(k('joint'), 'ZL-11');
    await t.enterText(k('stamp'), 'JK-12');
    await tap(t, find.text('Zapisz'));
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.0 mm');
    await tap(t, k('copy'));
    for (final needle in [
      '75,5 A',
      'Ø 1.0 mm',
      'Z tabeli: Ø 1.6 mm',
      'JK-12',
      'ZL-11',
      'Cienka ścianka',
      '6–8 l/min'
    ]) {
      expect(copied, contains(needle));
    }
    await t.enterText(_ampsField(), '95.5');
    await t.pumpAndSettle();
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.6 mm');
    await tap(t, k('copy'));
    expect(copied, isNot(contains('ZL-11')));
    await t.pumpWidget(const SizedBox.shrink());
    await _pump(t, AppLanguage.en);
    expect(k('result'), findsNothing);
    expect(find.textContaining('In stock'), findsOneWidget);
    await tap(t, k('history'));
    expect(find.textContaining('ZL-11 · JK-12'), findsOneWidget);
    await tap(t, find.byTooltip('Copy note'));
    expect(copied, contains('75.5 A'));
    expect(copied, contains('Joint: ZL-11'));
    await t.longPress(k('row-1.0'));
    await t.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('prefs_tungsten_in_stock'), isEmpty);
  });
  testWidgets('legacy integer, malformed entry in the middle, cap 20',
      (t) async {
    Map<String, dynamic> legacy(int i) => {
          'suggested': 1.6,
          'used': 1.6,
          'reason': 'legacy $i',
          'amps': 90,
          'ts': i
        };
    SharedPreferences.setMockInitialValues({
      'prefs_tungsten_overrides': jsonEncode([
        legacy(1),
        {'suggested': 'broken'},
        for (int i = 2; i <= 25; i++) legacy(i)
      ]),
    });
    await _pump(t, AppLanguage.en);
    await tap(t, k('history'));
    expect(find.text('legacy 20'), findsOneWidget);
    expect(find.text('legacy 21'), findsNothing);
    await tap(t, k('history'));
    await t.enterText(_ampsField(), '155.55');
    await t.pumpAndSettle();
    await tap(t, k('row-2.4'));
    await t.enterText(k('reason'), 'my note');
    await tap(t, find.text('Save'));
    final prefs = await SharedPreferences.getInstance();
    final rows =
        jsonDecode(prefs.getString('prefs_tungsten_overrides')!) as List;
    expect(rows.length, 20);
    expect(rows.first['amps'], 155.55);
    expect(rows.last['reason'], 'legacy 19');
  });
  testWidgets('denied clipboard shows an error', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _pump(t, AppLanguage.pl);
    await t.enterText(_ampsField(), '77');
    await t.pumpAndSettle();
    await tap(t, k('copy'));
    expect(find.textContaining('Schowek jest niedostępny'), findsOneWidget);
  });

  testWidgets(
      'refused writes keep confirmed values and retry preserves the note',
      (t) async {
    final disk = _Disk();
    SharedPreferencesStorePlatform.instance = disk;
    await _pump(t, AppLanguage.en);
    await t.enterText(_ampsField(), '75.5');
    await t.pumpAndSettle();
    await tap(t, find.byKey(const ValueKey('stock-1.6')));
    expect(find.text('Changes not saved.'), findsOneWidget);
    expect(find.text('In stock'), findsNothing);
    await tap(t, k('row-1.0'));
    await t.enterText(k('reason'), 'local note');
    await tap(t, find.text('Save'));
    expect(k('history'), findsNothing);
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.6 mm');
    disk.reject = false;
    await tap(t, find.text('Retry'));
    expect(k('history'), findsOneWidget);
    expect(t.widget<Text>(k('dia')).data, 'Ø 1.0 mm');
    expect(find.text('local note'), findsOneWidget);
  });
}

class _Disk extends InMemorySharedPreferencesStore {
  _Disk() : super.empty();
  bool reject = true;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (reject) return false;
    return super.setValue(valueType, key, value);
  }
}
