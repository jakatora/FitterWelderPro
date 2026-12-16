import 'dart:convert';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/screens/heat_input_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AccountService> fakeAccount() async {
  FlutterSecureStorage.setMockInitialValues({});
  final old = AccountService.instance;
  final client = MockClient((request) async {
    final id =
        request.body.isEmpty ? 'guest' : jsonDecode(request.body)['email'];
    return http.Response(
        jsonEncode({
          'token': 'fixture-$id',
          'account': {'id': id}
        }),
        200);
  });
  final account = AccountService.forTesting(client);
  AccountService.instance = account;
  addTearDown(() {
    AccountService.instance = old;
    account.dispose();
    client.close();
  });
  await account.load();
  return account;
}

Future<void> switchUser(
    WidgetTester t, AccountService account, String? id) async {
  await t.runAsync(() async {
    if (id == null) {
      await account.signOut();
    } else {
      await account.signIn(id, 'fixture-password');
    }
  });
  await t.pumpAndSettle();
}

Future<void> press(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
    description: label);
String value(WidgetTester t, String label) =>
    t.widget<TextField>(field(label)).controller!.text;

void main() {
  late AccountService account;
  late List<String> exports;
  setUp(() async {
    SharedPreferences.setMockInitialValues(
        {'heat_input_pipe_dn': 200, 'heat_input_pipe_sch': '80'});
    account = await fakeAccount();
    exports = [];
  });
  Future<void> start(WidgetTester t, {Map<String, String>? history}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1090, 2980);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: HeatInputScreen(
                history: history,
                shareText: (text, subject) async {
                  exports.add(text);
                }))));
    await t.pumpAndSettle();
  }

  Future<void> preheat(WidgetTester t) async =>
      press(t, find.text('Preheat / CE'));
  testWidgets('a signed in user never inherits the guest DN or its wall',
      (t) async {
    await switchUser(t, account, 'A');
    await start(t);
    await preheat(t);
    expect(value(t, 'Thickness'), '15');
    expect(find.textContaining('DN200 · Sch 80'), findsNothing);
  });
  testWidgets(
      'a session change clears live inputs, closes the DN picker and removes stale undo',
      (t) async {
    await start(t);
    await t.enterText(field('Current'), '187');
    await preheat(t);
    expect(value(t, 'Thickness'), '12.7');
    await press(t, find.text('DN200 · Sch 80'));
    await press(t, find.text('DN50'));
    expect(value(t, 'Thickness'), '5.54');
    await press(t, find.text('DN50 · Sch 80'));
    await switchUser(t, account, 'B');
    expect(find.text('Pick pipe size (DN / SCH)'), findsNothing);
    expect(find.text('Undo'), findsNothing);
    expect(value(t, 'Current'), '110');
    await preheat(t);
    expect(value(t, 'Thickness'), '15');
    await press(t, find.byTooltip('Share result'));
    expect(exports.single, contains('Thickness 15 mm'));
    expect(exports.single, isNot(contains('5.54')));
    expect(exports.single, isNot(contains('187 A')));
  });
  testWidgets(
      'A and B have independent sizes and clearing the guest only clears the guest',
      (t) async {
    await switchUser(t, account, 'A');
    await start(t);
    await preheat(t);
    await press(t, find.text('DN / SCH (pipe size)'));
    await press(t, find.text('DN100'));
    expect(value(t, 'Thickness'), '6.02');
    await switchUser(t, account, 'B');
    await preheat(t);
    await press(t, find.text('DN / SCH (pipe size)'));
    await press(t, find.text('Sch 80'));
    await press(t, find.text('DN50'));
    expect(value(t, 'Thickness'), '5.54');
    await switchUser(t, account, null);
    await preheat(t);
    expect(value(t, 'Thickness'), '12.7');
    await press(t, find.byTooltip('Clear'));
    expect(value(t, 'Thickness'), '15');
    await switchUser(t, account, 'A');
    await preheat(t);
    expect(value(t, 'Thickness'), '6.02');
    await press(t, find.text('DN100 · Sch STD'));
    await press(t, find.text('DN50'));
    expect(value(t, 'Thickness'), '3.91');
    await press(t, find.text('Undo'));
    expect(value(t, 'Thickness'), '6.02');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await start(t);
    await preheat(t);
    expect(value(t, 'Thickness'), '6.02');
    await t.enterText(field('Thickness'), '11.2');
    await t.pumpAndSettle();
    await switchUser(t, account, 'B');
    await preheat(t);
    expect(value(t, 'Thickness'), '5.54');
    await switchUser(t, account, 'A');
    await preheat(t);
    expect(value(t, 'Thickness'), '15');
    await switchUser(t, account, null);
    await preheat(t);
    expect(value(t, 'Thickness'), '15');
  });
  testWidgets('replayed heat input is not reopened as another owner',
      (t) async {
    await start(t, history: const {
      'process': 'SMAW',
      'standard': 'en1011',
      'unit': 'kjPerMm',
      'volts': '23',
      'amps': '159',
      'eta': '',
      'speed': '180',
      'bead': '',
      'arc': ''
    });
    expect(value(t, 'Current'), '159');
    await switchUser(t, account, 'new');
    expect(find.textContaining('The account changed'), findsOneWidget);
    expect(field('Current'), findsNothing);
    expect(find.byTooltip('Share result'), findsNothing);
  });

  testWidgets(
      'removing the picked pipe also disarms the wall in the calculation and export',
      (t) async {
    await start(t);
    await preheat(t);
    await press(t, find.byTooltip('Clear pipe size'));
    expect(value(t, 'Thickness'), isEmpty);
    await press(t, find.byTooltip('Share result'));
    expect(exports.single, isNot(contains('12.7 mm')));
    expect(exports.single, contains('preheat omitted'));
    await t.enterText(field('Thickness'), '10.8');
    await t.pumpAndSettle();
    await press(t, find.byTooltip('Share result'));
    expect(exports.last, contains('Thickness 10.8 mm'));
  });
  testWidgets(
      'a broken or incomplete saved pair is never mixed with a legacy wall',
      (t) async {
    for (final data in ['50|', '50|STD|40', '999|STD', 'bad|80', 50]) {
      SharedPreferences.setMockInitialValues({
        'heat_input_pipe_v1.guest': data,
        'heat_input_pipe_dn': 200,
        'heat_input_pipe_sch': '80'
      });
      await start(t);
      await preheat(t);
      expect(value(t, 'Thickness'), '15', reason: data.toString());
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    }
  });

  testWidgets(
      'DN250 Sch 80S and 80 use different table entries and restore the active selection',
      (t) async {
    await start(t);
    await preheat(t);
    await press(t, find.text('DN200 · Sch 80'));
    await press(t, find.text('DN250'));
    expect(value(t, 'Thickness'), '15.09');
    await press(t, find.text('DN250 · Sch 80'));
    await press(t, find.text('Sch 80S'));
    await press(t, find.text('DN250'));
    expect(value(t, 'Thickness'), '12.7');
    await press(t, find.byTooltip('Share result'));
    expect(exports.single, contains('DN250 · Sch 80S'));
    expect(exports.single, contains('Thickness 12.7 mm'));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await start(t);
    await preheat(t);
    expect(value(t, 'Thickness'), '12.7');
    await press(t, find.text('DN250 · Sch 80S'));
    expect(
        t
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Sch 80S'))
            .selected,
        isTrue);
    expect(find.text('DN250').hitTestable(), findsOneWidget);
  });

  testWidgets(
      'a new session records only its own inputs and can reopen the calculation and share the current wall',
      (t) async {
    await start(t);
    await t.enterText(field('Current'), '187');
    await switchUser(t, account, 'B');
    await t.enterText(field('Current'), '135');
    await t.pumpAndSettle();
    // 0.8 * 22 * 135 * 60 / (200 * 1000) = 0.7128.
    expect(find.text('0.71'), findsOneWidget);
    await preheat(t);
    await press(t, find.text('DN / SCH (pipe size)'));
    await press(t, find.text('DN50'));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final items = await CalculationHistory.read(LocalRecordSession.capture());
    expect(items.single.fields['amps'], '135');
    await start(t, history: items.single.fields);
    expect(value(t, 'Current'), '135');
    await press(t, find.byTooltip('Share result'));
    expect(exports.single, contains('0.71 kJ/mm'));
    expect(exports.single, contains('DN50 · Sch STD'));
    expect(exports.single, contains('Thickness 3.91 mm'));
    await switchUser(t, account, null);
    expect(
        await CalculationHistory.read(LocalRecordSession.capture()), isEmpty);
  });
}
