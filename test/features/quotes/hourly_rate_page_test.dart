// Ekran „Ile brać za godzinę?": przeliczanie na żywo i zwrot stawki do
// wyceny.

import 'dart:convert';
import 'package:cut_list_app/features/piecework/piecework_store.dart'
    show loadSavedHourlyMinimum;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/domain/quotes/hourly_rate.dart';
import 'package:cut_list_app/features/quotes/hourly_rate_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';

class _RetryStore extends HourlyRateStore {
  int writes = 0;
  @override
  Future<void> save(HourlyRateInput input) async {
    if (++writes == 1) throw StateError('test');
    await super.save(input);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: home),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('pełny próg 110 zł trafia do wyceny bez dodatkowych 50 groszy',
      (t) async {
    const i = HourlyRateInput(
        netIncome: 7450,
        workDaysPerMonth: 20,
        hoursPerDay: 5,
        weeksOff: 0,
        utilizationPct: 100,
        taxPct: 0,
        reservePct: 10);
    SharedPreferences.setMockInitialValues(
        {HourlyRateStore.key: jsonEncode(i.toJson())});
    await pump(t, const HourlyRatePage(pickMode: true));
    expect(find.text('Użyj 110 zł/h w wycenie'), findsOneWidget);
    expect(await loadSavedHourlyMinimum(), 11000);
  });

  testWidgets('zmiana podstawy i powrót zachowują własne stopy', (t) async {
    await pump(t, const HourlyRatePage());
    final field = find.widgetWithText(TextField, 'Stopa podatku');
    Future<void> tapBase(String name) async {
      final f = find.byKey(ValueKey('hr-tax-$name'));
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(field, '17,25');
    await t.pump();
    await tapBase('income');
    expect(t.widget<TextField>(field).controller!.text.replaceAll('.', ','),
        '17,25');
    await tapBase('revenue');
    await t.enterText(field, '9,35');
    await t.pump();
    await tapBase('income');
    expect(t.widget<TextField>(field).controller!.text.replaceAll('.', ','),
        '17,25');
    await tapBase('revenue');
    expect(t.widget<TextField>(field).controller!.text.replaceAll('.', ','),
        '9,35');
    await t.pump(const Duration(seconds: 1));
    expect((await const HourlyRateStore().load()).taxPct, 9.35);
  });

  testWidgets(
      'nierealna stawka nie podmienia zapisu ani nie przechodzi do wyceny',
      (t) async {
    const initial = HourlyRateInput(netIncome: 11234);
    SharedPreferences.setMockInitialValues(
        {HourlyRateStore.key: jsonEncode(initial.toJson())});
    await pump(t, const HourlyRatePage(pickMode: true));
    await t.enterText(find.byKey(const ValueKey('hr-util-1')), '0,00000000001');
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('hr-apply')), findsNothing);
    expect((await const HourlyRateStore().load()).utilizationPct, 75);
  });

  test('uszkodzony zapis nie podstawia do Akordu stawki z przykładu', () async {
    final valid = const HourlyRateInput().toJson();
    for (final value in [
      '{',
      '{}',
      '[]',
      jsonEncode({...valid, 'tax': 'UNKNOWN'}),
      jsonEncode({...valid, 'util': 140}),
      jsonEncode({...valid, 'net': 'x'}),
      jsonEncode({
        ...valid,
        'costs': [100]
      })
    ]) {
      SharedPreferences.setMockInitialValues({HourlyRateStore.key: value});
      expect(await loadSavedHourlyMinimum(), isNull, reason: value);
    }
  });

  testWidgets(
      'odzyskanie po błędzie pamięci zachowuje uszkodzone dane aż do poprawnego zapisu',
      (t) async {
    const broken = '{"net":';
    SharedPreferences.setMockInitialValues({HourlyRateStore.key: broken});
    await pump(t, const HourlyRatePage());
    expect(find.byKey(const ValueKey('hr-damaged')), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(HourlyRateStore.key), broken);
    await t.enterText(find.byKey(const ValueKey('hr-net-1')), '10100');
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(prefs.getString('hourly_rate_v1_corrupt'), broken);
    expect((await const HourlyRateStore().load()).netIncome, 10100);
    expect(find.byKey(const ValueKey('hr-damaged')), findsNothing);
  });

  testWidgets('Dniówka i stawka zachowują godziny i grosze po ponownym wejściu',
      (tester) async {
    await pump(tester, const HourlyRatePage(pickMode: true));
    Future<void> type(String label, String s) async {
      final f = find.widgetWithText(TextField, label);
      await tester.ensureVisible(f);
      await tester.enterText(f, s);
      await tester.pump();
    }

    await type('Na rękę miesięcznie', '12000,45');
    await type('Godzin dziennie', '10');
    expect(find.text('Dniówka (10 h)'), findsOneWidget);
    await type('Dni w miesiącu', '32');
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('hr-apply')), findsNothing);
    expect((await const HourlyRateStore().load()).netIncome, 9000);
    await type('Dni w miesiącu', '20');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, const HourlyRatePage());
    expect(find.text('12000,45'), findsOneWidget);
    expect(find.text('Dniówka (10 h)'), findsOneWidget);
    expect(find.text('143,96'), findsOneWidget);
  });

  testWidgets('Zapis nieudany nie zamyka kalkulatora ani nie przekazuje stawki',
      (tester) async {
    final store = _RetryStore();
    double? picked;
    await pump(
        tester,
        Builder(
            builder: (context) => Scaffold(
                body: FilledButton(
                    onPressed: () async {
                      picked = await Navigator.push<double>(
                          context,
                          MaterialPageRoute(
                              builder: (_) => HourlyRatePage(
                                  pickMode: true, store: store)));
                    },
                    child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final apply = find.byKey(const ValueKey('hr-apply'));
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(find.text('Nie udało się zapisać stawki.'), findsOneWidget);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(picked, isPositive);
    expect(store.writes, 2);
  });

  testWidgets('wyższy cel na rękę podnosi stawkę i zapisuje się',
      (tester) async {
    await pump(tester, const HourlyRatePage());
    expect(find.text('Stawka minimalna'.toUpperCase()), findsOneWidget);
    final before = computeHourlyRate(const HourlyRateInput()).recommendedRate;
    await tester.enterText(
        find.widgetWithText(TextField, 'Na rękę miesięcznie'), '12000');
    await tester.pump(const Duration(seconds: 1));
    final after =
        computeHourlyRate(const HourlyRateInput().copyWith(netIncome: 12000))
            .recommendedRate;
    expect(after, greaterThan(before));
    final saved = await const HourlyRateStore().load();
    expect(saved.netIncome, 12000);
  });

  testWidgets('z wyceny: „Użyj” zwraca stawkę zaokrągloną w górę do 50 gr',
      (tester) async {
    double? picked;
    await pump(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                picked = await Navigator.of(context).push<double>(
                  MaterialPageRoute(
                      builder: (_) => const HourlyRatePage(pickMode: true)),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hr-apply')));
    await tester.pumpAndSettle();
    final expected =
        (computeHourlyRate(const HourlyRateInput()).recommendedRate * 2)
                .ceil() /
            2;
    expect(picked, expected);
  });
}
