// Kalkulatory spawacza (4 zakładki: gaz, formowanie, timer, ciśnienie) —
// poprawki z audytu 2026-09.
//
// Zakładki „Heat Input" i „Temperatura" dublowały ekran „Heat input i CE"
// i zostały usunięte; ich testy (Seferian 129/145/167 °C, 316L bez CEV,
// k/η z procesu, EN vs ASME) są teraz w heat_input_fixes_test.dart.
//
// Każdy test pada na starej wersji ekranu:
//  • Gaz: 1050 L / „50 L gazu” = 21 butli (prawda: ~0,1 butli 50 L/200 bar).
//  • Purge: cel 0 ppm → wyjątek w build().
//  • Timer: pole „Temp. max” niczego nie robiło.
// Liczby oczekiwane — patrz test/domain/welding/*.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/welder_tools_screen.dart';
import 'package:cut_list_app/services/weld_timer_service.dart';
import 'package:cut_list_app/widgets/tool_registry.dart';

import '../support/fake_weld_timer_effects.dart';

Widget _app({Widget home = const WelderToolsScreen()}) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: MaterialApp(home: home),
    );

Future<void> _pump(WidgetTester tester,
    {Widget home = const WelderToolsScreen()}) async {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // Nowa aplikacja za każdym razem — MaterialApp nie podmienia `home`
  // w już zbudowanym Navigatorze.
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(_app(home: home));
  await tester.pumpAndSettle();
}

int _selectedTab(WidgetTester tester) =>
    DefaultTabController.of(tester.element(find.byType(TabBar))).index;

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(Tab, label));
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
      description: 'TextField "$label"',
    );

String _text(WidgetTester tester, String label) =>
    tester.widget<TextField>(_field(label)).controller!.text;

Future<void> _enter(WidgetTester tester, String label, String value) async {
  await tester.enterText(_field(label), value);
  await tester.pump();
}

const _disclaimer = 'the WPS / project specification is binding';

