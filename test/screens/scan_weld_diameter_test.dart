import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import 'scan_weld_spool_test.dart' show tapAndWait;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult reducerSample(
        {bool reverse = false,
        String? spool = 's2',
        String? number = 'FW-017',
        String markA = 's1',
        String label2 = 'SP-02'}) =>
    AiScanResult(
        schemaVersion: 2,
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-P-105',
            material: 'A312 TP316L',
            schedule: 'Sch 40',
            pipeClass: 'CL150'),
        components: [
          AiComponent(
              id: 'R1',
              type: 'reducer',
              sizeLarge: 'DN100',
              sizeSmall: 'DN80',
              confidence: AiConfidence.high),
          AiComponent(id: 'E1', type: 'elbow90', confidence: AiConfidence.high),
        ],
        segments: [
          AiSegment(
              id: 'A',
              toId: 'R1',
              dimensionMm: 1000,
              rawDimension: '1000',
              dn: 100,
              refTo: 'EOP',
              spoolId: markA,
              confidence: AiConfidence.high),
          AiSegment(
              id: 'B',
              fromId: 'R1',
              toId: 'E1',
              dimensionMm: 700,
              rawDimension: '700',
              dn: 80,
              refFrom: 'EOP',
              spoolId: 's2',
              confidence: AiConfidence.high),
          AiSegment(
              id: 'C',
              fromId: 'E1',
              dimensionMm: 400,
              rawDimension: '400',
              dn: 80,
              spoolId: 's2',
              confidence: AiConfidence.high)
        ],
        spools: [
          AiSpool(id: 's1', label: 'SP-01'),
          AiSpool(id: 's2', label: label2)
        ],
        weldMarks: [
          AiWeld(
              id: 'F1',
              number: number,
              betweenIds: reverse ? ['B', 'R1', 'A'] : ['A', 'R1', 'B'],
              spoolId: spool,
              location: 'field',
              jointType: 'BW',
              confidence: AiConfidence.high),
          AiWeld(
              id: 'F2',
              number: 'W-018',
              betweenIds: ['E1', 'C'],
              location: 'shop',
              jointType: 'BW',
              confidence: AiConfidence.high)
        ]);

