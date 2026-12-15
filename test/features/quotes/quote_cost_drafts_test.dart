import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/features/quotes/quote_costs_tab.dart';
import 'package:cut_list_app/features/quotes/quote_summary_tab.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Dao extends WeldQuoteDao {
  @override
  Future<WeldQuote> save(WeldQuote q) async => q;
}

class _FailedStore extends QuoteSettingsStore {
  @override
  Future<void> save(QuoteSettings settings) async =>
      throw StateError('write error');
}

const _quote = WeldQuote(
    id: 'validity',
    title: 'DN100',
    extras: [
      QuoteExtra(
          id: 'e', description: 'TIG', quantity: 2, unit: 'h', unitPrice: 70),
    ],
    createdAt: 1,
    updatedAt: 1);

Future<void> _open(WidgetTester t, Widget page) async {
  t.view.physicalSize = const Size(840, 4200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(
      home: Scaffold(
          body: Builder(
              builder: (c) => TextButton(
                    onPressed: () => Navigator.of(c)
                        .push(MaterialPageRoute<void>(builder: (_) => page)),
                    child: const Text('Open'),
                  ))),
    ),
  ));
  await t.tap(find.text('Open'));
  await t.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Finder cost(String id, [int gen = 0]) =>
      find.byKey(ValueKey('cost-$id-$gen'));
  final bar = find.byKey(const ValueKey('quote-total-bar'));
  final save = find.byKey(const ValueKey('save-my-rates'));
  Future<void> editor(WidgetTester t, [WeldQuote quote = _quote]) => _open(
      t,
      QuoteEditPage(
          quote: quote,
          settings: const QuoteSettings(),
          initialTab: 2,
          dao: _Dao()));
  Future<void> enter(WidgetTester t, String id, String text) async {
    await t.enterText(cost(id), text);
    await t.pumpAndSettle();
  }

  testWidgets('pusta robocizna i błędne NDT blokują cenę aż do obu poprawek',
      (t) async {
    await editor(t);
    await enter(t, 'welder', '');
    await enter(t, 'ndt-pct-RT', '101');
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    expect(find.text('RAZEM NETTO'), findsNothing);
    await t.tap(bar);
    await t.pumpAndSettle();
    expect(find.byType(QuoteSummaryTab), findsNothing);
    await t.tap(find.text('Popraw koszty'));
    await t.pumpAndSettle();
    await enter(t, 'welder', '97,125');
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    await enter(t, 'ndt-pct-RT', '25');
    expect(t.widget<FilledButton>(save).onPressed, isNotNull);
    await t.tap(bar);
    await t.pumpAndSettle();
    final quote = t.widget<QuoteSummaryTab>(find.byType(QuoteSummaryTab)).quote;
    expect(quote.rates.welderRate, 97.125);
    expect(quote.rates.ndtOf(NdtMethod.rt).percent, 25);
  });

  testWidgets('precyzja stawki po otwarciu, pusta opcjonalna DI dozwolona',
      (t) async {
    await editor(
        t,
        _quote.copyWith(
            rates: const QuoteRates(welderRate: 97.125, marketDiRate: 77)));
    final field = t.widget<TextField>(
        find.descendant(of: cost('welder'), matching: find.byType(TextField)));
    expect(field.controller!.text.replaceAll(',', '.'), '97.125');
    await enter(t, 'di-rate', '');
    await t.tap(bar);
    await t.pumpAndSettle();
    expect(
        t
            .widget<QuoteSummaryTab>(find.byType(QuoteSummaryTab))
            .quote
            .rates
            .marketDiRate,
        0);
  });

  testWidgets('wczytanie stawek czyści nieprawidłową edycję i przywraca wynik',
      (t) async {
    await editor(t);
    await enter(t, 'overhead', '301');
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    await t.tap(find.byKey(const ValueKey('load-my-rates')));
    await t.pumpAndSettle();
    await t.tap(find.text('Wczytaj'));
    await t.pumpAndSettle();
    expect(cost('overhead', 1), findsOneWidget);
    expect(t.widget<FilledButton>(save).onPressed, isNotNull);
    expect(find.text('RAZEM NETTO'), findsOneWidget);
  });

  testWidgets(
      'błędny profil po zwinięciu i ponownym otwarciu nadal wymaga poprawy',
      (t) async {
    await editor(t);
    final tile = find.text('Założenia procesów');
    await t.tap(tile);
    await t.pumpAndSettle();
    await enter(t, 'eff-TIG', '101');
    await t.tap(tile);
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    await t.tap(tile);
    await t.pumpAndSettle();
    expect(find.text('101'), findsOneWidget);
    await enter(t, 'eff-TIG', '92');
    expect(t.widget<FilledButton>(save).onPressed, isNotNull);
  });

  testWidgets('wyłączenie formowania nie zostawia błędu ukrytego pola',
      (t) async {
    await editor(t, _quote.copyWith(purge: true));
    await enter(t, 'purge-ppm', '0');
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    await t.tap(find.text('Dane'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('quote-purge')));
    await t.pumpAndSettle();
    await t.tap(bar);
    await t.pumpAndSettle();
    expect(t.widget<QuoteSummaryTab>(find.byType(QuoteSummaryTab)).quote.purge,
        isFalse);
  });

  testWidgets('koszty i szablon odrzucają tę samą skrajnie dużą stawkę',
      (t) async {
    await editor(t);
    for (final id in ['welder', 'ndt-price-RT', 'di-rate', 'kwh']) {
      await enter(t, id, '9000000000000000000000');
      expect(t.widget<FilledButton>(save).onPressed, isNull, reason: id);
      expect(find.text('RAZEM NETTO'), findsNothing, reason: id);
      await enter(t, id, '1,125');
      expect(t.widget<FilledButton>(save).onPressed, isNotNull);
    }
  });

  testWidgets('awaria zapisu moich stawek pozwala ponowić próbę', (t) async {
    await _open(
        t,
        Scaffold(
            body: QuoteCostsTab(
                quote: _quote,
                settings: const QuoteSettings(),
                onChanged: (_) {},
                onSettingsChanged: (_) => fail('błędny zapis'),
                store: _FailedStore())));
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.textContaining('Nie udało się zapisać stawek'), findsOneWidget);
    expect(t.widget<FilledButton>(save).onPressed, isNotNull);
  });
}
