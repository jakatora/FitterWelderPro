import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/services/slope_draft.dart';
import 'package:cut_list_app/widgets/slope_draft_notice.dart';
import 'package:cut_list_app/screens/pipe_slope_screen.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';

const draft = {
  'mode': 'length_to_rise',
  'length': '6000',
  'rise': '',
  'slope': '1:',
  'start': '12,250',
  'down': '0'
};

class RefuseFirstDraft extends InMemorySharedPreferencesStore {
  RefuseFirstDraft() : super.empty();
  bool refuse = true;
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (refuse && key.startsWith('flutter.slope_draft_v1.')) {
      refuse = false;
      return false;
    }
    return super.setValue(type, key, value);
  }
}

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

  SlopeDraft store() => SlopeDraft(LocalRecordSession.capture());

  test(
      'profile deletion rejects a delayed save even from an initially blank editor',
      () async {
    final opened = store();
    expect(await opened.read(), isNull);
    await SlopeDraft.clear(await LocalRecordSession.capture().captureOwner());
    await expectLater(opened.replace(draft), throwsA(isA<SlopeDraftChanged>()));
    expect(await store().read(), isNull);
  });
  testWidgets('background flushes immediately and preserves the third mode',
      (t) async {
    await t.runAsync(account.load);
    final controller = SlopeDraftController(LocalRecordSession.capture());
    controller.update(
        {...draft, 'length': '', 'rise': '12,5', 'mode': 'rise_to_length'});
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump();
    }
    final saved = await store().read();
    expect(saved?['rise'], '12,5');
    expect(saved?['length'], '');
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump();
    }
    controller.dispose();
  });
  test(
      'reject output values, free text, oversized, malformed and empty records',
      () async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'slope_draft_v1.guest';
    final data = store();
    for (final value in [
      'broken',
      '[]',
      jsonEncode({...draft, 'rise': '999'}),
      jsonEncode({...draft, 'down': true}),
      jsonEncode({...draft, 'length': '9' * 49}),
      jsonEncode({...draft, 'mode': 'other'}),
      jsonEncode({...draft, 'slope': 'notes'}),
      jsonEncode({...draft, 'slope': '', 'length': '', 'start': ''})
    ]) {
      await prefs.setString(key, value);
      expect(await data.read(), isNull);
      expect(prefs.containsKey(key), isFalse);
    }
    await prefs.setInt(key, 2);
    expect(await data.read(), isNull);
    await data.replace(draft);
    await expectLater(
        data.replace({...draft, 'slope': 'tag V17'}), throwsFormatException);
    expect(await data.read(), draft);
  });

  test(
      'concurrent drafts cannot overwrite a newer copy or resurrect a discarded one',
      () async {
    final a = store(), b = store();
    await a.read();
    await b.read();
    await a.replace(draft);
    await expectLater(b.replace(null), throwsA(isA<SlopeDraftChanged>()));
    expect(await b.read(), draft);
    await b.replace(null);
    await expectLater(a.verify(), throwsA(isA<SlopeDraftChanged>()));
    await expectLater(a.replace(draft), throwsA(isA<SlopeDraftChanged>()));
    expect(await store().read(), isNull);
  });

  test('scope drafts to guest and signed in users, reject a stale session',
      () async {
    final guest = store();
    await guest.read();
    await guest.replace(draft);
    await account.signIn('A', 'fixture-password');
    await expectLater(guest.replace(null), throwsA(isA<AccountException>()));
    final a = store();
    expect(await a.read(), isNull);
    await a.replace({...draft, 'length': '2222'});
    await account.signIn('B', 'fixture-password');
    expect(await store().read(), isNull);
    await expectLater(a.replace(draft), throwsA(isA<AccountException>()));
    await account.signIn('A', 'fixture-password');
    expect((await store().read())!['length'], '2222');
  });

  Finder k(String s) => find.byKey(ValueKey(s));
  Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label);
  String value(WidgetTester t, String label) =>
      t.widget<TextField>(field(label)).controller!.text;
  Future<void> start(WidgetTester t,
      {PipeSlopeScreen page = const PipeSlopeScreen()}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: page)));
    await t.pumpAndSettle();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
      'a failed disk write can be retried without losing the partial input',
      (t) async {
    await t.runAsync(account.load);
    final old = SharedPreferencesStorePlatform.instance;
    SharedPreferencesStorePlatform.instance = RefuseFirstDraft();
    addTearDown(() => SharedPreferencesStorePlatform.instance = old);
    await start(t);
    await t.enterText(field('Nachylenie'), '1:');
    await t.pump(const Duration(milliseconds: 450));
    await t.pumpAndSettle();
    expect(await store().read(), isNull);
    expect(value(t, 'Nachylenie'), '1:');
    await tap(t, find.text('Ponów'));
    expect((await store().read())!['slope'], '1:');
    expect(k('slope-draft'), findsNothing);
    await close(t);
  });
  Future<void> seed() async {
    final repo = store();
    await repo.read();
    await repo.replace(draft);
  }

  testWidgets(
      'a partially typed ratio survives immediate exit and resumes only on demand',
      (t) async {
    await t.runAsync(account.load);
    await start(t);
    await t.enterText(field('Rzut poziomy'), '6000');
    await t.enterText(field('Nachylenie'), '1:');
    await close(t);
    expect((await store().read())!['slope'], '1:');
    await start(t);
    expect(value(t, 'Rzut poziomy'), isEmpty);
    await tap(t, k('slope-resume'));
    expect(value(t, 'Nachylenie'), '1:');
    expect(value(t, 'Wznios'), isEmpty);
    await t.enterText(field('Nachylenie'), '1:150');
    await tap(t, find.text('OBLICZ'));
    expect(value(t, 'Wznios'), '40,0');
    await close(t);
    expect(await store().read(), isNull);
    expect(
        (await CalculationHistory.read(LocalRecordSession.capture()))
            .single
            .fields['slope'],
        '1:150');
    await start(t);
    expect(k('slope-draft'), findsNothing);
  });
  testWidgets(
      'a saved elevation and uphill direction are restored with the input but no stale result',
      (t) async {
    await t.runAsync(account.load);
    await seed();
    await start(t);
    await tap(t, k('slope-resume'));
    expect(t.widget<TextField>(k('slope-start-elevation')).controller!.text,
        '12,250');
    await t.enterText(field('Nachylenie'), '1,25%');
    await tap(t, find.text('OBLICZ'));
    expect(value(t, 'Wznios'), '75,0');
    expect(find.text('12,325 m'), findsOneWidget);
    await close(t);
    expect(await store().read(), isNull);
  });
  testWidgets(
      'search seed and history leave the original draft available for explicit discard',
      (t) async {
    await t.runAsync(account.load);
    await seed();
    await start(t);
    await tap(t, find.text('Wyznacz %'));
    await close(t);
    expect(await store().read(), draft);
    await start(t, page: const PipeSlopeScreen(initialSlope: '2'));
    expect(k('slope-draft'), findsNothing);
    expect(value(t, 'Nachylenie'), '2');
    await close(t);
    await start(t,
        page: PipeSlopeScreen(history: {...draft, 'slope': '1:100'}));
    expect(value(t, 'Wznios'), '60,0');
    expect(k('slope-draft'), findsNothing);
    await close(t);
    expect(await store().read(), draft);
    await start(t);
    await tap(t, k('slope-discard'));
    await close(t);
    expect(await store().read(), isNull);
  });
  testWidgets('a later owner cannot see or act on a previous draft', (t) async {
    await t.runAsync(account.load);
    await seed();
    await start(t);
    await tap(t, k('slope-resume'));
    expect(value(t, 'Rzut poziomy'), '6000');
    await t.runAsync(() => account.signIn('A', 'fixture-password'));
    await t.pumpAndSettle();
    expect(field('Rzut poziomy'), findsNothing);
    expect(find.textContaining('Konto zmieniło'), findsOneWidget);
    await close(t);
    expect(await store().read(), isNull);
  });
  testWidgets(
      'changed draft is never restored, fresh input wins over a delayed prompt',
      (t) async {
    await t.runAsync(account.load);
    await seed();
    await start(t);
    final second = store();
    await second.read();
    await second.replace({...draft, 'length': '1234'});
    await tap(t, k('slope-resume'));
    expect(value(t, 'Rzut poziomy'), isEmpty);
    expect(find.textContaining('Szkic zmienił'), findsOneWidget);
    await close(t);
    expect((await store().read())!['length'], '1234');
    final controller = SlopeDraftController(LocalRecordSession.capture());
    controller.update({...draft, 'length': '555'});
    await t.pump(const Duration(milliseconds: 400));
    controller.dispose();
    expect((await store().read())!['length'], '555');
  });
  testWidgets(
      'modes save only relevant inputs, blanking all fields clears the draft',
      (t) async {
    await t.runAsync(account.load);
    await start(t);
    await tap(t, find.text('Wyznacz %'));
    await t.enterText(field('Rzut poziomy'), '3100');
    await t.enterText(field('Wznios'), '25');
    await t.pump(const Duration(milliseconds: 380));
    expect((await store().read())!['mode'], 'slope_from_lr');
    await close(t);
    await start(t);
    await tap(t, k('slope-resume'));
    expect(value(t, 'Wznios'), '25');
    expect(value(t, 'Nachylenie'), isEmpty);
    await t.enterText(field('Wznios'), '');
    await t.enterText(field('Rzut poziomy'), '');
    await close(t);
    expect(await store().read(), isNull);
  });
}
