import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/domain/work_offers.dart';
import 'package:cut_list_app/features/work_offers_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/owned_prefs.dart';
import 'package:cut_list_app/services/work_offer_store.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final left = WorkOffer(values: const {
    F.country: 'Holandia',
    F.method: '141 TIG',
    F.rate: '30,50',
    F.hours: '160',
    F.extraHours: '8',
    F.extraRate: '45.75',
    F.days: '20',
    F.allowance: '25',
    F.nights: '19',
    F.lodging: '39',
    F.travel: '195',
    F.other: '50',
  });
  final right = WorkOffer(basis: PayBasis.weld, values: const {
    F.country: 'Belgia',
    F.method: '135 MAG',
    F.hours: '140',
    F.weldRate: '46',
    F.weldCount: '100'
  });
  final pair = OfferPair(left, right, 'EUR', OfferPeriod.month);
  Finder key(String k) => find.byKey(Key(k));
  String? csv;
  Future<void> prepare({Map<String, Object> initial = const {}}) async {
    SharedPreferences.setMockInitialValues(initial);
    await seedGuestAccount();
    csv = null;
  }

  Widget page() => WorkOffersPage(deliver: (contents, current) async {
        expect(current(), true);
        csv = contents;
        return const ShareResult('', ShareResultStatus.dismissed);
      });
  test('pay per line, costs, decimal hours, and per-hour ranking', () {
    final a = left.total!, b = right.total!;
    expect([
      a.base,
      a.overtime,
      a.allowances,
      a.income,
      a.accommodation,
      a.costs,
      a.balance,
      a.hours,
      a.hourly
    ], [
      488000,
      36600,
      50000,
      574600,
      74100,
      98600,
      476000,
      16800,
      2833
    ]);
    expect([b.base, b.costs, b.balance, b.hours, b.hourly],
        [460000, 0, 460000, 14000, 3286]);
    final di = WorkOffer(basis: PayBasis.di, values: const {
      F.diCount: '1,25',
      F.diRate: '1.02',
      F.hours: '0.50',
      F.travel: '2'
    });
    expect(di.total!.balance, -72);
    expect(di.total!.hourly, -144);
    expect(offerMoney(-1, false), '-0,01');
    expect(OfferPair.decode(pair.encode()).encode(), pair.encode());
  });
  test('invalid numbers, orphan charges, empty rates and inactive fields', () {
    for (final x in [
      '1 000',
      '1.999',
      '-1',
      '1,2.3',
      '1e3',
      '1.',
      'NaN',
      '0',
      '1000000'
    ]) {
      expect(WorkOffer(values: {...left.values, F.rate: x}).total, isNull,
          reason: x);
    }
    for (final f in [
      F.extraRate,
      F.extraHours,
      F.lodging,
      F.allowance,
      F.days,
      F.nights,
      F.hours
    ]) {
      expect(WorkOffer(values: {...left.values, f: ''}).total, isNull,
          reason: f.name);
    }
    expect(
        WorkOffer(
            basis: PayBasis.weld,
            values: {...right.values, F.weldCount: '1,25'}).total,
        isNull);
    final offer = WorkOffer(basis: PayBasis.weld, values: {
      ...right.values,
      F.country: ' =CMD();"abc"',
      F.extraHours: '999',
      F.extraRate: '12345'
    });
    expect(offer.total!.income, 460000);
    final p = OfferPair(offer, left, 'PLN', OfferPeriod.week);
    expect(p.encode(), isNot(contains('12345')));
    final data = offerCsv(p, false);
    expect(data, contains("'=CMD();"));
    expect(data, isNot(contains('12345')));
    expect(data, contains('4600,00;4760,00'));
  });
  test(
      'stale editor, stale account and corrupt data cannot overwrite the saved pair',
      () async {
    await prepare();
    final store = OfferStore(await OwnedPrefs.instance()),
        other = OfferStore(await OwnedPrefs.instance());
    await store.load();
    await other.load();
    await store.write(pair);
    await expectLater(other.write(null), throwsA(isA<OfferChanged>()));
    await AccountService.instance.invalidateSession();
    await expectLater(store.write(null), throwsA(isA<AccountException>()));
    await prepare(initial: {OfferStore.key: '{bad'});
    final bad = OfferStore(await OwnedPrefs.instance());
    await expectLater(bad.load(), throwsFormatException);
    await expectLater(bad.write(pair), throwsFormatException);
    expect((await SharedPreferences.getInstance()).getString(OfferStore.key),
        '{bad');
    await bad.write(null);
    expect(await bad.load(), isNull);
  });
  Future<void> show(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: page())));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.pumpAndSettle();
    await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> fill(
      WidgetTester t, int index, Iterable<F> fields, WorkOffer o) async {
    for (final f in fields) {
      final finder = key('offer-$index-${f.name}');
      await t.ensureVisible(finder);
      await t.enterText(finder, o[f]);
      await t.pumpAndSettle();
    }
  }

  testWidgets(
      'manual comparison, export, cancel, save, reopen, clear and confirm',
      (t) async {
    await prepare();
    await show(t);
    await tap(t, key('offer-next'));
    expect(find.text('Wpisz wartość większą od zera.'), findsNWidgets(2));
    await fill(t, 0, left.core, left);
    await tap(t, find.byType(ExpansionTile));
    await fill(t, 0, WorkOffer.extras, left);
    await tap(t, key('offer-next'));
    await tap(t, key('basis-1-weld'));
    await fill(t, 1, right.core, right);
    await tap(t, key('offer-next'));
    expect(find.textContaining('+160,00 EUR'), findsOneWidget);
    expect(find.textContaining('+4,53 EUR'), findsOneWidget);
    await tap(t, key('offer-export'));
    expect(csv, offerCsv(pair, false));
    expect(find.text('Anulowano udostępnianie.'), findsOneWidget);
    await tap(t, key('offer-save'));
    await show(t);
    expect(find.textContaining('+160,00 EUR'), findsOneWidget);
    await tap(t, key('offer-tab-0'));
    expect(find.text('Holandia'), findsOneWidget);
    expect(find.text('30,50'), findsOneWidget);
    await tap(t, key('offer-clear'));
    await tap(t, key('offer-keep'));
    await show(t);
    expect(find.textContaining('+160,00 EUR'), findsOneWidget);
    await tap(t, key('offer-clear'));
    await tap(t, key('offer-delete'));
    await show(t);
    expect(find.text('Holandia'), findsNothing);
    expect((await SharedPreferences.getInstance()).containsKey(OfferStore.key),
        false);
  });
  testWidgets('a different account cannot see an open comparison', (t) async {
    await prepare(initial: {OfferStore.key: pair.encode()});
    await show(t);
    expect(find.textContaining('A   Holandia'), findsOneWidget);
    await AccountService.instance.invalidateSession();
    await t.pumpAndSettle();
    await seedSignedInAccount();
    await show(t);
    expect(find.textContaining('A   Holandia'), findsNothing);
    expect(
        t.widget<TextField>(key('offer-0-country')).controller!.text, isEmpty);
    expect(find.textContaining('Belgia'), findsNothing);
  });
  test('large DI balances and profile erasure are isolated', () async {
    final top = WorkOffer(basis: PayBasis.di, values: const {
      F.diRate: '999999.99',
      F.diCount: '100000',
      F.hours: '0.01'
    });
    expect(top.total!.balance, 9999999900000);
    expect(top.total!.hourly, 999999990000000);
    expect(
        WorkOffer(
            basis: PayBasis.di,
            values: {...top.values, F.diCount: '100000.01'}).total,
        isNull);
    await prepare(initial: {OfferStore.key: pair.encode()});
    final guest = await OwnedPrefs.instance();
    await seedSignedInAccount();
    final own = await OwnedPrefs.instance();
    final current = OfferStore(own);
    await current.write(pair);
    await expectLater(
        OfferStore.clear(guest.owner), throwsA(isA<AccountException>()));
    expect((await current.load())?.encode(), pair.encode());
    await OfferStore.clear(own.owner);
    expect(await current.load(), isNull);
    expect(guest.getString(OfferStore.key), pair.encode());
  });

  testWidgets(
      'separate hours by pay scheme, change currency deliberately and persist DI',
      (t) async {
    await prepare(initial: {OfferStore.key: pair.encode()});
    await show(t);
    await tap(t, key('offer-tab-0'));
    Future<void> change() async {
      await tap(t, key('offer-currency'));
      await t.tap(find.text('PLN').last);
      await t.pumpAndSettle();
    }

    await change();
    await t.tap(key('offer-currency-cancel'));
    await t.pumpAndSettle();
    expect(
        t.widget<DropdownButton<String>>(key('offer-currency')).value, 'EUR');
    await change();
    await t.tap(key('offer-currency-confirm'));
    await t.pumpAndSettle();
    expect(
        t.widget<DropdownButton<String>>(key('offer-currency')).value, 'PLN');
    await tap(t, key('basis-0-di'));
    final di = WorkOffer(
        basis: PayBasis.di,
        values: const {F.diRate: '35,00', F.diCount: '160,5', F.hours: '140'});
    await fill(t, 0, [F.hours, F.diCount, F.diRate], di);
    await tap(t, key('basis-0-hourly'));
    expect(t.widget<TextField>(key('offer-0-hours')).controller!.text, '160');
    await tap(t, key('basis-0-di'));
    expect(t.widget<TextField>(key('offer-0-hours')).controller!.text, '140');
    await tap(t, key('offer-tab-2'));
    expect(find.textContaining('+531,50 PLN'), findsOneWidget);
    await tap(t, key('offer-save'));
    await tap(t, key('offer-tab-0'));
    await tap(t, key('basis-0-hourly'));
    expect(t.widget<TextField>(key('offer-0-rate')).controller!.text, isEmpty);
    await show(t);
    expect(find.textContaining('+531,50 PLN'), findsOneWidget);
    await tap(t, key('offer-tab-0'));
    expect(find.text('160,5'), findsOneWidget);
  });

  testWidgets(
      'back protects partial input, discard preserves disk, save-and-close persists',
      (t) async {
    await prepare(initial: {OfferStore.key: pair.encode()});
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => page())),
                        child: const Text('open')))))));
    await t.pumpAndSettle();
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
    }

    Future<void> open() async {
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await tap(t, key('offer-tab-0'));
    }

    await open();
    await t.enterText(key('offer-0-hours'), '');
    await t.pumpAndSettle();
    await back();
    expect(key('offer-save-exit'), findsNothing);
    await t.tap(key('offer-stay'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(key('offer-0-hours')).controller!.text, isEmpty);
    await back();
    await t.tap(key('offer-discard'));
    await t.pumpAndSettle();
    await open();
    expect(find.text('160'), findsOneWidget);
    await t.enterText(key('offer-0-hours'), '170');
    await t.pumpAndSettle();
    await back();
    await t.tap(key('offer-save-exit'));
    await t.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    await open();
    expect(find.text('170'), findsOneWidget);
  });
}
