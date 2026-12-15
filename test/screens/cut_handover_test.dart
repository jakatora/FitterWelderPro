import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/models/iso_fitting.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/cut_handover.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/screens/cut_handover_screen.dart';
import 'package:cut_list_app/screens/weld_journal_screen.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/screens/project_components_screen.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import '../support/test_database.dart';
import '../support/test_account.dart';

Future<void> seed() async {
  await AccountService.instance.load();
  final db = await AppDatabase.get();
  for (final table in [
    'component_heats',
    'cut_marks',
    'segments',
    'projects',
    'weld_journal'
  ]) {
    await db.delete(table);
  }
  await insertTestProject('cut');
  await db.update('projects', {
    'name': 'Skid 27',
    'line_no': 'L-101',
    'iso_no': 'ISO-42',
    'iso_rev': 'B',
    'client': 'PRIVATE'
  });
  for (final (i, length) in [(1, 7000), (2, 1200)]) {
    await db.insert('segments', {
      'id': 's$i',
      'project_id': 'cut',
      'seq_no': i,
      'diameter_mm': 114.3,
      'wall_thickness_mm': 3.05,
      'start_kind': 'open',
      'start_value_mm': 0,
      'end_kind': 'open',
      'end_value_mm': 0,
      'iso_expr': '$length',
      'iso_mm': length,
      'cut_mm': length,
      'created_at': 1,
      'updated_at': 1
    });
  }
  await CutMarkDao()
      .mark(projectId: 'cut', segmentId: 's1', part: 1, cutMm: 7000);
  await db.insert('cut_marks', {
    'project_id': 'cut',
    'segment_id': 's2',
    'part': 1,
    'cut_mm': 1199,
    'marked_at': 1
  });
  for (final (id, number) in [
    ('s1', 'H-100'),
    ('s2', '  '),
    ('old', 'H-220')
  ]) {
    await db.insert('component_heats', {
      'project_id': 'cut',
      'segment_id': id,
      'side': 'PIPE',
      'id': id,
      'component_key': '${id}_PIPE',
      'heat_no': number,
      'note': 'PRIVATE',
      'created_at': 1
    });
  }
  for (final (i, status) in [
    (1, 'NOK'),
    (2, 'PENDING'),
    (3, 'OK'),
    (4, 'OK'),
    (5, 'OK'),
    (6, 'OK'),
    (7, 'OK')
  ]) {
    await db.insert('weld_journal', {
      'id': 'w$i',
      'weld_no': 'W0$i',
      'status': status,
      'welder': 'PRIVATE',
      'notes': 'PRIVATE',
      'project_name': 'Skid 27',
      'project_id': i == 4
          ? null
          : i == 5
              ? 'other'
              : 'cut',
      'date': '2026-12-15',
      'deleted_at': i == 6 ? 1 : null,
      'owner_scope': i == 7 ? 'account:other' : 'guest',
      if (i == 1) 'ndt_rt_result': 'NOK',
      if (i == 2) 'ndt_ut_scope': 'REQ',
      if (i == 3) 'ndt_vt_result': 'OK',
      if (i == 1) 'ndt_pt_scope': 'SEL'
    });
  }
}

Future<void> settle(WidgetTester t) async {
  for (int i = 0; i < 9; i++) {
    await flushTestDatabase(t);
    await t.pump(const Duration(milliseconds: 60));
  }
  await t.pumpAndSettle();
}