void main() {
  // Timer to serwis-singleton: świeży na każdy test, bez platformy
  // (wibracja, wakelock, powiadomienia) — patrz weld_timer_screen_test.dart.
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WeldTimerService.instance =
        WeldTimerService(effects: FakeEffects(), observeLifecycle: false);
  });
  tearDown(() => WeldTimerService.instance.dispose());

  group('bez duplikatów heat input / podgrzewania', () {
    testWidgets('tylko 4 zakładki: gaz, formowanie, timer, ciśnienie',
        (tester) async {
      await _pump(tester);
      expect(find.byType(Tab), findsNWidgets(4));
      for (final gone in ['Heat Input', 'Preheat', 'Temperatura']) {
        expect(find.widgetWithText(Tab, gone), findsNothing, reason: gone);
      }
      // Pól heat input / CEV nie ma nigdzie na ekranie.
      expect(find.textContaining('Thermal efficiency'), findsNothing);
      expect(find.textContaining('CEV'), findsNothing);
    });

    testWidgets('initialTab otwiera wskazaną zakładkę', (tester) async {
      for (final (tab, visibleField) in [
        (WelderToolsScreen.tabGas, 'Number of welds'),
        (WelderToolsScreen.tabPurge, 'Section length to purge (mm)'),
        (WelderToolsScreen.tabPressure, 'Value'),
      ]) {
        await _pump(tester, home: WelderToolsScreen(initialTab: tab));
        expect(_selectedTab(tester), tab);
        expect(_field(visibleField), findsOneWidget, reason: 'tab $tab');
      }
      // Timer nie ma pól w trybie „spawanie” — sprawdzamy przyciski trybu.
      await _pump(tester,
          home:
              const WelderToolsScreen(initialTab: WelderToolsScreen.tabTimer));
      expect(_selectedTab(tester), WelderToolsScreen.tabTimer);
      expect(find.text('Cooldown'), findsOneWidget);
      // Indeks spoza zakresu nie wywraca ekranu.
      await _pump(tester, home: const WelderToolsScreen(initialTab: 99));
      expect(_selectedTab(tester), WelderToolsScreen.tabCount - 1);
    });

    testWidgets('kafel „Gaz, formowanie i timer” otwiera zakładkę Gaz',
        (tester) async {
      final spec =
          kToolRegistry.firstWhere((t) => t.id == 'welder_calculators');
      late Widget built;
      await tester.pumpWidget(Builder(builder: (context) {
        built = spec.builder(context);
        return const SizedBox();
      }));
      expect(built, isA<WelderToolsScreen>());
      expect((built as WelderToolsScreen).initialTab, WelderToolsScreen.tabGas);

      await _pump(tester, home: built);
      expect(_selectedTab(tester), WelderToolsScreen.tabGas);
      expect(_field('Number of welds'), findsOneWidget);
    });
  });

  group('Gaz', () {
    testWidgets('manometr → czas ciągłego wypływu, pełne spoiny i rezerwa',
        (tester) async {
      await _pump(tester);
      await _enter(tester, 'Cylinder water capacity', '20');
      await _enter(tester, 'Torch gas flow', '10');
      await _enter(tester, 'Residual reserve', '10');
      await _enter(tester, 'Time per weld (min)', '4.75');
      await _enter(tester, 'Cylinder gauge now', '69.9');
      // 20 × (69.9 − 10) = 1198 litres; 119.8 min; each weld takes
      // 4.75 min plus 15 s of pre/post flow, so 23 whole welds.
      expect(find.text('1198 L'), findsOneWidget);
      expect(find.text('Enter number of welds'), findsNothing);
      expect(find.text('1 h 59 min 48 s'), findsOneWidget);
      expect(find.text('≈ 23'), findsOneWidget);
      await _enter(tester, 'Cylinder gauge now', '10');
      expect(find.text('Cylinder at reserve'), findsOneWidget);
      expect(find.text('1 h 59 min 48 s'), findsNothing);
      await _enter(tester, 'Cylinder gauge now', '69.9');
      await _enter(tester, 'Torch gas flow', '');
      expect(find.text('1 h 59 min 48 s'), findsNothing);
    });

    testWidgets('1050 L przy butli 50 L × 200 bar to ~0,1 butli, nie 21',
        (tester) async {
      await _pump(tester);
      await _openTab(tester, 'Gas');

      expect(_text(tester, 'Cylinder water capacity'), '50');
      expect(_text(tester, 'Fill pressure'), '200');

      await _enter(tester, 'Number of welds', '20');
      await _enter(tester, 'Time per weld (min)', '5');

      expect(find.text('1050 L'), findsOneWidget);
      expect(find.text('10000 L'), findsOneWidget);
      expect(find.text('1 pcs'), findsOneWidget);
      expect(find.textContaining('21.0'), findsNothing);
      expect(find.textContaining('szt.'), findsNothing,
          reason: 'EN: „pcs”, nie „szt.”');

      await _enter(tester, 'Residual reserve', '10');
      expect(find.text('9500 L'), findsOneWidget);
      expect(find.textContaining(_disclaimer), findsOneWidget);
    });

    // Q purge bez czasu dawało po cichu 0 L; czipy typowych butli.
    // 20 L × 150 bar = 3000 L; 1050/3000 = 0,35 butli.
    testWidgets('purge bez pary Q/czas → podpowiedź; czip butli 20 L / 150 bar',
        (tester) async {
      await _pump(tester);
      await _openTab(tester, 'Gas');
      await _enter(tester, 'Number of welds', '20');
      await _enter(tester, 'Time per weld (min)', '5');
      await _enter(tester, 'Purge Q (L/min)', '10');
      expect(find.textContaining('enter both the flow Q and the time'),
          findsOneWidget);
      await _enter(tester, 'Purge time (min)', '2');
      expect(find.textContaining('enter both the flow Q and the time'),
          findsNothing);
      await _enter(tester, 'Purge Q (L/min)', '');
      await tester.tap(find.text('20 L / 150 bar'));
      await tester.pump();
      expect(_text(tester, 'Cylinder water capacity'), '20');
      expect(_text(tester, 'Fill pressure'), '150');
      expect(find.text('3000 L'), findsOneWidget);
    });
  });

  // 1 bar = 1000 mbar = 401,46 inH₂O (1/0,002490889) = 10 197,16 mmH₂O.
  group('Ciśnienie', () {
    testWidgets('mbar, inH₂O i mmH₂O', (tester) async {
      await _pump(tester);
      await _openTab(tester, 'Pressure');
      await _enter(tester, 'Value', '1');
      expect(find.text('1000.0000'), findsOneWidget);
      expect(find.textContaining('401.46'), findsOneWidget);
      expect(find.textContaining('10197.16'), findsOneWidget);
    });
  });

  group('O₂ purge', () {
    testWidgets('cel 0 ppm i cel ≥ C₀: komunikat zamiast wyjątku',
        (tester) async {
      await _pump(tester);
      await _openTab(tester, 'Pipe purge');

      await _enter(tester, 'OD (mm)', '60,3');
      await _enter(tester, 't (mm)', '2');
      await _enter(tester, 'Section length to purge (mm)', '1000');
      await _enter(tester, 'Gas flow Q (L/min)', '10');

      await _enter(tester, 'Target (ppm O₂)', '0');
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Target must be > 0'), findsOneWidget);

      await _enter(tester, 'Target (ppm O₂)', '300000');
      expect(tester.takeException(), isNull);
      expect(find.textContaining('lower than the initial'), findsOneWidget);

      await _enter(tester, 'Target (ppm O₂)', '20');
      // 138,3 s — patrz shielding_gas_purge_test.dart
      expect(find.text('2m 19s'), findsOneWidget);
      expect(find.textContaining('O₂ analyser'), findsOneWidget);
      expect(find.textContaining(_disclaimer), findsOneWidget);
    });
  });

  group('Timer', () {
    testWidgets('temp. max z WPS jest przypomnieniem po czasie chłodzenia',
        (tester) async {
      await _pump(tester);
      await _openTab(tester, 'Timer');
      await tester.tap(find.text('Cooldown'));
      await tester.pumpAndSettle();

      await _enter(tester, 'Max. interpass temp. from WPS (°C)', '150');
      await _enter(tester, 'Cool time (min)', '0,05'); // 3 s
      await tester.tap(find.text('Start'));
      await tester.pump(const Duration(seconds: 4));

      expect(find.textContaining('≤ 150 °C'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      await tester.pump();
    });
  });

  test('źródło bez mojibake (â‰, âš, â•)', () {
    final src = File('lib/screens/welder_tools_screen.dart').readAsStringSync();
    for (final bad in ['â‰', 'âš', 'â•']) {
      expect(src.contains(bad), isFalse, reason: 'znaleziono "$bad"');
    }
  });

  testWidgets('każda z 4 zakładek ma zdanie „wiąże WPS”', (tester) async {
    await _pump(tester);
    for (final tab in ['Gas', 'Pipe purge', 'Timer', 'Pressure']) {
      await _openTab(tester, tab);
      expect(find.textContaining(_disclaimer), findsOneWidget, reason: tab);
    }
  });

  testWidgets('formowanie do zestawienia gazu, zmiana zakładek i cofnięcie',
      (tester) async {
    await _pump(tester);
    await _enter(tester, 'Number of welds', '6');
    await _enter(tester, 'Time per weld (min)', '5');
    await _openTab(tester, 'Pipe purge');
    await _enter(tester, 'OD (mm)', '60.3');
    await _enter(tester, 't (mm)', '2');
    await _enter(tester, 'Section length to purge (mm)', '1000');
    await _enter(tester, 'Gas flow Q (L/min)', '10');
    await tester.tap(find.byKey(const ValueKey('welder-use-purge')));
    await tester.pumpAndSettle();
    expect(_selectedTab(tester), WelderToolsScreen.tabGas);
    expect(_text(tester, 'Number of welds'), '6');
    expect(_text(tester, 'Purge Q (L/min)'), '10');
    expect(_text(tester, 'Purge time (min)'), '2');
    expect(_text(tester, 'Extra seconds'), '19');
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);
    // 6 × 139 sekund × 10 L/min = 139 L, palnik 315 L.
    expect(find.text('139 L'), findsOneWidget);
    expect(find.text('454 L'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(_text(tester, 'Purge Q (L/min)'), isEmpty);
    expect(_text(tester, 'Purge time (min)'), isEmpty);
    expect(_text(tester, 'Extra seconds'), isEmpty);
    expect(find.text('315 L'), findsOneWidget);
    await _openTab(tester, 'Pressure');
    await _openTab(tester, 'Pipe purge');
    expect(_text(tester, 'OD (mm)'), '60.3');
    for (final bad in ['', ',', '1000001']) {
      await _enter(tester, 'Initial O₂ (ppm)', bad);
      expect(find.byKey(const ValueKey('welder-use-purge')), findsNothing);
      expect(find.textContaining('Start purge timer'), findsNothing);
    }
    await _enter(tester, 'Initial O₂ (ppm)', '210000');
    await _enter(tester, 'Target (ppm O₂)', '');
    expect(find.textContaining('Start purge timer'), findsNothing);
    await _enter(tester, 'Target (ppm O₂)', '20.1');
    expect(find.text('20.1 ppm O₂'), findsOneWidget);
  });

  testWidgets('nie podpowiada zamówienia z ułamkiem spoiny i niepełnym purge',
      (tester) async {
    await _pump(tester);
    await _enter(tester, 'Number of welds', '2,5');
    await _enter(tester, 'Time per weld (min)', '5');
    expect(find.textContaining('whole number'), findsOneWidget);
    final copy = find.byKey(const ValueKey('welder-gas-copy'));
    expect(copy, findsNothing);
    await _enter(tester, 'Number of welds', '2');
    expect(copy, findsOneWidget);
    for (final label in ['Purge Q (L/min)', 'Post-flow', 'Residual reserve']) {
      await _enter(tester, label, label.startsWith('Purge') ? '10' : ',');
      expect(copy, findsNothing);
      expect(find.textContaining('Full cylinders'), findsNothing);
      await _enter(tester, label, '');
      expect(copy, findsOneWidget);
    }
  });

  testWidgets('sekundy formowania można wpisać osobno, błąd blokuje kopiowanie',
      (tester) async {
    await _pump(tester);
    await _enter(tester, 'Number of welds', '6');
    await _enter(tester, 'Time per weld (min)', '5');
    await _enter(tester, 'Purge Q (L/min)', '10');
    await _enter(tester, 'Extra seconds', '19');
    expect(find.text('334 L'), findsOneWidget);
    final copy = find.byKey(const ValueKey('welder-gas-copy'));
    expect(copy, findsOneWidget);
    for (final invalid in ['60', '0.5', ',']) {
      await _enter(tester, 'Extra seconds', invalid);
      expect(find.textContaining('59 whole seconds'), findsOneWidget);
      expect(copy, findsNothing);
      expect(find.text('334 L'), findsNothing);
    }
    await _enter(tester, 'Extra seconds', '59');
    await _enter(tester, 'Purge time (min)', '1.5');
    expect(find.text('464 L'), findsOneWidget);
    expect(copy, findsOneWidget);
  });

  testWidgets('butla na granicy nie pojawia się dwa razy w zamówieniu',
      (tester) async {
    await _pump(tester);
    await _enter(tester, 'Number of welds', '200');
    await _enter(tester, 'Time per weld (min)', '1.1');
    await _enter(tester, 'Torch gas flow', '12');
    await _enter(tester, 'Pre-flow', '4');
    await _enter(tester, 'Post-flow', '5');
    await tester.tap(find.text('20 L / 150 bar'));
    await tester.pumpAndSettle();
    await _enter(tester, 'Cylinder gauge now', '150');
    expect(find.text('2 pcs'), findsNothing);
    expect(find.text('0 pcs'), findsOneWidget);
    expect(find.text('≈ 200'), findsOneWidget);
    await _enter(tester, 'Cylinder gauge now', '149,99');
    expect(find.text('0 pcs'), findsNothing);
    expect(find.text('≈ 199'), findsOneWidget);
  });

  testWidgets('1 Pa zachowuje wartość w bar i MPa', (tester) async {
    await _pump(tester);
    await _openTab(tester, 'Pressure');
    await _enter(tester, 'Value', '0,00001');
    expect(find.text('0.00001'), findsOneWidget);
    expect(find.text('0.000001'), findsOneWidget);
    expect(find.text('0.0000'), findsNothing);
    await _enter(tester, 'Value', ',');
    expect(find.text('0.000001'), findsNothing);
    expect(find.text('Check the pressure value.'), findsOneWidget);
  });

  testWidgets('timer nie startuje ze starą wartością po skasowaniu pola',
      (tester) async {
    await _pump(tester);
    await _openTab(tester, 'Timer');
    for (final (mode, field, invalid) in [
      ('Purge', 'Purge time (s)', ['', '0', '86401']),
      ('Cooldown', 'Cool time (min)', ['', '0', ',', '600,1']),
    ]) {
      await tester.tap(find.text(mode));
      await tester.pumpAndSettle();
      for (final v in invalid) {
        await _enter(tester, field, v);
        expect(
            tester
                .widget<ElevatedButton>(
                    find.widgetWithText(ElevatedButton, 'Start'))
                .onPressed,
            isNull);
        expect(find.byKey(const ValueKey('weld-timer-display')), findsNothing);
      }
    }
    await _enter(tester, 'Cool time (min)', '0,05');
    await tester.tap(find.text('Start'));
    await tester.pump();
    expect(WeldTimerService.instance.running, isTrue);
    expect(
        tester.widget<TextField>(_field('Cool time (min)')).readOnly, isTrue);
    await tester.tap(find.text('Reset'));
    await tester.pump();
    expect(
        tester.widget<TextField>(_field('Cool time (min)')).readOnly, isFalse);
  });

  testWidgets('odlicza dostępną butlę tylko od palnika i uwzględnia rezerwę',
      (tester) async {
    await _pump(tester);
    await _enter(tester, 'Number of welds', '200');
    await _enter(tester, 'Time per weld (min)', '5');
    await _enter(tester, 'Residual reserve', '10');
    // 10 500 L, dostępne 1000 L, równo jedna nowa butla po 9500 L.
    await _enter(tester, 'Cylinder gauge now', '30');
    expect(find.text('1 pcs'), findsOneWidget);
    expect(find.text('2 pcs'), findsOneWidget);
    await _enter(tester, 'Cylinder gauge now', '29,9');
    expect(find.text('2 pcs'), findsNWidgets(2));
    await _enter(tester, 'Purge Q (L/min)', '10');
    await _enter(tester, 'Purge time (min)', '2');
    expect(find.textContaining('Extra cylinders'), findsNothing);
  });
}
