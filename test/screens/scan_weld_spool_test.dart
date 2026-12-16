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
import 'scan_header_review_test.dart' show spoolSample;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult jointSample({List<AiWeld>? joints}) {
  final b = spoolSample(skewOnly: true);
  return AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: b.titleBlock,
      components: b.components,
      spools: b.spools,
      segments: b.segments,
      weldMarks: joints ??
          [
            AiWeld(
                id: 'F1',
                number: 'FW-017',
                betweenIds: ['C', 'E2'],
                spoolId: 's1',
                location: 'field',
                jointType: 'BW',
                confidence: AiConfidence.high),
            AiWeld(
                id: 'J1',
                number: 'W-018',
                betweenIds: ['A', 'E1'],
                location: 'shop',
                jointType: 'BW',
                confidence: AiConfidence.high)
          ]);
}

List<PlannedSegment> pipes(AiScanResult scan, [String choice = 's2']) =>
    planFromScan(scan, fitter: ScanFitterInput(segmentSpool: {'A+B+C': choice}))
        .segments;

WeldJournalImport journal(AiScanResult scan, List<PlannedWeld> welds) =>
    weldJournalEntries(
        welds: welds,
        scan: scan,
        projectId: 'id',
        projectName: 'P',
        savedSegmentIds: const {'A+B+C'},
        existing: const [],
        newId: () => 'id',
        spoolLabels: {for (final s in scan.spools) s.id: s.display});

Future<void> openWelds(WidgetTester t, String name) async {
  t.view.physicalSize = const Size(1000, 2200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: ScanReviewScreen(scan: jointSample(), suggestedName: name))));
  await t.pumpAndSettle();
  await hit(t, keyOf('scan-spool-A+B+C'));
  await hit(t, keyOf('scan-spool-choice-s2'));
  await hit(t, keyOf('scan-apply-spool'));
  await hit(t, find.text('Spoiny (2)'));
}