Widget app(Widget child) => AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(home: child));
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
    await AppDatabase.get();
  });
  tearDownAll(AppDatabase.clearTestingConfiguration);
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

  Future<CutHandover> load() async =>
      CutHandover.load('cut', await LocalRecordOwner.capture());
  test(
      'Independent piece, heat, assigned weld and NDT totals ignore stale or unrelated data',
      () async {
    await seed();
    final view = await load();
    // 7000 mm needs two pieces on 6 m bars. A tick at 1199 does not cover 1200.
    expect((view.cut, view.pieces), (1, 3));
    expect(view.outstandingCuts, ['S01 · 1/2', 'S02 · 0/1']);
    // A legacy whole-pipe entry on two bars is held for reassignment.
    expect(view.places, 3);
    expect(view.missingHeats.map((p) => p.segmentsLabel),
        ['S01 · 1/2', 'S01 · 2/2', 'S02']);
    expect(view.unplaced, 2);
    expect(view.welds.map((w) => w.weldNo), ['W01', 'W02', 'W03']);
    expect(view.ok, 1);
    expect(view.failedTests, ['W01 · RT']);
    expect(view.dueTests, ['W01 · PT', 'W02 · UT']);
    expect(view.passedTests, 1);
    final db = await AppDatabase.get();
    await db.update('weld_journal', {'ndt_vt_result': 'NOK'},
        where: 'id = ?', whereArgs: ['w3']);
    final changed = await load();
    expect(changed.conflicts, ['W03']);
    expect(changed.sections(true)[2].details, contains('OK · NDT NOK · W03'));
    expect(changed.report(true), contains('OK with failed NDT 1'));
    expect(view.report(true), contains('Pieces cut 1 of 3'));
    expect(view.report(false), contains('Odcięte sztuki 1 z 3'));
    for (final value in ['PRIVATE', 'Skid', 'W01', 'H-100', 'ISO-42']) {
      expect(view.report(false), isNot(contains(value)));
    }
    await CutMarkDao()
        .mark(projectId: 'cut', segmentId: 's1', part: 2, cutMm: 7000);
    expect((await load()).outstandingCuts, ['S02 · 0/1']);
    final old = await LocalRecordOwner.capture();
    await account.signIn('B', 'fixture-password');
    await expectLater(
        CutHandover.load('cut', old), throwsA(isA<AccountException>()));
    await expectLater(load(), throwsStateError);
  });
  test(
      'Shared ISO symbol uses either leg, stacked and internal symbols remain visible',
      () async {
    await seed();
    final db = await AppDatabase.get();
    await db.update(
        'segments',
        {
          'iso_fittings': IsoFitting.encode(const [
            IsoFitting(index: 1, side: IsoSide.end, tool: 'elbow90', dn: 100),
            IsoFitting(
                index: 2, side: IsoSide.inside, tool: 'gateValve', dn: 100),
          ])
        },
        where: 'id = ?',
        whereArgs: ['s1']);
    await db.update(
        'segments',
        {
          'iso_fittings': IsoFitting.encode(const [
            IsoFitting(index: 1, side: IsoSide.start, tool: 'elbow90', dn: 100),
            IsoFitting(index: 3, side: IsoSide.end, tool: 'elbow45', dn: 100),
            IsoFitting(index: 4, side: IsoSide.end, tool: 'flange', dn: 100),
          ])
        },
        where: 'id = ?',
        whereArgs: ['s2']);
    await db.insert('component_heats', {
      'project_id': 'cut',
      'segment_id': 's2',
      'side': 'START',
      'id': 'elbow',
      'component_key': 's2_START',
      'heat_no': 'H-333',
      'created_at': 1
    });
    final review = await load();
    expect(review.places, 4);
    expect(review.untracked.map((e) => e.$2.index), [2, 3, 4]);
    expect(review.missingHeats.map((p) => p.segmentsLabel),
        ['S01 · 1/2', 'S01 · 2/2', 'S02']);
    expect(review.report(true), contains('Untracked ISO fittings 3'));
    expect(review.sections(false)[1].details.last, contains('Kołnierz DN100'));
  });
  for (final pdf in [false, true]) {
    testWidgets(
        'A weld reassigned to another project blocks stale export pdf=$pdf',
        (t) async {
      await t.runAsync(seed);
      await t.pumpWidget(app(const WeldJournalScreen(cutProjectId: 'cut')));
      await settle(t);
      expect(find.text('W01'), findsOneWidget);
      await t.runAsync(() async {
        final db = await AppDatabase.get();
        await db.update('weld_journal', {'project_id': null},
            where: 'id = ?', whereArgs: ['w1']);
      });
      await t.tap(find.byIcon(
          pdf ? Icons.picture_as_pdf_outlined : Icons.table_view_outlined));
      await settle(t);
      expect(find.textContaining('Zmieniono projekt lub dziennik'),
          findsOneWidget);
      expect(find.text('W01'), findsNothing);
      expect(find.text('W02'), findsOneWidget);
    });
  }
  test('Empty project has no completion or implied acceptance', () async {
    await account.load();
    await insertTestProject('empty');
    final view =
        await CutHandover.load('empty', await LocalRecordOwner.capture());
    expect(view.pieces, 0);
    expect(view.report(false), contains('Brak przypisanych spoin'));
    expect(view.report(true), contains('No examinations recorded'));
    expect(view.report(true), isNot(contains('0 of 0')));
  });
  testWidgets(
      'Opening the project, examining gaps, drilling down and returning refreshes the counts',
      (t) async {
    await t.runAsync(seed);
    await t.pumpWidget(app(const FitterScreen(projectId: 'cut')));
    await settle(t);
    await t.tap(find.byTooltip('Stan prac'));
    await settle(t);
    expect(find.text('Odcięte sztuki 1 z 3'), findsOneWidget);
    for (final (i, page) in [
      (0, CutListSummaryScreen),
      (1, ProjectComponentsScreen),
      (2, WeldJournalScreen),
      (3, WeldJournalScreen)
    ]) {
      final details = find.byKey(ValueKey('review-details-$i'));
      await t.ensureVisible(details);
      await t.tap(details);
      await settle(t);
      if (i == 3) expect(find.text('NOK · W01 · RT'), findsOneWidget);
      final open = find.byKey(ValueKey('review-open-$i'));
      await t.ensureVisible(open);
      await t.tap(open);
      await settle(t);
      expect(find.byType(page), findsOneWidget);
      if (i == 0) {
        await t.runAsync(() => CutMarkDao()
            .mark(projectId: 'cut', segmentId: 's1', part: 2, cutMm: 7000));
      }
      await t.pageBack();
      await settle(t);
    }
    await t.scrollUntilVisible(find.text('Odcięte sztuki 2 z 3'), -220,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Odcięte sztuki 2 z 3'), findsOneWidget);
  });
  testWidgets(
      'Clipboard requires a second review after data changes and never receives names',
      (t) async {
    await t.runAsync(seed);
    final copies = <String>[];
    var fail = false;
    final bus = t.binding.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (fail) throw PlatformException(code: 'denied');
        copies.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
        () => bus.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(app(const CutHandoverScreen(projectId: 'cut')));
    await settle(t);
    final copy = find.byKey(const ValueKey('cut-copy-totals'));
    Future<void> click() async {
      await t.scrollUntilVisible(copy, 180,
          scrollable: find.byType(Scrollable).first);
      await settle(t);
      await t.tap(copy);
      await settle(t);
    }

    await t.runAsync(() => CutMarkDao()
        .mark(projectId: 'cut', segmentId: 's1', part: 2, cutMm: 7000));
    await click();
    expect(copies, isEmpty);
    expect(find.textContaining('Dane się zmieniły'), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    await click();
    expect(copies.single, contains('Odcięte sztuki 2 z 3'));
    expect(copies.single, isNot(contains('PRIVATE')));
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    fail = true;
    await click();
    expect(find.textContaining('Nie udało się skopiować'), findsOneWidget);
    expect(copies, hasLength(1));
    await t.runAsync(() => account.signIn('B', 'fixture-password'));
    await settle(t);
    expect(find.textContaining('Skid 27'), findsNothing);
    expect(copy, findsNothing);
  });
  testWidgets('Unreadable data blocks the summary until retry', (t) async {
    await t.runAsync(seed);
    Future<void> length(int n) async {
      await t.runAsync(() async {
        await (await AppDatabase.get()).update('segments', {'cut_mm': n},
            where: 'id = ?', whereArgs: ['s1']);
      });
    }

    await length(0);
    await t.pumpWidget(app(const CutHandoverScreen(projectId: 'cut')));
    await settle(t);
    expect(find.byKey(const ValueKey('cut-copy-totals')), findsNothing);
    await length(7000);
    await t.tap(find.text('Spróbuj ponownie'));
    await settle(t);
    expect(find.text('Odcięte sztuki 1 z 3'), findsOneWidget);
  });
}
