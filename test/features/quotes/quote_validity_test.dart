import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_validity.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/features/quotes/quote_settings_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_export.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _quote = WeldQuote(
    id: 'validity',
    title: 'DN100',
    extras: [
      QuoteExtra(
          id: 'e', description: 'TIG', quantity: 2, unit: 'h', unitPrice: 70),
    ],
    createdAt: 1,
    updatedAt: 1);

class _Template extends QuoteSettingsStore {
  final saved = <QuoteSettings>[];

  @override
  Future<void> save(QuoteSettings settings) async => saved.add(settings);
}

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

  test('kalendarz ważności zachowuje datę przy zmianie czasu i roku', () {
    for (final (start, days, end) in [
      (DateTime(2026, 3, 28, 23, 55), 1, '2026-03-29'),
      (DateTime(2026, 10, 25), 1, '2026-10-26'),
      (DateTime(2028, 2, 28), 1, '2028-02-29'),
      (DateTime(2026, 12, 31), 1, '2027-01-01'),
      (DateTime(2026, 12, 15), 30, '2027-01-14'),
    ]) {
      expect(quoteDate(quoteExpiryDate(start, days)!), end);
      final quote = _quote.copyWith(validityDays: days);
      for (final en in [false, true]) {
        final text = buildQuoteShareText(
            quote: quote,
            result: computeQuote(quote),
            settings: const QuoteSettings(),
            en: en,
            generatedAt: start);
        expect(text, contains(end));
        if (days == 1) expect(text, contains(en ? '(1 day)' : '(1 dzień)'));
      }
    }
    expect(
        quoteExpiryDate(DateTime(9999, 12, 30), 1), DateTime.utc(9999, 12, 31));
    expect(quoteExpiryDate(DateTime(9999, 12, 30), 2), isNull);
    expect(quoteExpiryDate(DateTime(2026, 12, 15), 999999999999999999), isNull);
  });

  test('niepoprawny zapis nie zastępuje ważności w szablonie', () async {
    const store = QuoteSettingsStore();
    await store.save(const QuoteSettings(validityDays: 14));
    await expectLater(store.save(const QuoteSettings(validityDays: 0)),
        throwsFormatException);
    expect((await store.load()).validityDays, 14);
  });

  testWidgets('nie można zapisać poprzedniej stawki przy błędzie szablonu',
      (t) async {
    final store = _Template();
    await _open(
        t, QuoteSettingsPage(settings: const QuoteSettings(), store: store));
    final save = find.byKey(const ValueKey('settings-save'));
    final labour = find.byKey(const ValueKey('set-welder-0'));
    final overhead = find.byKey(const ValueKey('set-overhead-0'));
    await t.enterText(labour, '');
    await t.pump();
    await t.enterText(overhead, '301');
    await t.pump();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(store.saved, isEmpty);
    await t.enterText(overhead, '17.5');
    await t.pump();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(store.saved, isEmpty);
    await t.enterText(labour, '97,125');
    await t.pump();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(store.saved.single.baseRates.welderRate, 97.125);
    expect(store.saved.single.baseRates.overheadPct, 17.5);
  });

  for (final input in ['', '0', '999999999999999999']) {
    testWidgets('błędna ważność „$input” nie pozwala wysłać starej oferty',
        (t) async {
      await _open(
          t,
          const QuoteEditPage(
              quote: _quote, settings: QuoteSettings(), initialTab: 0));
      final field = find.widgetWithText(TextField, 'Ważna (dni)');
      await t.enterText(field, input);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('quote-total-bar')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('share-text')), findsNothing);
      expect(find.byKey(const ValueKey('pdf-client')), findsNothing);
      await t.tap(find.text('Popraw ważność'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, input);
    });

    testWidgets('błędna ważność „$input” blokuje zapis szablonu', (t) async {
      final store = _Template();
      await _open(
          t, QuoteSettingsPage(settings: const QuoteSettings(), store: store));
      final field = find.byKey(const ValueKey('set-validity'));
      await t.enterText(field, input);
      await t.pump();
      final save = find.byKey(const ValueKey('settings-save'));
      await t.tap(save);
      await t.pumpAndSettle();
      expect(store.saved, isEmpty);
      expect(field, findsOneWidget);
      await t.enterText(field, '14');
      await t.pump();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(store.saved.single.validityDays, 14);
      expect(find.text('Open'), findsOneWidget);
    });
  }

  testWidgets(
      'nieprawidłowa ważność w starszym szkicu blokuje eksport od otwarcia',
      (t) async {
    await _open(
        t,
        QuoteEditPage(
            quote: _quote.copyWith(validityDays: 0),
            settings: const QuoteSettings(),
            initialTab: 3));
    expect(find.byKey(const ValueKey('share-text')), findsNothing);
    expect(find.text('Popraw ważność'), findsOneWidget);
  });

  test('treść oferty odrzuca błędny termin zamiast wpisywać 0 dni', () {
    final q = _quote.copyWith(validityDays: 0);
    expect(
        () => buildQuoteShareText(
            quote: q,
            result: computeQuote(q),
            settings: const QuoteSettings(),
            en: false),
        throwsFormatException);
  });
}
