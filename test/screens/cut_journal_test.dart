import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/test_account.dart';
import 'package:cut_list_app/domain/weld_journal/weld_defaults.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/screens/weld_journal_screen.dart';
import 'package:cut_list_app/widgets/weld_journal/weld_editor_sheet.dart';
import '../support/test_database.dart';

Future<void> seed(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  await t.runAsync(() async {
    final db = await AppDatabase.get();
    for (final table in ['weld_journal_history', 'weld_journal', 'projects']) {
      await db.delete(table);
    }
    for (final id in ['A', 'B']) {
      await insertTestProject(id);
      await db.update(
          'projects',
          {
            'name': 'ISO 27',
            'line_no': 'L-$id',
            'iso_no': 'ISO-42',
            'iso_rev': 'B'
          },
          where: 'id = ?',
          whereArgs: [id]);
    }
    for (final (no, id) in [('W01', 'A'), ('W52', 'B'), ('W90', null)]) {
      await WeldJournalDao().insert(WeldEntry.fromRow({
        'id': no,
        'weld_no': no,
        'project_name': 'ISO 27',
        'project_id': id,
        'date': '2026-12-15'
      }));
    }
    await saveLastWeldProject('ISO 27');
    await saveWeldDefaults(const WeldEntryDefaults());
  });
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
  testWidgets(
      'CUT opens only linked welds, remembers line and ISO, persists link through reopen',
      (t) async {
    await seed(t);
    await t.pumpWidget(app(const FitterScreen(projectId: 'A')));
    await settle(t);
    await t.tap(find.byTooltip('Dziennik spoin'));
    await settle(t);
    expect(find.text('W01'), findsOneWidget);
    expect(find.text('W52'), findsNothing);
    expect(find.text('W90'), findsNothing);
    await t.tap(find.byType(FloatingActionButton));
    await settle(t);
    final editor = t.widget<WeldEditorSheet>(find.byType(WeldEditorSheet));
    expect(editor.lockProject, isTrue);
    expect(editor.initial.projectId, 'A');
    expect(editor.initial.pipeName, 'L-A');
    expect(editor.initial.isoDrawing, 'ISO-42');
    expect(editor.initial.isoRev, 'B');
    expect(editor.initial.weldNo, 'W02');
    expect(find.byTooltip('Wybierz projekt z listy'), findsNothing);
    await t.tap(find.text('Zapisz'));
    await settle(t);
    expect(find.byType(WeldEditorSheet), findsNothing);
    await t.pageBack();
    await settle(t);
    await t.tap(find.byTooltip('Dziennik spoin'));
    await settle(t);
    expect(find.text('W02'), findsOneWidget);
    expect(find.text('W01'), findsOneWidget);
    expect(find.text('W52'), findsNothing);
    final all = await t.runAsync(() => WeldJournalDao().listAll());
    final saved = all!.singleWhere((e) => e.weldNo == 'W02');
    expect(saved.projectId, 'A');
    expect(saved.isoRev, 'B');
    expect(saved.pipeName, 'L-A');
  });
  testWidgets(
      'Name alone never links a new weld, duplicate project names are selectable',
      (t) async {
    await seed(t);
    await t.pumpWidget(app(const WeldJournalScreen()));
    await settle(t);
    await t.tap(find.byType(FloatingActionButton));
    await settle(t);
    final form = t.widget<WeldEditorSheet>(find.byType(WeldEditorSheet));
    expect(form.initial.projectName, 'ISO 27');
    expect(form.initial.projectId, isNull);
    await t.tap(find.byTooltip('Wybierz projekt z listy'));
    await settle(t);
    expect(find.textContaining('L-A'), findsOneWidget);
    await t.tap(find.textContaining('L-B'));
    await settle(t);
    await t.tap(find.text('Zapisz'));
    await settle(t);
    final all = await t.runAsync(() => WeldJournalDao().listAll());
    expect(all!.where((e) => e.projectId == 'B'), hasLength(2));
  });
  testWidgets('CSV contains only linked welds even after clearing search',
      (tester) async {
    await seed(tester);
    await tester.pumpWidget(app(const WeldJournalScreen(cutProjectId: 'A')));
    await settle(tester);
    final field = find.byKey(const ValueKey('weld-journal-search'));
    await tester.enterText(field, 'W52');
    await settle(tester);
    expect(find.text('W01'), findsNothing);
    await tester.enterText(field, '');
    await settle(tester);
    final tmp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('fwp_journal_scope_')))!;
    final messenger = tester.binding.defaultBinaryMessenger;
    const provider = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    final paths = <String>[];
    messenger.setMockMethodCallHandler(provider, (call) async => tmp.path);
    messenger.setMockMethodCallHandler(share, (call) async {
      paths.add((call.arguments['paths'] as List).single as String);
      return 'dev.fluttercommunity.plus/share/success';
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(provider, null);
      messenger.setMockMethodCallHandler(share, null);
      await tmp.delete(recursive: true);
    });

    await tester.tap(find.byIcon(Icons.table_view_outlined));
    for (var i = 0; i < 80 && paths.isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await settle(tester);
    expect(paths, hasLength(1));
    final csv =
        (await tester.runAsync(() => File(paths.single).readAsString()))!;
    expect(csv, contains('W01'));
    expect(csv, isNot(contains('W52')));
    expect(csv, isNot(contains('W90')));
  });

  test('Reassigning only the CUT link persists and records an audit event',
      () async {
    await insertTestProject('alpha');
    await insertTestProject('beta');
    final dao = WeldJournalDao();
    final weld = WeldEntry.fromRow(
        {'id': 'move', 'project_name': 'Same', 'project_id': 'alpha'});
    await dao.insert(weld);
    final changes =
        await dao.update(weld.copyWith(projectId: 'beta'), expected: weld);
    expect(changes.single.field, 'CUT');
    expect((await dao.getById('move'))!.projectId, 'beta');
    expect(
        (await dao.history('move'))
            .singleWhere((h) => h.field == 'CUT')
            .newValue,
        '#beta');
    await expectLater(
        dao.update(weld.copyWith(projectId: 'missing')), throwsStateError);
    expect((await dao.getById('move'))!.projectId, 'beta');
  });
  test('A deleted project cannot be linked by a stale form', () async {
    await expectLater(
        WeldJournalDao().insert(
            WeldEntry.fromRow({'id': 'stale', 'project_id': 'missing'})),
        throwsStateError);
    expect(await WeldJournalDao().getById('stale'), isNull);
  });
}
