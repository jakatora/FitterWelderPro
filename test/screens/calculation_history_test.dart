import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/widgets/recent_calculations.dart';
import 'package:cut_list_app/widgets/tool_registry.dart';
import 'package:cut_list_app/i18n/app_language.dart';

CalculationRecord elbow([int angle = 30]) => CalculationRecord.create(
    'elbow_cut',
    {'base': '45', 'angle': '$angle', 'long': '180', 'short': '90'})!;
CalculationRecord slope() => CalculationRecord.create('pipe_slope', {
      'mode': 'length_to_rise',
      'length': '6000',
      'rise': '',
      'slope': '1:150',
      'start': '12,250',
      'down': '0'
    })!;
CalculationRecord weight() => CalculationRecord.create('pipe_weight', {
      'od': '60,3',
      'wall': '3,91',
      'length': '1000',
      'qty': '2',
      'material': 'ss316'
    })!;
String visibleSummary(String text) => text.replaceAllMapped(
    RegExp(r'(\d) (kg|mm|m)\b'), (m) => '${m[1]}\u00a0${m[2]}');

CalculationRecord heat() => CalculationRecord.create('heat_input', {
      'process': 'SMAW',
      'standard': 'en1011',
      'unit': 'jPerIn',
      'volts': '22',
      'amps': '110',
      'eta': '',
      'speed': '',
      'bead': '300',
      'arc': '180',
    })!;
CalculationRecord gas() => CalculationRecord.create('welder_calculators', {
      'tab': 'gas',
      'welds': '6',
      'weld_minutes': '5',
      'torch_lpm': '10',
      'pre_flow_s': '5',
      'post_flow_s': '10',
      'water_l': '50',
      'fill_bar': '200',
      'reserve_bar': '10',
      'purge_lpm': '10',
      'purge_minutes': '2',
      'purge_seconds': '19',
    })!;
CalculationRecord purge() => CalculationRecord.create('welder_calculators', {
      'tab': 'purge',
      'od_mm': '60,3',
      'wall_mm': '2',
      'length_mm': '1000',
      'flow_lpm': '10',
      'initial_ppm': '210000',
      'target_ppm': '20',
    })!;
