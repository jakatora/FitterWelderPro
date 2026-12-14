// Ekrany „Grubości ścianek / Sch” i „Wymiary kolan”:
//  • wyszukiwanie `2"` / `2 cale` (podpowiedź w polu tak radzi, przed
//    poprawką: pusta lista / „Brak wyników”);
//  • przy SS kolumny ASME B36.19M: DN300 40S = 9,53 (B36.10M Sch 40 = 10,31),
//    80S = 12,70 (Sch 80 = 17,48) — projectmaterials.com, Wikipedia NPS;
//  • ID = OD − 2t: DN50 Sch 40 → 60,3 − 7,82 = 52,48.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cut_list_app/screens/dn_mm_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/elbow_takeout_screen.dart';
import 'package:cut_list_app/screens/pipe_schedule_screen.dart';

Widget _app(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: child),
    );

Future<void> _big(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final screen in [
    const ElbowTakeoutScreen(),
    const PipeScheduleScreen()
  ]) {
    testWidgets('OD metryczne ASME w ${screen.runtimeType}', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(screen));
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      for (final (q, dn) in [
        ('Ø73', 65),
        ('Ø323,8', 300),
        ('Ø457', 450),
        ('Ø610', 600)
      ]) {
        await tester.enterText(input, q);
        await tester.pumpAndSettle();
        expect(find.text('DN$dn'), findsOneWidget, reason: q);
      }
      await tester.enterText(input, 'Ø323,9');
      await tester.pumpAndSettle();
      expect(find.text('DN300'), findsNothing);
    });
  }

  testWidgets(
      'DN300 pokazuje wybór serii i nie zaokrągla pomiaru do jednej z nich',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const DnMmScreen()));
    await tester.tap(find.text('OD'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '323,85');
    await tester.pumpAndSettle();
    expect(find.textContaining('Sprawdź serię'), findsOneWidget);
    expect(find.text('Ø323,8 mm'), findsOneWidget);
    expect(find.text('Ø323,9 mm'), findsOneWidget);
    await tester.tap(find.text('Ø323,9 mm'));
    await tester.pumpAndSettle();
    expect(find.text('457 mm'), findsOneWidget);
    expect(find.textContaining('EN 10253-2'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '609,6');
    await tester.pumpAndSettle();
    expect(find.textContaining('Poza zakresem'), findsOneWidget);
    expect(find.text('Ø610 mm'), findsOneWidget);
    await tester.tap(find.text('Ø610 mm'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Pomiar OD ≈ 609,60 mm'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '609,4');
    await tester.pumpAndSettle();
    expect(find.text('Ø610 mm'), findsNothing);
  });

  group('Sch', () {
    testWidgets(
        'wiersz DN ma nazwę dla czytnika, miejsce na dotyk i otwiera szczegóły',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(_app(const PipeScheduleScreen()));
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await tester.tap(find.bySemanticsLabel(RegExp('Wymiary rury DN 15')));
        await tester.pumpAndSettle();
        expect(find.textContaining('DN 15 · NPS'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    });
    testWidgets('2" znajduje DN50', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const PipeScheduleScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '2"');
      await tester.pumpAndSettle();
      expect(find.text('DN50'), findsOneWidget);
      expect(find.textContaining('Brak wyników'), findsNothing);
      await tester.enterText(find.byType(TextField), '2 cale');
      await tester.pumpAndSettle();
      expect(find.text('DN50'), findsOneWidget);
      expect(find.text('DN15'), findsNothing);
    });

    testWidgets('SS pokazuje B36.19M: DN300 40S 9.53, 80S 12.70, bez 10.31',
        (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const PipeScheduleScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SS — B36.19M'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'DN300');
      await tester.pumpAndSettle();
      for (final h in ['5S', '10S', '40S', '80S']) {
        expect(find.text(h), findsOneWidget, reason: h);
      }
      expect(find.text('9.53'), findsOneWidget);
      expect(find.text('12.70'), findsOneWidget);
      expect(find.text('10.31'), findsNothing);
      expect(find.text('17.48'), findsNothing);
    });

    testWidgets('CS pokazuje B36.10M: DN300 Sch 40 = 10.31', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const PipeScheduleScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'DN300');
      await tester.pumpAndSettle();
      expect(find.text('10.31'), findsOneWidget);
      expect(find.text('40S'), findsNothing);
    });

    testWidgets('ID: DN50 Sch 40 → 52.48', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const PipeScheduleScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ID mm'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '2"');
      await tester.pumpAndSettle();
      // STD i Sch 40 to ta sama ścianka 3,91 → dwa razy 52.48.
      expect(find.text('52.48'), findsNWidgets(2));
      expect(find.textContaining('ID = OD − 2t'), findsOneWidget);
    });
  });

  group('Wymiary kolan', () {
    testWidgets(
        'wyszukiwanie i odczyt na telefonie poziomo z otwartą klawiaturą',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(780, 360);
      tester.view.viewInsets = const FakeViewPadding(bottom: 165);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(const ElbowTakeoutScreen()));
      final field = find.byType(TextField);
      await tester.enterText(field, 'DN50');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(find.text('76'), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 250));
      await tester.pumpAndSettle();
      await tester.enterText(field, '7"');
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Brak wyników'), findsOneWidget);
    });

    testWidgets('2" → DN50 (LR 76)', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const ElbowTakeoutScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '2"');
      await tester.pumpAndSettle();
      expect(find.text('DN50'), findsOneWidget);
      expect(find.text('NPS 2"'), findsOneWidget);
      expect(find.text('76'), findsOneWidget);
    });

    testWidgets('1 1/2" → DN40; brak wyników ma komunikat', (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(const ElbowTakeoutScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '1 1/2"');
      await tester.pumpAndSettle();
      expect(find.text('57'), findsOneWidget); // LR90 DN40
      await tester.enterText(find.byType(TextField), '7"');
      await tester.pumpAndSettle();
      expect(find.textContaining('Brak wyników'), findsOneWidget);
    });
  });

  for (final screen in [
    const ElbowTakeoutScreen(),
    const PipeScheduleScreen()
  ]) {
    testWidgets(
        'NPS, OD i dokładny DN bez pomylenia rzędów ${screen.runtimeType}',
        (tester) async {
      await _big(tester);
      await tester.pumpWidget(_app(screen));
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      for (final q in [
        'DN50',
        'NPS 2',
        '60,30',
        'OD 60.3 mm',
        'Ø60,3',
        '⌀ 60,3 mm'
      ]) {
        await tester.enterText(input, q);
        await tester.pumpAndSettle();
        expect(find.byWidgetPredicate((w) => w is Text && w.data == 'DN50'),
            findsOneWidget,
            reason: q);
        expect(find.text('DN500'), findsNothing, reason: q);
      }
      await tester.enterText(input, '1/2');
      await tester.pumpAndSettle();
      expect(find.text('DN15'), findsOneWidget);
      expect(find.text('DN40'), findsNothing);
      await tester.enterText(input, 'Ø60,31');
      await tester.pumpAndSettle();
      expect(find.text('DN50'), findsNothing);
      expect(find.textContaining('Brak wyników'), findsOneWidget);
    });
  }

  testWidgets('kolano 2 cale ma w szczegółach wymiary 3D i kopię z jednostkami',
      (tester) async {
    await _big(tester);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_app(const ElbowTakeoutScreen()));
    await tester.enterText(find.byType(TextField), '2"');
    await tester.pumpAndSettle();
    await tester.tap(find.text('DN50'));
    await tester.pumpAndSettle();
    expect(find.text('152 mm'), findsOneWidget);
    expect(find.text('63 mm'), findsOneWidget);
    await tester.tap(find.text('Kopiuj zestawienie'));
    await tester.pumpAndSettle();
    expect(copied, contains('DN 50'));
    expect(copied, contains('3D · 90°: 152 mm'));
    expect(copied, contains('3D · 45°: 63 mm'));
  });

  testWidgets('wąski ekran pokazuje serię i OD, a promień nie jest średnicą',
      (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const DnMmScreen()));
    final field = find.byType(TextField);
    await tester.enterText(field, 'Ø114,3');
    await tester.pumpAndSettle();
    expect(find.textContaining('114,3 mm'), findsOneWidget);
    expect(find.textContaining('ASME / EN s.1'), findsOneWidget);
    expect(find.textContaining('DN80'), findsNothing);
    expect(find.textContaining('DN100'), findsOneWidget);
    await tester.tap(find.textContaining('DN100'));
    await tester.pumpAndSettle();
    expect(find.text('114,3 mm'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await tester.enterText(field, '1/2');
    await tester.pumpAndSettle();
    expect(find.textContaining('DN15'), findsOneWidget);
    expect(find.textContaining('DN40'), findsNothing);
  });

  testWidgets('masa DN50 Sch 40 i 40S, odtworzenie wyboru, powrót do ID',
      (tester) async {
    await _big(tester);
    await tester.pumpWidget(_app(const PipeScheduleScreen()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'NPS 2');
    await tester.tap(find.text('kg/m'));
    await tester.pumpAndSettle();
    expect(find.text('5.4'), findsNWidgets(2));
    await tester.tap(find.text('SS — B36.19M'));
    await tester.pumpAndSettle();
    expect(find.text('5.5'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(const PipeScheduleScreen(initialDn: 50)));
    await tester.pumpAndSettle();
    expect(find.text('5.5'), findsOneWidget);
    expect(find.textContaining('316/316L'), findsOneWidget);
    await tester.tap(find.text('ID mm'));
    await tester.pumpAndSettle();
    expect(find.text('52.48'), findsOneWidget);
    expect(find.text('DN500'), findsNothing);
  });

  testWidgets(
      'R nie jest OD i skopiowany promień serii dodatkowej pozostaje orientacyjny',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(_app(const DnMmScreen()));
    final field = find.byType(TextField);
    await tester.enterText(field, 'R 142,5');
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('pipe-od-108.0'));
    expect(row, findsOneWidget);
    expect(find.textContaining('R ≈ 142.50 mm'), findsOneWidget);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(copied, contains('R ≈ 142.50 mm'));
    expect(copied, contains('EN s.3'));
    await tester.enterText(field, 'Ø142,5');
    await tester.pumpAndSettle();
    expect(row, findsNothing);
  });
}