Future<void> tapAndWait(
    WidgetTester t, Finder target, Finder destination) async {
  await t.runAsync(() async {
    await t.tap(target);
    await t.pump();
    await Future<void>.delayed(const Duration(milliseconds: 120));
  });
  for (var i = 0; i < 30 && destination.evaluate().isEmpty; i++) {
    await flushTestDatabase(t);
    await t.pump(const Duration(milliseconds: 80));
  }
  for (var n = 0; n < 6; n++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(destination, findsOneWidget);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'do not silently assign a weld to a different spool than the reviewed pipe',
      () {
    final scan = jointSample();
    final segs = pipes(scan);
    expect(segs.single.label, 'SP-02/1');
    expect(segs.single.cutMm, 1446);
    final welds = buildWeldMap(scan, segs);
    expect(welds.first.spoolId, isNull);
    expect(welds.last.spoolId, 's2');
    expect(journal(scan, welds).toInsert.single.weldNo, 'W-018');
  });

  test(
      'only valid answers for this exact weld can override a conflicting reading',
      () {
    final scan = jointSample();
    final segs = pipes(scan);
    final raw = buildWeldMap(scan, segs);
    final key = raw.first.spoolReview!.key;
    for (final choice in ['s1', 's2', 'x']) {
      final welds = buildWeldMap(scan, segs, spoolChoices: {key: choice});
      final result = journal(scan, welds);
      if (choice == 'x') {
        expect(result.pendingSpools, ['FW-017']);
        expect(result.omittedCount, 1);
        continue;
      }
      expect(result.toInsert.first.spool, choice == 's2' ? 'SP-02' : 'SP-01');
      expect(result.toInsert.last.spool, 'SP-02');
      expect(result.toInsert.first.weldType, isEmpty);
      expect(welds.first.needsSpoolCheck, isFalse);
      final groups = buildSpools(scan, segs, welds);
      expect(groups.singleWhere((s) => s.id == choice).welds.first.number,
          'FW-017');
    }
    final another = jointSample(joints: [
      AiWeld(id: 'F1', number: 'FW-019', betweenIds: ['C', 'E2'], spoolId: 's1')
    ]);
    expect(
        buildWeldMap(another, segs, spoolChoices: {key: 's2'})
            .single
            .needsSpoolCheck,
        isTrue);
    final same = jointSample(joints: [
      AiWeld(
          id: 'F1', number: 'FW-017', betweenIds: ['C', 'E2'], spoolId: 'SP-02')
    ]);
    final normalized = buildWeldMap(same, segs).single;
    expect(normalized.spoolId, 's2');
    expect(normalized.spoolReview, isNull);
  });
  test('field joint across two spools does not inherit the first pipe by order',
      () {
    for (final ids in [
      ['X', 'Y'],
      ['Y', 'X']
    ]) {
      final scan = jointSample(
          joints: [AiWeld(id: 'f', location: 'field', betweenIds: ids)]);
      final pipe = pipes(scan).single;
      final parts = [
        for (final id in ['X', 'Y'])
          PlannedSegment(
              sourceId: id,
              seqNo: id == 'X' ? 1 : 2,
              start: pipe.start,
              end: pipe.end,
              proposedStops: pipe.proposedStops,
              spoolId: id == 'X' ? 's1' : 's2')
      ];
      final w = buildWeldMap(scan, parts).single;
      expect(w.numberAssigned, isTrue);
      expect(w.needsSpoolCheck, isTrue);
      expect(w.spoolReview!.options, unorderedEquals(['s1', 's2']));
      final chosen =
          buildWeldMap(scan, parts, spoolChoices: {w.spoolReview!.key: 's1'})
              .single;
      expect(chosen.spoolId, 's1');
    }
  });
  testWidgets(
      'review spool on a merged main, cancel, change, save CUT and reopen the journal',
      (t) async {
    const name = 'WELD-SPOOL-01';
    await openWelds(t, name);
    final save = find.text('Zapisz ze spoinami');
    final edit = keyOf('scan-weld-spool-FW-017');
    final confirm = keyOf('scan-apply-spool');
    await tapAndWait(t, save, find.text('Zapisać projekt?'));
    expect(find.text('Pominięto bez wyboru spoolu · FW-017'), findsOneWidget);
    expect(find.text('W-018 · SP-02'), findsOneWidget);
    await tapAndWait(t, find.text('Wróć'), edit);
    await hit(t, edit);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-spool-choice-s2'));
    await hit(t, find.text('Anuluj'));
    await hit(t, find.text('Spoole'));
    expect(save, findsOneWidget);
    expect(find.text('Spoiny do sprawdzenia · 1'), findsOneWidget);
    await hit(t, find.text('Wybierz spool spoiny FW-017'));
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-spool-choice-s2'));
    await hit(t, confirm);
    expect(find.text('SP-02'), findsOneWidget);
    expect(find.text('Spoiny: FW-017 (FW), W-018'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    expect(find.textContaining('spool s2'), findsNothing);
    expect(find.textContaining('spool SP-02'), findsNWidgets(2));
    await tapAndWait(t, save, find.text('Zapisać projekt?'));
    expect(find.textContaining('FW-017 · SP-02'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == name);
      final part = (await SegmentDao().listForProject(p.id)).single;
      expect(part.cutMm, 1446);
      expect(part.spoolId, 'SP-02');
      expect(part.label, 'SP-02/1');
      final rows = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .map(weldJournalRecordOf)
          .toList();
      expect(rows.map((e) => e.spool), ['SP-02', 'SP-02']);
      final csv = buildWeldJournalCsv(rows);
      expect('SP-02'.allMatches(csv).length, 2);
      expect(csv, isNot(contains('MANUAL')));
    });
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });
  testWidgets(
      'revisiting a changed pipe discards a stale answer and changing account closes the picker',
      (t) async {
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
    await openWelds(t, 'WELD-SPOOL-02');
    final edit = keyOf('scan-weld-spool-FW-017');
    final confirm = keyOf('scan-apply-spool');
    await hit(t, edit);
    await hit(t, keyOf('scan-spool-choice-s2'));
    await hit(t, confirm);
    await hit(t, find.text('Cięcia (1)'));
    for (final choice in ['s1', 's2']) {
      await hit(t, keyOf('scan-spool-A+B+C'));
      await hit(t, keyOf('scan-spool-choice-$choice'));
      await hit(t, confirm);
    }
    await hit(t, find.text('Spoiny (2)'));
    await hit(t, edit);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-spool-choice-s2'));
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
    });
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(find.textContaining('FW-017'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
}
