import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_weld_numbers.dart';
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

import 'scan_weld_diameter_test.dart' show reducerSample, preview;

AiScanResult duplicateSample() {
  final s = reducerSample();
  return AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: s.titleBlock,
      components: s.components,
      segments: s.segments,
      spools: s.spools,
      weldMarks: [
        AiWeld(
            id: 'F1',
            number: 'FW-017',
            betweenIds: ['B', 'R1'],
            location: 'field',
            jointType: 'BW',
            confidence: AiConfidence.high),
        AiWeld(
            id: 'F2',
            number: ' fw-017 ',
            betweenIds: ['E1', 'C'],
            location: 'shop',
            jointType: 'BW',
            confidence: AiConfidence.high)
      ]);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<void> start(WidgetTester t, String name,
      {AiScanResult? reading}) async {
    t.view.physicalSize = const Size(1000, 2200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: reading ?? duplicateSample(), suggestedName: name))));
    await t.pumpAndSettle();
    await hit(t, find.text('Spoiny (2)'));
  }

  final edit = keyOf('scan-weld-numbers-FW-017');
  final confirm = keyOf('scan-apply-numbers');
  final field = keyOf('scan-number-1');
  final save = find.text('Zapisz ze spoinami');
  final dialog = find.text('Zapisać projekt?');

  test('only accept unique numbers from the reviewed group and current runs',
      () {
    final scan = duplicateSample();
    final raw = buildWeldMap(scan, planFromScan(scan).segments);
    final input = [...raw, raw.first.withNumber('W-019')];
    final check = ScanWeldNumbers(input, {});
    expect(check.active.where(check.pending), hasLength(2));
    final g = check.groups.single;
    NumberIssue? issue(WeldNumbers values) =>
        g.validate(values, check.reservedFor(g));
    expect(issue(['FW-017', ' fw-017 ']), NumberIssue.duplicate);
    expect(issue([null, null]), NumberIssue.missing);
    expect(issue(['', 'W-018']), NumberIssue.missing);
    expect(issue(['FW-017', ' w-019 ']), NumberIssue.reserved);
    expect(issue(['FW-017', '=2+2']), NumberIssue.invalid);
    expect(issue(['FW-017', null]), isNull);
    final edits = {
      g.id: ['FW-017', ' W-018 ']
    };
    final result = ScanWeldNumbers(input, edits);
    expect(result.active.map((w) => w.number), ['FW-017', 'W-018', 'W-019']);
    expect(result.active.where(result.pending), isEmpty);
    expect(ScanWeldNumbers(input.reversed.toList(), edits).choices, isEmpty);
    expect(
        ScanWeldNumbers([...raw, raw.first.withNumber('W-018')], edits).choices,
        isEmpty);
    expect(preview(scan, result.active, saved: {'B'}).unlinked, ['W-018']);
    final prior = preview(scan, result.active).toInsert;
    final again = weldJournalEntries(
        scan: scan,
        welds: result.active,
        existing: prior,
        projectId: 'id2',
        projectName: 'P',
        savedSegmentIds: {'B', 'C'},
        newId: () => 'id2');
    expect(again.skipped, ['FW-017', 'W-018', 'W-019']);
    expect(again.toInsert, isEmpty);
    expect(raw.last.number, 'fw-017');
    expect(scan.weldMarks.last.number, ' fw-017 ');
  });

  test('number edits do not resolve missing dimensions, spools or change NDE',
      () {
    final scan = reducerSample(spool: null);
    final segs = planFromScan(scan).segments;
    final raw = buildWeldMap(scan, segs);
    const second = PlannedWeld(
        number: 'fw-017',
        source: WeldSource.drawing,
        segmentIds: ['C'],
        location: 'shop',
        jointType: 'BW',
        nde: 'RT',
        pwht: true,
        position: '6G',
        confidence: AiConfidence.low);
    final pending = ScanWeldNumbers([raw.first, second], {});
    final id = pending.groups.single.id;
    final edits = {
      id: ['FW-017', 'W-018']
    };
    final fixed = ScanWeldNumbers([raw.first, second], edits);
    expect(fixed.active.where(fixed.pending), hasLength(1));
    expect(preview(scan, fixed.active).omittedCount, 1);
    expect(fixed.active.last.needsNumberCheck, isFalse);
    final checked = buildWeldMap(scan, segs,
        sizeChoices: {raw.first.sizeReviewKey!: 'B'},
        spoolChoices: {raw.first.spoolReview!.key: 's2'});
    final finalMap = ScanWeldNumbers([checked.first, second], edits);
    expect(finalMap.active.where(finalMap.pending), isEmpty);
    final journal = preview(scan, finalMap.active);
    expect(journal.toInsert.first.spool, 'SP-02');
    expect(journal.toInsert.first.od, '88.9');
    expect(journal.toInsert.last.position, '6G');
    expect(journal.toInsert.last.ndt, isNotEmpty);
    expect(journal.toInsert.last.pwhtRequired, isTrue);
  });

  testWidgets(
      'a repeated mark may be omitted and restored, without altering the source',
      (t) async {
    await start(t, 'NUM-1');
    expect(find.text('Spoiny do sprawdzenia · 2'), findsOneWidget);
    await tapAndWait(t, save, dialog);
    expect(find.textContaining('Powtórzone numery · FW-017, fw-017'),
        findsOneWidget);
    await tapAndWait(t, find.text('Wróć'), edit);
    await hit(t, edit);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await t.enterText(field, 'W-018');
    await hit(t, find.text('Anuluj'));
    await hit(t, find.text('Spoole'));
    await hit(t, keyOf('scan-spools-numbers-FW-017'));
    expect(t.widget<TextField>(field).controller!.text, 'fw-017');
    await hit(t, keyOf('scan-omit-1'));
    await hit(t, keyOf('scan-omit-0'));
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await hit(t, keyOf('scan-omit-0'));
    await hit(t, confirm);
    await hit(t, find.text('Spoiny (1)'));
    await tapAndWait(t, save, dialog);
    expect(find.textContaining('Pominięto ręcznie · fw-017 · SP-02/2'),
        findsOneWidget);
    expect(find.textContaining('Pominięte spoiny · 1'), findsOneWidget);
    expect(find.textContaining('FW-017 · SP-02/1'), findsOneWidget);
    await tapAndWait(t, find.text('Wróć'), edit);
    await hit(t, edit);
    await hit(t, keyOf('scan-reset-numbers'));
    expect(find.text('Spoiny do sprawdzenia · 2'), findsOneWidget);
    await hit(t, edit);
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await t.enterText(field, ' W-018 ');
    await hit(t, confirm);
    expect(find.text('Spoiny (2)'), findsOneWidget);
    await tapAndWait(t, save, dialog);
    expect(
        find.textContaining('W-018 (odczyt fw-017) · SP-02/2'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == 'NUM-1');
      final cuts = await SegmentDao().listForProject(p.id);
      expect(cuts.map((s) => s.cutMm), unorderedEquals([1000, 586, 286]));
      final rows = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .toList();
      expect(rows.map((e) => e.weldNo), unorderedEquals(['W-018', 'FW-017']));
      expect(rows.singleWhere((e) => e.weldNo == 'W-018').notes,
          contains('odczyt fw-017, po korekcie W-018'));
      final csv = buildWeldJournalCsv(rows.map(weldJournalRecordOf).toList());
      expect(csv, contains('W-018'));
    });
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });
  testWidgets('changing account clears the pending weld corrections',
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

    await start(t, 'TEST-MIX-02');
    await hit(t, edit);
    await t.enterText(field, 'PRIVATE-99');
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
    });
    await t.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(find.text('PRIVATE-99'), findsNothing);
    expect(find.textContaining('FW-017'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
}