WeldJournalImport preview(AiScanResult scan, List<PlannedWeld> welds,
        {Set<String> saved = const {'A', 'B', 'C'}}) =>
    weldJournalEntries(
        welds: welds,
        scan: scan,
        projectId: 'id',
        projectName: 'P',
        savedSegmentIds: saved,
        existing: const [],
        newId: () => 'id',
        spoolLabels: {for (final sp in scan.spools) sp.id: sp.display});

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('a spool is not proof of the weld size across a reducer', () {
    for (final reverse in [false, true]) {
      final scan = reducerSample(reverse: reverse);
      final plan = planFromScan(scan);
      expect(plan.gaps, isEmpty);
      expect(plan.segments.map((s) => s.cutMm), [1000, 586, 286]);
      final welds = buildWeldMap(scan, plan.segments);
      expect(welds.first.spoolId, 's2');
      expect(welds.first.dn, isNull);
      expect(welds.first.odMm, isNull);
      expect(welds.first.wallMm, isNull);
      expect(preview(scan, welds).toInsert.single.weldNo, 'W-018');
    }
  });

  test('one unresolved weld can need two checks, but only counts once', () {
    for (final number in ['FW-017', null]) {
      final scan = reducerSample(spool: null, number: number);
      final segs = planFromScan(scan).segments;
      final raw = buildWeldMap(scan, segs);
      final check = raw.first;
      final pending = preview(scan, raw);
      expect(pending.omittedCount, 1);
      expect(pending.pendingSpools, [number ?? 'W-001']);
      expect(pending.pendingSizes, pending.pendingSpools);
      expect(check.needsReview, isTrue);
      final choices = {check.sizeReviewKey!: 'B'};
      for (final id in ['A', 'B', 'C', '']) {
        final map = buildWeldMap(scan, segs,
            spoolChoices: {check.spoolReview!.key: 's1'},
            sizeChoices: {check.sizeReviewKey!: id});
        final result = preview(scan, map);
        if (id == 'C' || id.isEmpty) {
          expect(result.pendingSizes, pending.pendingSizes);
          expect(result.toInsert.single.weldNo, 'W-018');
        } else {
          final entry = result.toInsert.first;
          expect(entry.weldNo, number ?? 'W-001');
          expect(entry.od, id == 'B' ? '88.9' : '114.3');
          expect(entry.t, id == 'B' ? '5.49' : '6.02');
          expect(entry.spool, 'SP-01');
          expect(result.omittedCount, 0);
          expect(
              preview(scan, map, saved: {'A', 'C'}).unlinked, [entry.weldNo]);
        }
      }
      final changed = planFromScan(scan,
          fitter: const ScanFitterInput(segmentWallMm: {'B': 4.8}));
      final stale = buildWeldMap(scan, changed.segments, sizeChoices: choices);
      expect(stale.first.needsSizeCheck, isTrue);
    }
  });

  test('the same DN with a different wall must not take the first wall', () {
    final scan = reducerSample();
    final segs = planFromScan(scan).segments;
    final ends = [
      for (final s in segs)
        PlannedSegment(
            sourceId: s.sourceId,
            seqNo: s.seqNo,
            start: s.start,
            end: s.end,
            proposedStops: s.proposedStops,
            dn: 80,
            diameterMm: 88.9,
            wallThicknessMm: s.sourceId == 'B' ? 5.49 : 3.05),
    ];
    expect(buildWeldMap(scan, ends).first.needsSizeCheck, isTrue);
  });

  test(
      'duplicate printed spool names cannot create a third spool or identical CUT labels',
      () {
    final scan = reducerSample(spool: 'SP-01', label2: 'SP-01');
    final parts = planFromScan(scan).segments;
    expect(parts.map((s) => s.label).toSet().length, 3);
    final welds = buildWeldMap(scan, parts);
    expect(welds.first.spoolReview!.options, unorderedEquals(['s1', 's2']));
    expect(welds.first.needsSpoolCheck, isTrue);
    final spools = buildSpools(scan, parts, welds);
    expect(spools.where((s) => s.id != null).map((s) => s.label).toSet().length,
        2);
  });
  test('a printed pipe alias must resolve uniquely before CUT can be saved',
      () {
    final scan = reducerSample(markA: 'SP-01', label2: 'SP-01');
    final plan = planFromScan(scan);
    expect(plan.gapsFor('A').any((g) => g.code == ScanIssueCode.spoolConflict),
        isTrue);
    final checked = planFromScan(scan,
        fitter: const ScanFitterInput(segmentSpool: {'A': 's1'}));
    expect(checked.gaps, isEmpty);
    expect(checked.segments.first.spoolId, 's1');
    final unique = planFromScan(reducerSample(markA: 'SP-01'));
    expect(unique.segments.first.spoolId, 's1');
    expect(unique.segments.first.label, 'SP-01/1');
  });
  test('a printed alias equal to another spool ID is still ambiguous', () {
    final scan = reducerSample(markA: 's1', label2: 's1', spool: 's1');
    final plan = planFromScan(scan);
    expect(plan.gapsFor('A').any((g) => g.code == ScanIssueCode.spoolConflict),
        isTrue);
    final welds = buildWeldMap(scan, plan.segments);
    expect(welds.first.needsSpoolCheck, isTrue);
    expect(welds.first.spoolReview!.options, unorderedEquals(['s1', 's2']));
  });
  Future<void> start(WidgetTester t, String name,
      {AiScanResult? reading}) async {
    t.view.physicalSize = const Size(1000, 2200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: reading ?? reducerSample(), suggestedName: name))));
    await t.pumpAndSettle();
    await hit(t, find.text('Spoiny (2)'));
  }

  testWidgets(
      'reused printed marks stay distinct in CUT and the journal preview',
      (t) async {
    await start(t, 'AMBIGUOUS',
        reading:
            reducerSample(markA: 'SP-01', spool: 'SP-01', label2: 'SP-01'));
    await hit(t, find.text('Cięcia (3)'));
    final confirm = keyOf('scan-apply-spool');
    await hit(t, keyOf('scan-spool-A'));
    expect(find.text('SP-01 [s1]'), findsOneWidget);
    expect(find.text('SP-01 [s2]'), findsOneWidget);
    expect(find.textContaining('DN 80 · CUT 586 mm'), findsOneWidget);
    expect(find.text('Brak innych przypisanych odcinków'), findsOneWidget);
    await hit(t, keyOf('scan-spool-choice-s1'));
    await hit(t, confirm);
    await hit(t, find.text('Spoiny (2)'));
    await hit(t, keyOf('scan-weld-spool-FW-017'));
    expect(keyOf('scan-spool-choice-SP-01'), findsNothing);
    await hit(t, keyOf('scan-spool-choice-s2'));
    await hit(t, confirm);
    await hit(t, keyOf('scan-weld-size-FW-017'));
    await hit(t, keyOf('scan-size-choice-B'));
    await hit(t, keyOf('scan-apply-size'));
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    expect(find.textContaining('FW-017 · SP-01 [s2] · DN 80'), findsOneWidget);
    await tapAndWait(t, find.text('Wróć'), keyOf('scan-weld-size-FW-017'));
  });

  testWidgets(
      'compare sizes, cancel, change the choice and reopen the saved CUT and weld journal',
      (t) async {
    const name = 'TEST-MIX-01';
    await start(t, name);
    final edit = keyOf('scan-weld-size-FW-017');
    final confirm = keyOf('scan-apply-size');
    final save = find.text('Zapisz ze spoinami');
    expect(find.text('Spoiny do sprawdzenia · 1'), findsOneWidget);
    await tapAndWait(t, save, find.text('Zapisać projekt?'));
    expect(find.textContaining('Pominięto bez wyboru wymiarów · FW-017'),
        findsOneWidget);
    await tapAndWait(t, find.text('Wróć'), edit);
    await hit(t, edit);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-size-choice-A'));
    await hit(t, find.text('Anuluj'));
    await hit(t, find.text('Spoole'));
    await hit(t, keyOf('scan-spools-size-FW-017'));
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-size-choice-A'));
    await hit(t, confirm);
    await hit(t, find.text('Spoiny (2)'));
    expect(find.textContaining('OD 114.3 × 6.02'), findsOneWidget);
    await hit(t, edit);
    await hit(t, keyOf('scan-size-choice-B'));
    await hit(t, confirm);
    expect(find.textContaining('OD 88.9 × 5.49'), findsNWidgets(2));
    await tapAndWait(t, save, find.text('Zapisać projekt?'));
    expect(
        find.textContaining('FW-017 · SP-02 · DN 80 · Ø 88.9 mm · t 5.49 mm'),
        findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == name);
      final cuts = await SegmentDao().listForProject(project.id);
      expect(
          cuts.map((s) => (s.label, s.cutMm, s.diameterMm, s.wallThicknessMm)),
          unorderedEquals([
            ('SP-01/1', 1000, 114.3, 6.02),
            ('SP-02/1', 586, 88.9, 5.49),
            ('SP-02/2', 286, 88.9, 5.49)
          ]));
      final rows = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == project.id)
          .map(weldJournalRecordOf)
          .toList();
      expect(rows.length, 2);
      final joint = rows.singleWhere((e) => e.weldNo == 'FW-017');
      expect((joint.od, joint.t, joint.spool), ('88.9', '5.49', 'SP-02'));
      final csv = buildWeldJournalCsv(rows);
      expect(csv, contains('DN80'));
      expect(csv, isNot(contains('114.3')));
    });
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });
  testWidgets('changing account clears the pending dimensions', (t) async {
    final old = AccountService.instance;
    final client = MockClient((_) async =>
        http.Response('{"account":{"id":"qa-other"},"token":"fixture"}', 200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    await t.runAsync(guest.load);

    await start(t, 'TEST-MIX-02');
    await hit(t, keyOf('scan-weld-size-FW-017'));
    await hit(t, keyOf('scan-size-choice-A'));
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
    });
    await t.pumpAndSettle();
    expect(keyOf('scan-apply-size'), findsNothing);
    expect(find.textContaining('FW-017'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
}
