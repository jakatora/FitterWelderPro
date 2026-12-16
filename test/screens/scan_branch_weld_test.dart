import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_weld_spool_test.dart' show tapAndWait;
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/services/scan_quote_import.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import 'package:flutter_test/flutter_test.dart';

AiScanResult branchReading(
        {List<int> sizes = const [25, 50, 100], String drawing = 'B-41'}) =>
    AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
          drawingNumber: drawing, material: 'A312 TP316L', schedule: 'Sch 40'),
      segments: [
        for (final n in sizes)
          AiSegment(
              id: 'S$n',
              dn: n,
              dimensionMm: 500 + n.toDouble(),
              rawDimension: '${500 + n}',
              confidence: AiConfidence.high),
      ],
      weldMarks: [
        AiWeld(
            id: 'F1',
            number: 'BR-21',
            jointType: 'BR',
            location: 'shop',
            betweenIds: [for (final n in sizes) 'S$n'],
            confidence: AiConfidence.high),
      ],
    );

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'a printed BR with two unassigned pipe roles cannot be priced on size alone',
      () {
    final scan = branchReading(sizes: [50, 100]);
    expect(importWeldsFromScan(scan).single.skip,
        ImportSkipReason.ambiguousBranch);
  });
  testWidgets('an incomplete connection has a reason and no empty picker',
      (t) async {
    await start(t, 'INCOMPLETE', reading: branchReading(sizes: [50]));
    expect(find.textContaining('Brak dwóch pasujących rur'), findsOneWidget);
    expect(keyOf('scan-weld-size-BR-21'), findsNothing);
  });
  test('one pipe alone is not both sides of a branch weld', () {
    final scan = branchReading(sizes: [50]);
    expect(
        buildWeldMap(scan, planFromScan(scan).segments).single.needsSizeCheck,
        isTrue);
  });
  test('a pair must be complete, current, distinct and cannot be reversed', () {
    final scan = branchReading();
    final segments = planFromScan(scan).segments;
    final key = buildWeldMap(scan, segments).single.sizeReviewKey!;
    PlannedWeld pick(String branch, String header) =>
        buildWeldMap(scan, segments,
            sizeChoices: {key: branch}, headerChoices: {key: header}).single;
    for (final pair in [('S25', 'S25'), ('S100', 'S50'), ('S25', 'missing')]) {
      final rejected = pick(pair.$1, pair.$2);
      expect(rejected.needsSizeCheck, isTrue);
      expect(rejected.odMm, isNull);
      expect(rejected.headerOdMm, isNull);
    }
    final result = pick('S50', 'S100').withNumber('BR-22');
    expect(
        (result.odMm, result.wallMm, result.headerOdMm), (60.3, 3.91, 114.3));
    WeldJournalImport save(Set<String> ids) => weldJournalEntries(
        scan: scan,
        welds: [result],
        projectId: 'p',
        projectName: 'ISO',
        savedSegmentIds: ids,
        existing: const [],
        newId: () => 'id');
    expect(save({'S25', 'S50'}).toInsert, isEmpty);
    expect(save({'S25', 'S100'}).toInsert, isEmpty);
    expect(save({'S50', 'S100'}).toInsert.single.headerOd, '114.3');
    final changed = branchReading(sizes: [25, 50, 80]);
    expect(
        buildWeldMap(changed, planFromScan(changed).segments,
            sizeChoices: {key: 'S25'},
            headerChoices: {key: 'S50'}).single.needsSizeCheck,
        isTrue);
  });

  testWidgets(
      'choose both pipes, cancel a replacement, reopen CUT, journal and quote',
      (t) async {
    const name = 'TEST-BR-21';
    await start(t, name);
    final edit = keyOf('scan-weld-size-BR-21');
    final confirm = keyOf('scan-apply-size');
    await hit(t, edit);
    expect(keyOf('scan-size-choice-S100'), findsNothing);
    await hit(t, keyOf('scan-size-choice-S50'));
    await hit(t, confirm);
    expect(keyOf('scan-size-choice-S25'), findsNothing);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-size-choice-S100'));
    await hit(t, confirm);
    await hit(t, edit);
    await hit(t, keyOf('scan-size-choice-S25'));
    await hit(t, confirm);
    await hit(t, keyOf('scan-size-choice-S50'));
    await hit(t, find.text('Anuluj'));
    expect(find.textContaining('Króciec · odcinek 2', findRichText: true),
        findsOneWidget);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    expect(find.textContaining('Rura główna Ø 114.3 mm'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == name);
      final cuts = await SegmentDao().listForProject(project.id);
      expect(cuts.map((s) => s.cutMm), unorderedEquals([525, 550, 600]));
      final row = (await WeldJournalDao().listAll())
          .singleWhere((e) => e.projectId == project.id);
      expect((row.od, row.t, row.headerOd), ('60.3', '3.91', '114.3'));
      expect(row.copyWith(jointType: 'BW').headerOd, isEmpty);
      final group = planQuoteImport([importWeldFromJournal(row)],
              defaultPosition: WeldPosition.pa)
          .groups
          .single;
      expect((group.odMm, group.wallMm, group.headerOdMm), (60.3, 3.91, 114.3));
      final bad = importWeldFromJournal(row.copyWith(headerOd: '33.4'));
      expect(
          planQuoteImport([bad], defaultPosition: WeldPosition.pa)
              .skippedFor(ImportSkipReason.badSize),
          1);
      final csv = buildWeldJournalCsv([weldJournalRecordOf(row)]);
      expect(csv.trim(), endsWith('114.3'));
    });
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });
}

Future<void> start(WidgetTester t, String name, {AiScanResult? reading}) async {
  t.view.physicalSize = const Size(1000, 2200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: ScanReviewScreen(
              scan: reading ?? branchReading(), suggestedName: name))));
  await t.pumpAndSettle();
  await hit(t, find.text('Spoiny (1)'));
}
