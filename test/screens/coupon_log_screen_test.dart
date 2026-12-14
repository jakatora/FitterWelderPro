// Log kuponów próbnych: dało się tylko dodać i usunąć kupon. Teraz:
// edycja istniejącego wpisu (bez dublowania), parametry programu, odczyt O₂
// i poziom przebarwień AWS D18.2, eksport CSV/PDF.

import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/coupon_log_screen.dart';

import '../support/test_database.dart';

Widget _app(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: child),
    );

Future<void> _settle(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpScreen(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(const CouponLogScreen()));
  await _settle(tester);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
    description: 'TextField "$label"');

void main() {
  useTestDatabase();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> clear(WidgetTester tester) => tester.runAsync(() async {
        final db = await AppDatabase.get();
        await db.delete('weld_coupons');
      });

  Future<void> seed(WidgetTester t) async {
    await clear(t);
    await t.runAsync(() async {
      final dao = CouponDao();
      for (final (id, result, welder) in [
        ('M-17', 'OK', 'AB-12'),
        ('M-18', 'NOK', 'AB-12'),
        ('M-19', 'PENDING', 'JK-09'),
      ]) {
        await dao.insert(CouponEntry(
          id: id,
          date: '2026-12-14',
          machine: id,
          programNo: '37',
          welder: welder,
          result: result,
          notes: 'Hala Łódź',
          size: '60.3',
        ));
      }
    });
    await _pumpScreen(t);
  }

  testWidgets('stempel i program można łączyć z wynikiem, OK nie łapie NOK',
      (t) async {
    await seed(t);
    final search = find.byKey(const ValueKey('coupon-search'));
    await t.enterText(search, 'ab12 P37 lodz');
    await t.pumpAndSettle();
    expect(find.textContaining('M-19'), findsNothing);
    expect(find.textContaining('M-18'), findsOneWidget);
    await t.tap(find.byTooltip('Filtr wyniku'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, 'OK'));
    await t.pumpAndSettle();
    expect(find.textContaining('M-17'), findsOneWidget);
    expect(find.textContaining('M-18'), findsNothing);
    await t.enterText(search, 'm19');
    await t.pumpAndSettle();
    await t.tap(find.text('Wyczyść filtry'));
    await t.pumpAndSettle();
    expect(find.textContaining('M-19'), findsOneWidget);
    expect(t.widget<TextField>(search).controller!.text, isEmpty);
  });

  testWidgets('raport z wyszukiwania pomija ukryte i usunięte kupony',
      (t) async {
    await seed(t);
    await t.runAsync(() => CouponDao().softDelete('M-17'));
    await _settle(t);
    await t.tap(find.byTooltip('Więcej'));
    await t.pumpAndSettle();
    await t.tap(find.byType(CheckedPopupMenuItem<String>));
    await _settle(t);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('coupon-search')), 'AB12');
    await t.pumpAndSettle();
    expect(find.textContaining('M-17'), findsOneWidget);
    expect(find.text('Do eksportu: 1'), findsOneWidget);
    final dir = (await t.runAsync(
        () => Directory.systemTemp.createTemp('fwp_coupon_csv_')))!;
    final messenger = t.binding.defaultBinaryMessenger;
    const provider = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    String? csvPath;
    messenger.setMockMethodCallHandler(provider, (call) async => dir.path);
    messenger.setMockMethodCallHandler(share, (call) async {
      csvPath = (call.arguments['paths'] as List).single as String;
      return 'dev.fluttercommunity.plus/share/success';
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(provider, null);
      messenger.setMockMethodCallHandler(share, null);
      await dir.delete(recursive: true);
    });
    await t.tap(find.byTooltip('Eksport CSV (Excel)'));
    for (var i = 0; i < 80 && csvPath == null; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(csvPath, isNotNull);
    final csv = await t.runAsync(() => File(csvPath!).readAsString());
    expect(csv, contains('M-18'));
    expect(csv, isNot(contains('M-17')));
    expect(csv, isNot(contains('M-19')));
  });

  for (final action in [
    'Eksport CSV (Excel)',
    'Eksport PDF',
    'Historia zmian'
  ]) {
    testWidgets('zmiana konta przerywa operację $action', (t) async {
      final prev = AccountService.instance;
      FlutterSecureStorage.setMockInitialValues({});
      final client = MockClient((r) async {
        final id = jsonDecode(r.body)['email'];
        return http.Response(
            jsonEncode({
              'token': 'fixture-$id',
              'account': {'id': id, 'role': 'user'}
            }),
            200);
      });
      final account = AccountService.forTesting(client);
      AccountService.instance = account;
      addTearDown(() {
        AccountService.instance = prev;
        account.dispose();
        client.close();
      });
      await t.runAsync(() => account.signIn('a@example.test', 'fixture'));
      await seed(t);
      final dir = (await t.runAsync(
          () => Directory.systemTemp.createTemp('fwp_coupon_scope_')))!;
      final messenger = t.binding.defaultBinaryMessenger;
      const provider = MethodChannel('plugins.flutter.io/path_provider');
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      final release = Completer<String>();
      var entered = false;
      var sent = 0;
      messenger.setMockMethodCallHandler(provider, (call) async {
        entered = true;
        return release.future;
      });
      messenger.setMockMethodCallHandler(share, (call) async {
        sent++;
        return 'dev.fluttercommunity.plus/share/success';
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(provider, null);
        messenger.setMockMethodCallHandler(share, null);
        await dir.delete(recursive: true);
      });
      if (action == 'Historia zmian') {
        await t.tap(find.byTooltip('Akcje kuponu').first);
        await t.pumpAndSettle();
        await t.tap(find.text(action));
        await _settle(t);
        await t.pumpAndSettle();
        expect(find.text('Historia kuponu'), findsOneWidget);
      } else {
        await t.tap(find.byTooltip(action));
        for (var i = 0; i < 80 && !entered; i++) {
          await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
        expect(entered, isTrue);
      }
      await t.runAsync(() => account.signIn('b@example.test', 'fixture'));
      release.complete(dir.path);
      await _settle(t);
      await t.pumpAndSettle();
      expect(find.text('Historia kuponu'), findsNothing);
      expect(find.textContaining('AB-12'), findsNothing);
      expect(find.text('Brak kuponów'), findsOneWidget);
      // The cancelled PDF job removes its private directory asynchronously.
      for (var i = 0; i < 30; i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)));
        await t.pump();
        if ((await t.runAsync(() => dir.list().toList()))!.isEmpty) break;
      }
      expect(sent, 0);
      expect(await t.runAsync(() => dir.list().toList()), isEmpty);
    });
  }

  testWidgets('dotknięcie kuponu otwiera edycję; zapis zmienia ten sam wpis',
      (tester) async {
    await clear(tester);
    await tester.runAsync(() => CouponDao().insert(const CouponEntry(
          id: 'c1',
          date: '2026-09-20',
          welder: 'JK-12',
          machine: 'M-3',
          size: '2"×1.65',
          result: 'OK',
          notes: '',
        )));
    await _pumpScreen(tester);

    await tester.tap(find.textContaining('M-3'));
    await tester.pumpAndSettle();
    expect(find.text('Edytuj kupon'), findsOneWidget);
    expect(
        tester.widget<TextField>(_field('Maszyna / głowica')).controller!.text,
        'M-3');

    await tester.enterText(_field('Nr programu'), '12');
    await tester.enterText(_field('Odczyt O₂ (ppm)'), '18,5');
    await tester.ensureVisible(find.text('NOK'));
    await tester.tap(find.text('NOK'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('heat-tint-2')));
    await tester.tap(find.byKey(const ValueKey('heat-tint-2')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Zapisz'));
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();

    final all = (await tester.runAsync(() => CouponDao().listAll()))!;
    expect(all, hasLength(1), reason: 'edycja nie może dublować kuponu');
    final c = all.single;
    expect(c.id, 'c1');
    expect(c.result, 'NOK');
    expect(c.programNo, '12');
    expect(c.o2Ppm, 18.5);
    expect(c.heatTint, 2);
  });

  testWidgets('nowy kupon z poziomem przebarwień i O₂', (tester) async {
    await clear(tester);
    await _pumpScreen(tester);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text('Nowy kupon próbny'), findsOneWidget);
    await tester.enterText(_field('Maszyna / głowica'), 'Orbitalna M-7');
    await tester.enterText(_field('Odczyt O₂ (ppm)'), '40');
    await tester.pump();
    // Podpowiedź poziomu z O₂ (AWS D18.2: 50 ppm ≈ próbka 3).
    expect(find.textContaining('Wzorzec nr 3 wykonano przy'), findsOneWidget);
    expect(find.textContaining('porównując jego kolor ze wzorcem'),
        findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('heat-tint-3')));
    await tester.tap(find.byKey(const ValueKey('heat-tint-3')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Zapisz'));
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();

    final c = (await tester.runAsync(() => CouponDao().listAll()))!.single;
    expect(c.machine, 'Orbitalna M-7');
    expect(c.o2Ppm, 40);
    expect(c.heatTint, 3);
    expect(find.textContaining('Orbitalna M-7'), findsOneWidget);
  });

  testWidgets('eksport CSV i PDF są na pasku', (tester) async {
    await clear(tester);
    await _pumpScreen(tester);
    expect(find.byTooltip('Eksport CSV (Excel)'), findsOneWidget);
    expect(find.byTooltip('Eksport PDF'), findsOneWidget);
  });
}
