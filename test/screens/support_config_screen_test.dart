// Ekran „Konfiguracja podpór”: wynik = tabela MSS SP-58 Tab. 4 / B31.1
// Tab. 121.5 bez ukrytej obniżki; zapas własny tylko jawnie włączony.
//   DN50 ciecz 3000 mm (10 ft); zapas 10 %: 3000 × 0,9 = 2700.
//   DN50 gaz 4000 mm (13 ft).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/support_config_screen.dart';

Widget _app() => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: SupportConfigScreen()),
    );

void main() {
  testWidgets('DN50 ciecz 3000 mm, bez izolacyjnego −12 %', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('3000'), findsOneWidget);
    expect(find.textContaining('Izolacja ≥ 50'), findsNothing);
    expect(find.textContaining('SP-58'), findsOneWidget);
  });

  testWidgets('zapas własny −10 % jawnie włączony → 2700', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Własny zapas'));
    await tester.pumpAndSettle();
    expect(find.text('2700'), findsOneWidget);
  });

  testWidgets('gaz / para DN50 → 4000', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gaz / para'));
    await tester.pumpAndSettle();
    expect(find.text('4000'), findsOneWidget);
  });
  Finder key(String id) => find.byKey(ValueKey('support-$id'));
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> length(WidgetTester t, String input) async {
    await t.enterText(key('length'), input);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
  }

  testWidgets(
      'nieprawidłowa długość usuwa wynik i możliwość kopiowania starej listy',
      (t) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();
    for (final input in ['500,0004', '3,0001', '-3', '0', '12xx', '9' * 306]) {
      await length(t, '6,001');
      expect(find.text('4'), findsOneWidget);
      await length(t, input);
      expect(key('open'), findsNothing);
      expect(key('copy'), findsNothing);
      expect(find.text('4'), findsNothing);
      expect(t.takeException(), isNull);
    }
    await tap(t, key('clear'));
    expect(find.text('3000'), findsOneWidget);
    expect(key('open'), findsNothing);
  });
  testWidgets('DN z tabeli, zapas i długość zostają także po powrocie z zasad',
      (t) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();
    await length(t, '12 501 mm');
    await tap(t, find.textContaining('Własny zapas'));
    await tap(t, find.text('Zasady'));
    await tap(t, find.text('Tabela MSS'));
    await t.scrollUntilVisible(key('table-80-gas'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await t.pumpAndSettle();
    await tap(t, key('table-80-gas'));
    expect(key('dn-80'), findsOneWidget);
    expect(find.text('4140'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('12 501 mm'), findsOneWidget);
    await tap(t, key('water'));
    expect(find.text('3330'), findsOneWidget);
    await tap(t, key('open'));
    expect(find.textContaining('12,501 m'), findsOneWidget);
    expect(t.widget<Text>(key('position-2')).data, '6251 mm');
    await t.pageBack();
    await t.pumpAndSettle();
    expect(key('dn-80'), findsOneWidget);
  });
  testWidgets(
      'raport zawiera każdą pozycję i ograniczenia, obsługuje odmowę schowka',
      (t) async {
    final copied = <String>[];
    bool reject = false;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (reject) throw PlatformException(code: 'clipboard-denied');
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(_app());
    await t.pumpAndSettle();
    await length(t, '6,001');
    await tap(t, key('copy'));
    expect(copied.single, contains('DN50 · Woda · 6001 mm'));
    expect(
        copied.single,
        contains(
            '1 | 0 | —\n2 | 2000 | 2000\n3 | 4001 | 2001\n4 | 6001 | 2000'));
    expect(copied.single, contains('obciążeń skupionych'));
    await t.pumpAndSettle(const Duration(seconds: 3));
    await tap(t, key('open'));
    await tap(t, key('plan-copy'));
    expect(copied.last, copied.first);
    await t.pumpAndSettle(const Duration(seconds: 3));
    reject = true;
    await tap(t, key('plan-copy'));
    expect(find.textContaining('Schowek jest niedostępny'), findsOneWidget);
    expect(copied.length, 2);
  });
  testWidgets('pół kilometra linii przy DN50, kontrola ostatniej podpory',
      (t) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();
    await length(t, '500');
    expect(find.text('168'), findsOneWidget);
    await tap(t, key('open'));
    final scroll = t.state<ScrollableState>(find
        .descendant(of: key('plan-list'), matching: find.byType(Scrollable))
        .first);
    for (var i = 0; i < 5 && key('position-167').evaluate().isEmpty; i++) {
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
    }
    expect(t.widget<Text>(key('position-167')).data, '500000 mm');
    expect(t.takeException(), isNull);
  });
}