CalculationRecord pressure() => CalculationRecord.create('welder_calculators', {
      'tab': 'pressure',
      'from': 'MPa',
      'value': '0,25',
    })!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AccountService account;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final previous = AccountService.instance;
    final client = MockClient((r) async {
      final id = jsonDecode(r.body)['email'];
      return http.Response(
          jsonEncode({
            'token': 'fixture-$id',
            'account': {'id': id}
          }),
          200);
    });
    account = AccountService.forTesting(client);
    AccountService.instance = account;
    addTearDown(() {
      AccountService.instance = previous;
      account.dispose();
      client.close();
    });
  });

  test(
      'recompute all modes, reject invalid fields and preserve optional fields',
      () {
    expect(elbow().en, '45° to 30° · 120.0 / 60.0 mm');
    expect(weight().pl, endsWith('11,08 kg'));
    expect(slope().pl, '6000,0 mm · 1:150 · 40,0 mm w górę · 12,290 m');
    final f = slope().fields;
    expect(
        CalculationRecord.create('pipe_slope', {
          ...f,
          'mode': 'rise_to_length',
          'length': '',
          'rise': '40',
          'down': '1'
        })!
            .en,
        endsWith('12.210 m'));
    expect(
        CalculationRecord.create('pipe_slope',
                {...f, 'mode': 'slope_from_lr', 'slope': '', 'rise': '30'})!
            .en,
        contains('0.500%'));
    expect(
        CalculationRecord.create(
                'pipe_weight', {...weight().fields, 'length': '', 'qty': ''})!
            .en,
        endsWith('5.541 kg/m'));
    expect(
        CalculationRecord.create(
            'pipe_weight', {...weight().fields, 'qty': '0.5'}),
        isNull);
    expect(
        CalculationRecord.create('pipe_slope', {...f, 'slope': '1:0'}), isNull);
    expect(CalculationRecord.create('pipe_slope', {...f, 'note': 'not stored'}),
        isNull);
    expect(CalculationRecord.decode('["other",{}]'), isNull);
    expect(CalculationRecord.decode('["elbow_cut",{"angle":15}]'), isNull);
  });
  test(
      'bounded serial updates survive damaged records and isolate guest from signed in accounts',
      () async {
    await account.load();
    final guest = LocalRecordSession.capture();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'calculation_history_v1.guest', ['broken', slope().encoded]);
    expect((await CalculationHistory.read(guest)).single.en, slope().en);
    await Future.wait([
      for (var i = 1; i <= 16; i++) CalculationHistory.remember(guest, elbow(i))
    ]);
    await CalculationHistory.remember(guest, elbow(8));
    final rows = await CalculationHistory.read(guest);
    expect(rows, hasLength(12));
    expect(rows.first.fields['angle'], '8');
    expect(rows.last.fields['angle'], '5');
    await account.signIn('A', 'fixture-password');
    await expectLater(
        CalculationHistory.clear(guest), throwsA(isA<AccountException>()));
    final a = LocalRecordSession.capture();
    expect(await CalculationHistory.read(a), isEmpty);
    await CalculationHistory.remember(a, weight());
    await account.signIn('B', 'fixture-password');
    final b = LocalRecordSession.capture();
    await expectLater(CalculationHistory.remember(a, slope()),
        throwsA(isA<AccountException>()));
    expect(await CalculationHistory.read(b), isEmpty);
    await CalculationHistory.clear(b);
    await account.signIn('A', 'fixture-password');
    expect(
        (await CalculationHistory.read(LocalRecordSession.capture())).single.en,
        weight().en);
  });
  testWidgets(
      'background saves only the finished state and does not restore cleared data',
      (t) async {
    await t.runAsync(account.load);
    final session = LocalRecordSession.capture();
    CalculationRecord? item;
    final recorder = CalculationRecorder(() => item);
    Future<void> background() async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
        await t.pump();
      }
    }

    await background();
    expect(await CalculationHistory.read(session), isEmpty);
    item = elbow();
    await background();
    expect((await CalculationHistory.read(session)).single.en, elbow().en);
    await CalculationHistory.clear(session);
    recorder.dispose();
    expect(await CalculationHistory.read(session), isEmpty);
  });

  test(
      'welder previews match independent calculations and reject ambiguous or incomplete entries',
      () {
    // (5 + 15/60) * 6 * 10 + (2 + 19/60) * 6 * 10 = 454 L.
    expect(gas().pl, endsWith('454 L z formowaniem'));
    expect(purge().en, endsWith('~139 s'));
    expect(pressure().en, '0.25 MPa ≈ 2.5 bar');
    expect(heat().en, endsWith('29505 J/in'));
    final tig = {
      ...heat().fields,
      'process': 'GTAW',
      'volts': '12',
      'amps': '100',
      'speed': '90',
      'bead': '',
      'arc': '',
      'unit': 'kjPerMm'
    };
    expect(CalculationRecord.create('heat_input', tig)!.en,
        endsWith('0.48 kJ/mm'));
    expect(
        CalculationRecord.create('heat_input', {...tig, 'standard': 'asmeIx'})!
            .en,
        endsWith('0.80 kJ/mm'));
    for (final changes in [
      {'eta': '0'},
      {'eta': '1.1'},
      {'arc': '5'},
      {'process': 'unknown'},
      {'unit': 'J'},
      {'wps': 'private'}
    ]) {
      expect(
          CalculationRecord.create('heat_input', {...tig, ...changes}), isNull);
    }
    for (final changes in [
      {'current_bar': '35'},
      {'purge_seconds': '60'},
      {'welds': '3,1'},
      {'water_l': ''},
      {'purge_lpm': ''},
      {'reserve_bar': '200'}
    ]) {
      expect(
          CalculationRecord.create(
              'welder_calculators', {...gas().fields, ...changes}),
          isNull);
    }
    expect(
        CalculationRecord.create(
            'welder_calculators', {...purge().fields, 'target_ppm': '0'}),
        isNull);
    expect(
        CalculationRecord.create(
            'welder_calculators', {...pressure().fields, 'from': 'unknown'}),
        isNull);
  });

  Future<void> mount(WidgetTester t) async {
    await t.runAsync(account.load);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 1950);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          Builder(
              builder: (ctx) => TextButton(
                  onPressed: () => openTool(ctx, toolById('pipe_weight')!),
                  child: const Text('Start'))),
          const RecentCalculations(),
        ])))));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label);
  testWidgets(
      'enter weight, resume with both values and units, cancel then confirm clearing',
      (t) async {
    await mount(t);
    await tap(t, 'Start');
    for (final entry in {
      'OD (mm)': '60,3',
      'Gr. ścianki t (mm)': '3,91',
      'Ilość szt.': '2'
    }.entries) {
      await t.enterText(field(entry.key), entry.value);
      await t.pumpAndSettle();
    }
    expect(find.text('11.08 kg'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text(visibleSummary(weight().pl)), findsOneWidget);
    await tap(t, visibleSummary(weight().pl));
    expect(t.widget<TextField>(field('OD (mm)')).controller!.text, '60,3');
    expect(find.text('11.08 kg'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, 'Ostatnie obliczenia');
    await tap(t, 'Wyczyść historię');
    await tap(t, 'Anuluj');
    expect(find.text(visibleSummary(weight().pl)), findsOneWidget);
    await tap(t, 'Wyczyść historię');
    await tap(t, 'Wyczyść');
    expect(find.text('Ostatnie obliczenia'), findsNothing);
    expect(
        await CalculationHistory.read(LocalRecordSession.capture()), isEmpty);
  });
  testWidgets(
      'restore exact ratio, elevation, direction and avoid replay across account switch',
      (t) async {
    await t.runAsync(() async {
      await account.signIn('A', 'fixture-password');
      await CalculationHistory.remember(LocalRecordSession.capture(), slope());
    });
    await mount(t);
    await tap(t, visibleSummary(slope().pl));
    expect(t.widget<TextField>(field('Nachylenie')).controller!.text, '1:150');
    expect(find.textContaining('12,290'), findsOneWidget);
    await t.runAsync(() => account.signIn('B', 'fixture-password'));
    await t.pumpAndSettle();
    expect(find.textContaining('12,290'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
    await tap(t, 'Zamknij');
    expect(find.text('Ostatnie obliczenia'), findsNothing);
    expect(
        await CalculationHistory.read(LocalRecordSession.capture()), isEmpty);
  });
  testWidgets(
      'restored measured speed follows edits without reviving an obsolete WPS',
      (t) async {
    await t.runAsync(account.load);
    final session = LocalRecordSession.capture();
    await CalculationHistory.remember(session, heat());
    await mount(t);
    await tap(t, 'Energia liniowa');
    expect(find.text('29505'), findsOneWidget);
    expect(find.textContaining('Parametry z historii'), findsOneWidget);
    expect(t.widget<TextField>(field('Czas jarzenia')).controller!.text, '180');
    await t.enterText(field('Max'), '30000');
    await t.enterText(field('Czas jarzenia'), '90');
    await t.pumpAndSettle();
    expect(find.text('14752'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    final rows = await CalculationHistory.read(session);
    expect(rows, hasLength(2));
    expect(rows.first.fields['arc'], '90');
    expect(rows.first.encoded, isNot(contains('30000')));
    await tap(t, 'Energia liniowa');
    expect(find.text('14752'), findsOneWidget);
    expect(t.widget<TextField>(field('Max')).controller!.text, isEmpty);
    await t.pageBack();
    await t.pumpAndSettle();
  });
  testWidgets(
      'restore gas, copy changed breakdown and leave the gauge empty on reopening',
      (t) async {
    await t.runAsync(account.load);
    final session = LocalRecordSession.capture();
    await CalculationHistory.remember(session, gas());
    await mount(t);
    await tap(t, 'Zużycie gazu');
    expect(find.text('454 L'), findsOneWidget);
    await t.enterText(field('Manometr butli teraz'), '71');
    await t.enterText(field('Czas purge (min)'), '');
    await t.pumpAndSettle();
    expect(find.text('334 L'), findsOneWidget);
    String? copy;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copy = call.arguments['text'];
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.tap(find.byKey(const ValueKey('welder-gas-copy')));
    await t.pumpAndSettle();
    expect(copy, contains('334 L'));
    await t.pageBack();
    await t.pumpAndSettle();
    expect((await CalculationHistory.read(session)).first.encoded,
        isNot(contains('71')));
    await tap(t, 'Zużycie gazu');
    expect(t.widget<TextField>(field('Manometr butli teraz')).controller!.text,
        isEmpty);
    expect(
        t.widget<TextField>(field('Dodatkowe sekundy')).controller!.text, '19');
    expect(find.text('334 L'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
  });
}
