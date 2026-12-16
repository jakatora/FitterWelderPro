import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/scan_sheet.dart';
import 'package:cut_list_app/screens/weld_journal_screen.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import '../support/weld_fixtures.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;

Future<String> sheetCut(String id, String label, {bool edited = false}) async {
  final scan = IsoScanRecord(
      id: 'sheet-$id',
      createdAt: 15,
      envelopeJson: jsonEncode({
        'result': {
          'titleBlock': {'sheet': edited ? '09/09' : label}
        }
      }));
  await insertTestProject(id);
  final db = await AppDatabase.get();
  await db.update(
      'projects',
      {
        'name': 'CW-42',
        'iso_no': 'ISO-477',
        'scan_ref': scan.projectRef,
        'scan_sheet': scanSheetSnapshot(scan.projectRef, scan.envelope,
            correction: edited ? label : null)
      },
      where: 'id=?',
      whereArgs: [id]);
  await WeldJournalDao().insert(weld('joint-$id',
          weldNo: 'FW-017', project: 'CW-42', iso: 'ISO-477', line: 'CW')
      .copyWith(projectId: id));
  return scan.projectRef;
}

void main() {
  useTestDatabase();
  test('sheet numbers accept printed totals without hiding Sheet Metal', () {
    final row = weld('page', weldNo: 'FW-017', line: 'Sheet Metal');
    expect(const WeldJournalFilter(query: 'sheet metal').matches(row), isTrue);
    for (final total in ['03 of 09', '03 z 09', '03 von 09', '03 / 09']) {
      expect(
          const WeldJournalFilter(query: 'arkusz 03 FW017')
              .matches(row, sheet: total),
          isTrue);
      expect(
          WeldJournalFilter(query: 'sheet $total').matches(row, sheet: '03/09'),
          isTrue);
      expect(
          WeldJournalFilter(query: 'sheet $total').matches(row, sheet: '03/19'),
          isFalse);
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<void> start(WidgetTester t, String scope, {bool cut = false}) async {
    await t.runAsync(() async {
      await sheetCut('$scope-2', '02/09');
      await sheetCut('$scope-3', '03/09', edited: true);
      await WeldJournalDao().insert(weld('manual-$scope',
          weldNo: 'FW-017', project: 'CW-42', iso: 'ISO-477'));
    });
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(590, 1800);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: WeldJournalScreen(
                cutProjectId: cut ? '$scope-3' : null,
                initialFilter: const WeldJournalFilter(query: 'FW017')))));
    await settleStorage(t);
  }

  testWidgets(
      'same number and project name stay separate in global search and CSV',
      (t) async {
    await start(t, 'scope');
    expect(find.text('Arkusz wg skanu · 02/09'), findsOneWidget);
    expect(find.text('Arkusz po korekcie · 03/09'), findsOneWidget);
    final input = find.byKey(const ValueKey('weld-journal-search'));
    for (final query in ['FW017 arkusz 03', 'sheet 03 / 09', '03/09']) {
      await t.enterText(input, query);
      await t.pumpAndSettle();
      expect(find.text('Arkusz po korekcie · 03/09'), findsOneWidget);
      expect(find.text('FW-017'), findsOneWidget);
    }
    await t.enterText(input, 'sheet 03/08');
    await t.pumpAndSettle();
    expect(find.text('FW-017'), findsNothing);
    await t.enterText(input, 'sheet 03/09');
    await t.pumpAndSettle();
    final tmp = (await t
        .runAsync(() => Directory.systemTemp.createTemp('sheet-journal-')))!;
    final messenger = t.binding.defaultBinaryMessenger;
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
    await t.tap(find.byIcon(Icons.table_view_outlined));
    await settleStorage(t);
    for (var i = 0; i < 80 && paths.isEmpty; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(paths, hasLength(1));
    final csv = (await t.runAsync(() => File(paths.single).readAsString()))!;
    expect(csv, contains('Arkusz CUT / CUT sheet'));
    expect(csv, contains('CUT 03/09*'));
    expect(csv, isNot(contains('02/09')));
    expect(csv, isNot(contains('09/09')));
    expect(csv, isNot(contains('scope-3')));
  });
  test('untrusted, cleared and foreign sheet codes do not reach the report',
      () async {
    await sheetCut('wrong-owner', '07/09');
    await sheetCut('private', 'PRIVATE-NOTE');
    await sheetCut('cleared', '', edited: true);
    final db = await AppDatabase.get();
    await db.update('projects', {'owner_scope': 'foreign'},
        where: 'id=?', whereArgs: ['wrong-owner']);
    final loaded = await WeldJournalDao().review();
    expect(loaded.pages.containsKey('wrong-owner'), isFalse);
    final records = weldJournalExportRecords(
        loaded.entries
            .where((e) =>
                ['private', 'wrong-owner', 'cleared'].contains(e.projectId))
            .toList(),
        const WeldJournalFilter(),
        pages: loaded.pages);
    expect(records, hasLength(3));
    final csv = buildWeldJournalCsv(records);
    expect(csv, isNot(contains('PRIVATE-NOTE')));
    expect(csv, isNot(contains('07/09')));
    expect(csv, isNot(contains('Arkusz CUT')));
  });

  test(
      'late rejection after a CSV write cancels sharing and removes this temporary report',
      () async {
    final tmp = await Directory.systemTemp.createTemp('blocked-journal-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const provider = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    var delivered = false;
    var sawFile = false;
    messenger.setMockMethodCallHandler(provider, (call) async => tmp.path);
    messenger.setMockMethodCallHandler(share, (call) async {
      delivered = true;
      return 'dev.fluttercommunity.plus/share/success';
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(provider, null);
      messenger.setMockMethodCallHandler(share, null);
      await tmp.delete(recursive: true);
    });
    await WeldJournalExport.shareCsv(
        records: [weldJournalRecordOf(weld('qa'))],
        stillCurrent: () async {
          sawFile = tmp
                  .listSync(recursive: true)
                  .whereType<File>()
                  .single
                  .lengthSync() >
              0;
          return false;
        });
    expect(sawFile, isTrue);
    expect(delivered, isFalse);
    expect(tmp.listSync(), isEmpty);
  });

  for (final cut in [false, true]) {
    testWidgets(
        'a changed sheet cancels export and reloads the list (cut=$cut)',
        (t) async {
      final id = 'review-$cut';
      await start(t, id, cut: cut);
      await t.runAsync(() async {
        final db = await AppDatabase.get();
        await db.update('projects', {'scan_sheet': null},
            where: 'id=?', whereArgs: ['$id-3']);
      });
      await t.tap(find.byIcon(Icons.table_view_outlined));
      await settleStorage(t);
      expect(find.textContaining('Zmieniono projekt lub dziennik'),
          findsOneWidget);
      expect(find.byKey(ValueKey('journal-sheet-joint-$id-3')), findsNothing);
    });
  }
}
