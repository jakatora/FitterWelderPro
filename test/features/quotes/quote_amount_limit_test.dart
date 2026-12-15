import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_rounding.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/features/quotes/quote_list_page.dart';
import 'package:cut_list_app/features/quotes/quote_summary_tab.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_database.dart';

const _q = WeldQuote(
    id: 'qa',
    title: 'DN150',
    createdAt: 1,
    updatedAt: 1,
    extras: [
      QuoteExtra(id: 'e', description: 'Dojazd', quantity: 100, unitPrice: 1e16)
    ]);

class _Fake extends WeldQuoteDao {
  final List<WeldQuote> quotes;
  _Fake(this.quotes);
  @override
  Future<List<WeldQuote>> listAll(
          {bool includeDeleted = false, bool onlyDeleted = false}) async =>
      quotes;
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final mode in QuoteRounding.values) {
    test('iloczyn poza zakresem nie tworzy ujemnej ceny · $mode', () {
      expect(() => computeQuote(_q.copyWith(rounding: mode)),
          throwsA(isA<QuoteAmountOverflow>()));
    });
    test('suma poprawnych pozycji i VAT również muszą się zmieścić · $mode',
        () {
      final q = _q.copyWith(
          rounding: mode,
          rates: const QuoteRates(overheadPct: 0, marginPct: 0));
      for (final markup in [true, false]) {
        QuoteExtra item(double price) => QuoteExtra(
            id: 'e', quantity: 1, unitPrice: price, withMarkup: markup);
        expect(computeQuote(q.copyWith(extras: [item(5e16)])).grossGrosze,
            6150000000000000000);
        expect(() => computeQuote(q.copyWith(extras: [item(5e16), item(5e16)])),
            throwsA(isA<QuoteAmountOverflow>()));
        expect(() => computeQuote(q.copyWith(extras: [item(8e16)])),
            throwsA(isA<QuoteAmountOverflow>()));
      }
    });
  }
  test('SQLite zachowuje ostatnią prawidłową wersję po błędnej zmianie',
      () async {
    final dao = WeldQuoteDao();
    await dao.save(
        _q.copyWith(extras: [_q.extras.first.copyWith(unitPrice: 8.042)]));
    await expectLater(dao.save(_q), throwsA(isA<QuoteAmountOverflow>()));
    final saved = await dao.byId(_q.id);
    expect(computeQuote(saved!).grossGrosze, 125129);
  });

  Future<void> open(WidgetTester t, Widget page) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(720, 1600);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: page)));
    await t.pumpAndSettle();
  }

  Finder k(String id) => find.byKey(ValueKey(id));
  testWidgets('stara błędna wycena nie blokuje poprawnych, można ją poprawić',
      (t) async {
    final good = _q.copyWith(id: 'x', title: 'DN50', extras: []);
    await open(t, QuoteListPage(dao: _Fake([_q, good])));
    expect(find.text('DN50'), findsOneWidget);
    expect(find.textContaining('Sprawdź kwotę'), findsOneWidget);
    await t.tap(find.text('DN150'));
    await t.pumpAndSettle();
    expect(find.byType(QuoteSummaryTab), findsNothing);
    expect(find.text('Sprawdź pozycje'), findsOneWidget);
    await t.tap(find.text('Sprawdź pozycje'));
    await t.pumpAndSettle();
    await t.tap(k('extra-e'));
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(k('extra-save')).onPressed, isNull);
    await t.enterText(k('extra-price'), '700000000000000');
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(k('extra-save')).onPressed, isNull);
    await t.enterText(k('extra-price'), '8,042');
    await t.pumpAndSettle();
    await t.tap(k('extra-save'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    for (var i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.tap(k('quote-total-bar'));
    await t.pumpAndSettle();
    expect(
        t
            .widget<QuoteSummaryTab>(find.byType(QuoteSummaryTab))
            .result
            .grossGrosze,
        125129);
  });
  testWidgets('dwie wysokie zaakceptowane oferty nie zawijają sumy netto',
      (t) async {
    final high = _q.copyWith(
        status: QuoteStatus.accepted,
        extras: [const QuoteExtra(id: 'q', unitPrice: 4e16)]);
    await open(
        t, QuoteListPage(dao: _Fake([high, high.copyWith(id: 'other')])));
    final summary =
        t.widget<Text>(k('quote-subtotal')).data!.replaceAll(RegExp(r'\s'), '');
    expect(summary, contains('101200000000000000,00'));
  });
  testWidgets('pozycja odrzuca zbyt duży iloczyn i nadmierną kwotę z narzutem',
      (t) async {
    await open(
        t,
        QuoteEditPage(
            quote: _q.copyWith(extras: []), settings: const QuoteSettings()));
    await t.tap(k('add-extra'));
    await t.pumpAndSettle();
    await t.enterText(k('extra-desc'), 'Dojazd');
    await t.enterText(k('extra-qty'), '100');
    for (final price in ['10000000000000000', '700000000000000']) {
      await t.enterText(k('extra-price'), price);
      await t.pumpAndSettle();
      expect(t.widget<FilledButton>(k('extra-save')).onPressed, isNull);
    }
    await t.enterText(k('extra-price'), '8,042');
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(k('extra-save')).onPressed, isNotNull);
  });
}
