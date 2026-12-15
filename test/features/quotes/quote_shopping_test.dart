import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_process.dart';
import 'package:cut_list_app/domain/quotes/quote_shopping.dart';
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_summary_tab.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const order = WeldQuote(
    id: 'test',
    title: 'DN150',
    number: 'Q/1',
    rates: QuoteRates(
        packKg: {QuoteProcess.tig: 0.125},
        stockReservePct: 20,
        cylinderM3: 1.125),
    joints: [
      QuoteJoint(
          id: 'j',
          kind: JointKind.pipeButt,
          odMm: 168.3,
          wallMm: 7.11,
          count: 40)
    ],
    createdAt: 0,
    updatedAt: 0);

void main() {
  final result = computeQuote(order);
  final tig = result.byProcess[QuoteProcess.tig]!.fillerKg;
  final argon = result.shieldGasM3(QuoteGasKind.argon);
  final list = shoppingList(result, order.rates);

  test('PL i EN zachowują dokładny rozmiar opakowania i butli', () {
    for (final en in [false, true]) {
      final text = buildShoppingText(quote: order, items: list, en: en);
      expect(text, contains(en ? '0.125 kg' : '0,125 kg'));
      expect(text, contains(en ? '1.125 m³' : '1,125 m³'));
      expect(text, contains(en ? 'with reserve' : 'z zapasem'));
      if (en) expect(text, isNot(matches(RegExp(r'\d,\d'))));
    }
  });

  test('błędna pojemność butli nie zmienia się po cichu na 10 m³', () {
    for (final capacity in [0.0, -1.0, double.nan, double.infinity]) {
      final rates = order.rates.copyWith(cylinderM3: capacity);
      final items = shoppingList(result, rates);
      expect(items.singleWhere((i) => i.kind == ShoppingKind.argon).packs, 0);
      expect(() => buildShoppingText(quote: order, items: items, en: false),
          throwsStateError);
    }
  });

  test('prawdziwy niedobór wciąż oznacza dodatkową paczkę lub butlę', () {
    for (final (factor, count) in [
      (1.0, 1),
      (1 + 2e-16, 1),
      (1 + 1e-10, 2),
      (1e-10, 1)
    ]) {
      final rates = order.rates.copyWith(
          stockReservePct: 0,
          packKg: {QuoteProcess.tig: tig / factor},
          cylinderM3: argon / factor);
      final items = shoppingList(result, rates);
      expect(
          items.firstWhere((i) => i.process == QuoteProcess.tig).packs, count,
          reason: 'TIG $factor');
      expect(items.firstWhere((i) => i.kind == ShoppingKind.argon).packs, count,
          reason: 'Ar $factor');
    }
  });

  test(
      'skrajny rozmiar opakowania nie zawiesza wyniku i nie tworzy błędnego zamówienia',
      () {
    final items = shoppingList(
        result, order.rates.copyWith(packKg: {QuoteProcess.tig: 1e-320}));
    expect(() => buildShoppingText(quote: order, items: items, en: true),
        throwsStateError);
  });

  Finder k(String id) => find.byKey(ValueKey(id));
  Future<void> open(WidgetTester t,
      {bool failSave = false, ValueChanged<WeldQuote>? onChanged}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(375, 780);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Scaffold(
                body: QuoteSummaryTab(
                    quote: order,
                    result: result,
                    settings: const QuoteSettings(),
                    beforeExport: () async {
                      if (failSave) throw StateError('save');
                    },
                    onChanged: onChanged ?? (_) {})))));
    await t.pumpAndSettle();
  }

  Future<void> scroll(WidgetTester t, String target) async {
    await t.scrollUntilVisible(k(target), 250,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
  }

  testWidgets('otwarcie i zapis bez zmian zachowują paczkę 125 g', (t) async {
    WeldQuote? saved;
    await open(t, onChanged: (q) => saved = q);
    await scroll(t, 'shop-filler-TIG');
    await t.tap(k('shop-filler-TIG'));
    await t.pumpAndSettle();
    expect(find.text('0,125'), findsOneWidget);
    await t.tap(find.text('Zapisz'));
    await t.pumpAndSettle();
    expect(saved!.rates.packKgOf(QuoteProcess.tig), 0.125);
  });
  testWidgets('błędna masa wyjaśnia blokadę zapisu, korekta ją usuwa',
      (t) async {
    await open(t);
    await scroll(t, 'shop-filler-TIG');
    await t.tap(k('shop-filler-TIG'));
    await t.pumpAndSettle();
    for (final raw in ['', '0', '0,00000000000000000001']) {
      await t.enterText(k('pack-size'), raw);
      await t.pumpAndSettle();
      expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Zapisz'))
              .onPressed,
          isNull);
      expect(find.textContaining('Wpisz'), findsOneWidget);
    }
    await t.enterText(k('pack-size'), '0,125');
    await t.pumpAndSettle();
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Zapisz'))
            .onPressed,
        isNotNull);
  });
  for (final fail in [true, false]) {
    testWidgets('kopiowanie po potwierdzonym zapisie. Awaria zapisu $fail',
        (t) async {
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await open(t, failSave: fail);
      await scroll(t, 'copy-shopping');
      await t.tap(k('copy-shopping'));
      await t.pumpAndSettle();
      if (fail) {
        expect(copied, isNull);
        expect(find.textContaining('Nie potwierdzono zapisu'), findsOneWidget);
      } else {
        expect(copied, buildShoppingText(quote: order, items: list, en: false));
        expect(find.textContaining('Skopiowano listę'), findsOneWidget);
      }
    });
  }

  test('wykaz ostrzega o pominiętych spoinach i zachowuje ułamkowy zapas', () {
    final q = order.copyWith(joints: [
      ...order.joints,
      const QuoteJoint(id: 'bad', kind: JointKind.pipeButt, odMm: 0, wallMm: 4)
    ], rates: order.rates.copyWith(stockReservePct: 12.5));
    final items = shoppingList(computeQuote(q), q.rates);
    for (final en in [false, true]) {
      final text = buildShoppingText(quote: q, items: items, en: en);
      expect(
          text,
          contains(
              en ? 'Invalid items omitted: 1' : 'Pominięte błędne pozycje: 1'));
      expect(text, contains(en ? '12.5%' : '12,5%'));
    }
  });
}
