import 'dart:convert';
import 'package:flutter/material.dart';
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
    expect(find.text(weight().pl), findsOneWidget);
    await tap(t, weight().pl);
    expect(t.widget<TextField>(field('OD (mm)')).controller!.text, '60,3');
    expect(find.text('11.08 kg'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, 'Ostatnie obliczenia');
    await tap(t, 'Wyczyść historię');
    await tap(t, 'Anuluj');
    expect(find.text(weight().pl), findsOneWidget);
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
    await tap(t, slope().pl);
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
}
