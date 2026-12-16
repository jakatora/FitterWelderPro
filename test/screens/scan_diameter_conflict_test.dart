import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import 'scan_archive_cuts_test.dart' show openDraft;
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult conflictSheet(
    {String title = 'DN100-P-4',
    int? size = 50,
    bool extra = false,
    bool reverse = false}) {
  final runs = [
    AiSegment(
        id: 'span',
        fromId: 'a',
        toId: 'b',
        dn: size,
        dimensionMm: 1200,
        confidence: AiConfidence.high),
    if (extra)
      AiSegment(id: 'other', dimensionMm: 800, confidence: AiConfidence.high),
  ];
  return AiScanResult(
      sizeNotation: 'DN',
      titleBlock:
          AiTitleBlock(lineNumber: title, schedule: '40', material: 'A106'),
      components: [
        for (final id in ['a', 'b'])
          AiComponent(id: id, type: 'elbow90', confidence: AiConfidence.high)
      ],
      segments: reverse ? runs.reversed.toList() : runs);
}

AiScanResult mixedLine({bool reverse = false, bool separate = false}) {
  final runs = [
    AiSegment(
        id: 'left',
        toId: 'a',
        dn: 50,
        dimensionMm: 500,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'span',
        fromId: 'a',
        toId: 'b',
        dn: 80,
        dimensionMm: 1200,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'right',
        fromId: 'b',
        dn: 100,
        dimensionMm: 600,
        confidence: AiConfidence.high),
    if (separate)
      AiSegment(
          id: 'other',
          dn: 150,
          dimensionMm: 800,
          confidence: AiConfidence.high),
  ];
  return conflictSheet(title: 'CW-21')
      .copyWith(segments: reverse ? runs.reversed.toList() : runs);
}

AiScanResult headerFromBom({bool missingWall = false}) {
  final base = conflictSheet();
  return AiScanResult(
    sizeNotation: 'DN',
    titleBlock: AiTitleBlock(lineNumber: 'DN100-S-04'),
    segments: base.segments,
    components: base.components,
    billOfMaterials: [
      AiBomItem(
          item: '1',
          description: 'PIPE',
          size: 'DN100',
          schedule: '40',
          material: 'A106'),
      AiBomItem(
          item: '2',
          description: 'PIPE',
          size: 'DN50',
          schedule: missingWall ? null : '80',
          material: 'A312 TP316L'),
    ],
  );
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('a prefilled header must not silently change both elbow takeouts', () {
    for (final title in ['DN100-P-4', 'NPS 4']) {
      for (final od in [null, 114.3]) {
        final plan = planFromScan(conflictSheet(title: title),
            diameterMm: od, gapMm: 1.5);
        expect(
            plan.gapsFor('span').where(
                (g) => g.blocking && g.code == ScanIssueCode.diameterConflict),
            hasLength(1));
        final run = plan.segments.single;
        expect(run.cutMm, isNull);
        expect(run.withStops(run.proposedStops).cutMm, isNull);
        expect(run.isComplete, isFalse);
        expect(
            segmentRowFor(run,
                id: 'x',
                projectId: 'p',
                diameterMm: 114.3,
                wallThicknessMm: 6.02,
                nowMs: 11),
            isNull);
      }
    }
  });
  test('an explicit size selection resolves the whole pipe including both ends',
      () {
    for (final (dn, od, wall, bend) in [
      (50, 60.3, 3.91, 76),
      (100, 114.3, 6.02, 152)
    ]) {
      final plan = planFromScan(conflictSheet(),
          diameterMm: 114.3,
          gapMm: 1.5,
          fitter: ScanFitterInput(segmentDn: {'span': dn}));
      final run = plan.segments.single;
      expect(plan.gapsFor('span'), isEmpty);
      expect(run.diameterMm, od);
      expect(run.wallThicknessMm, wall);
      expect(run.cutMm, 1200 - 2 * bend - 3);
    }
  });
  test(
      'initial order of disconnected pieces cannot mask a conflict or resize the other piece',
      () {
    for (final reverse in [true, false]) {
      final plan = planFromScan(conflictSheet(extra: true, reverse: reverse),
          diameterMm: 114.3);
      final other = plan.segments.singleWhere((s) => s.sourceId == 'other');
      expect(other.dn, 100);
      expect(
          plan
              .gapsFor('other')
              .where((g) => g.code == ScanIssueCode.diameterConflict),
          isEmpty);
      expect(
          plan
              .gapsFor('span')
              .any((g) => g.code == ScanIssueCode.diameterConflict),
          isTrue);
    }
  });
  test(
      'a serial number is not a conflicting DN and an unmarked pipe can use the header',
      () {
    for (final scan in [
      conflictSheet(title: 'CW-100'),
      conflictSheet(size: null),
      conflictSheet(size: 100)
    ]) {
      expect(planFromScan(scan).gapsFor('span'), isEmpty);
    }
  });
  test(
      'three conflicting marks across two elbows must not produce separate cuts',
      () {
    for (final reverse in [true, false]) {
      final scan = mixedLine(reverse: reverse, separate: true);
      for (final values in [
        <String, int>{},
        {'span': 50, 'right': 100}
      ]) {
        final plan =
            planFromScan(scan, fitter: ScanFitterInput(segmentDn: values));
        final other = plan.segments.singleWhere((s) => s.sourceId == 'other');
        expect(other.dn, 150);
        expect(other.cutMm, 800);
        for (final s in plan.segments.where((s) => s != other)) {
          expect(s.cutMm, isNull, reason: 'unexpected CUT for ${s.sourceId}');
          expect(s.dn, isNull);
          expect(s.dnConflict, isNotNull);
          expect(plan.gapsFor(s.sourceId).single.code,
              ScanIssueCode.diameterConflict);
        }
      }
      final fixed = planFromScan(scan,
          fitter: const ScanFitterInput(segmentDn: {'left': 50}));
      expect({for (final s in fixed.segments) s.sourceId: s.cutMm},
          {'left': 424, 'span': 1048, 'right': 524, 'other': 800});
    }
  });
  test(
      'an unmarked disconnected pipe never inherits one of the disputed readings',
      () {
    for (final reverse in [true, false]) {
      final mixed = mixedLine(reverse: reverse);
      final scan = mixed.copyWith(segments: [
        ...mixed.segments,
        AiSegment(id: 'loose', dimensionMm: 730, confidence: AiConfidence.high),
      ]);
      for (final choices in [
        <String, int>{},
        {'span': 80}
      ]) {
        final check = planFromScan(scan,
            diameterMm: 60.3,
            wallThicknessMm: 3.91,
            fitter: ScanFitterInput(segmentDn: choices));
        expect(check.gapsFor('loose').map((g) => g.code),
            contains(ScanIssueCode.missingSegmentDiameter));
        final fixed = planFromScan(scan,
            diameterMm: 60.3,
            wallThicknessMm: 3.91,
            fitter: ScanFitterInput(segmentDn: {...choices, 'loose': 100}));
        final pipe = fixed.segments.singleWhere((s) => s.sourceId == 'loose');
        expect(pipe.dn, 100);
        expect(pipe.diameterMm, 114.3);
        expect(pipe.cutMm, 730);
      }
    }
  });
  test('a size decision belongs to the whole connected run', () {
    final scan = conflictSheet().copyWith(segments: [
      AiSegment(
          id: 'left',
          toId: 'a',
          dimensionMm: 500,
          dn: 50,
          confidence: AiConfidence.high),
      AiSegment(
          id: 'right',
          fromId: 'a',
          toId: 'b',
          dimensionMm: 1000,
          confidence: AiConfidence.high)
    ]);
    final before = planFromScan(scan, diameterMm: 114.3);
    for (final s in before.segments) {
      expect(s.cutMm, isNull);
      expect(s.dnConflict?.heading, 100);
      expect(s.dnConflict?.runs, [50]);
    }
    final after = planFromScan(scan,
        diameterMm: 114.3,
        fitter: const ScanFitterInput(segmentDn: {'right': 50}));
    expect(after.segments.map((e) => e.dn), [50, 50]);
    expect(after.segments.map((e) => e.cutMm), [500 - 76, 1000 - 2 * 76]);
  });
  testWidgets(
      'choose one shared size, reopen, undo and resolve from a different end',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 3800);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'QA-zone-choice', envelopeJson: '{}', createdAt: 5749);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: mixedLine());
    expect(find.text('Sprawdź typ elementu'), findsNWidgets(6));
    await hit(t, keyOf('scan-zone-size-left'));
    for (final dn in [50, 80, 100]) {
      expect(find.text('DN$dn'), findsOneWidget);
    }
    await hit(t, find.text('DN50'));
    await settleStorage(t);
    await openDraft(t, row, scan: mixedLine());
    for (final cut in [424, 1048, 524]) {
      expect(find.textContaining('CUT $cut.0'), findsWidgets);
    }
    await hit(t, keyOf('scan-size-left'));
    await hit(t, keyOf('scan-restore-dn'));
    await settleStorage(t);
    expect(find.text('Sprawdź typ elementu'), findsNWidgets(6));
    await hit(t, keyOf('scan-size-right'));
    await hit(t, find.text('DN100'));
    await settleStorage(t);
    await openDraft(t, row, scan: mixedLine());
    for (final cut in [348, 896, 448]) {
      expect(find.textContaining('CUT $cut.0'), findsWidgets);
    }
    await t.runAsync(() async {
      await t.tap(find.text('Zapisz projekt'));
    });
    for (int i = 0; i < 30; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
      if (find.text('Lista cięć').evaluate().isNotEmpty) break;
    }
    await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      final saved = await SegmentDao().listForProject(project.id);
      expect(saved.map((s) => s.cutMm), unorderedEquals([348, 896, 448]));
      expect(saved.map((s) => s.diameterMm), everyElement(114.3));
      expect(saved.map((s) => s.wallThicknessMm), everyElement(6.02));
      expect(project.diameterMm, 114.3);
      expect(project.currentDiameterMm, 114.3);
      expect(project.wallThicknessMm, 6.02);
      for (final en in [true, false]) {
        final csv = buildCutListCsv(
            projectName: row.id,
            materialGroup: project.materialGroup,
            stockLengthMm: project.stockLengthMm,
            sawKerfMm: project.sawKerfMm,
            english: en,
            segments: saved,
            identity: project.identity);
        final data = csv
            .trim()
            .split('\n')
            .where((line) => !line.startsWith('#'))
            .skip(1)
            .map((line) => line.split(';'));
        expect(data.map((r) => double.parse(r[4])), everyElement(114.3));
        expect(data.map((r) => double.parse(r[5])), everyElement(6.02));
        expect(data.map((r) => double.parse(r[8])),
            unorderedEquals([348, 896, 448]));
      }
    });
    await settleStorage(t);
  });
  testWidgets(
      'a missing reduction can be corrected instead of forcing the same size',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 3800);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'QA-zone-reducer', envelopeJson: '{}', createdAt: 5750);
    final scan = mixedLine();
    final two = scan.copyWith(segments: scan.segments.take(2).toList());
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: two);
    expect(keyOf('scan-zone-size-left'), findsOneWidget);
    await hit(t, keyOf('scan-end-left-end'));
    expect(find.text('Wpisz take-out od osi do końca'), findsNothing);
    await hit(t, find.text('Redukcja').last);
    await hit(t, keyOf('scan-confirm-shared'));
    await settleStorage(t);
    await openDraft(t, row, scan: two);
    expect(keyOf('scan-zone-size-left'), findsNothing);
    expect(find.textContaining('DN50 · OD 60.3'), findsWidgets);
    expect(find.textContaining('DN80 · OD 88.9'), findsWidgets);
    expect(find.textContaining('Redukcja'), findsWidgets);
    await settleStorage(t);
  });
  for (final mode in [
    'auto',
    'two zones',
    'manual',
    'no schedule',
    'material'
  ]) {
    testWidgets('shared size project defaults and undo — $mode', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1000, 3400);
      addTearDown(t.view.reset);
      final row = IsoScanRecord(
          id: 'QA-choose-$mode', envelopeJson: '{}', createdAt: 5752);
      final scan = mode == 'two zones'
          ? conflictSheet(extra: true)
          : headerFromBom(missingWall: mode == 'no schedule');
      await t.runAsync(() => IsoScanDao().insert(row));
      Future<void> reopen() => openDraft(t, row, scan: scan);
      final od = find.widgetWithText(TextField, 'Średnica OD (mm)');
      final wall = find.widgetWithText(TextField, 'Ścianka (mm)');
      String value(Finder f) => t.widget<TextField>(f).controller!.text;
      bool selected(String name) =>
          t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, name)).selected;
      await reopen();
      expect(value(od), '114.3');
      expect(value(wall), '6.02');
      if (mode == 'manual') {
        await t.enterText(wall, '5,7');
        await settleStorage(t);
        await reopen();
      }
      if (mode == 'material') {
        await hit(t, find.text('CS — węglowa'));
        await settleStorage(t);
        await reopen();
      }
      await hit(t, keyOf('scan-size-span'));
      final update = mode != 'manual' && mode != 'two zones';
      expect(find.textContaining('domyślny rozmiar projektu'),
          update ? findsOneWidget : findsNothing);
      await hit(t, find.text('DN50'));
      await settleStorage(t);
      await reopen();
      expect(value(od), update ? '60.3' : '114.3');
      expect(
          value(wall),
          mode == 'manual'
              ? '5,7'
              : !update
                  ? '6.02'
                  : mode == 'no schedule'
                      ? ''
                      : '5.54');
      expect(selected('SS — nierdzewna'), update && mode != 'material');
      if (mode == 'no schedule') {
        expect(find.text('wpisz wartość'), findsWidgets);
      }
      await hit(t, keyOf('scan-size-span'));
      await hit(t, keyOf('scan-restore-dn'));
      await settleStorage(t);
      await reopen();
      expect(value(od), '114.3');
      expect(value(wall), mode == 'manual' ? '5,7' : '6.02');
      expect(selected('CS — węglowa'), true);
      expect(find.textContaining('CUT 1048.0'), findsNothing);
      await settleStorage(t);
    });
  }
  testWidgets('a deliberate DN survives reopening and reaches the saved cut',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2500);
    addTearDown(t.view.reset);
    const row =
        IsoScanRecord(id: 'QA-checked-dn', envelopeJson: '{}', createdAt: 5743);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: conflictSheet());
    expect(find.textContaining('CUT 896.0'), findsNothing);
    expect(find.textContaining('DN100'), findsWidgets);
    expect(find.textContaining('DN50'), findsWidgets);
    expect(find.text('Najpierw wybierz DN'), findsNWidgets(2));
    await hit(t, keyOf('scan-end-span-start'));
    expect(find.text('Na odcinku'), findsOneWidget);
    expect(find.text('W numerze linii'), findsOneWidget);
    await hit(t, find.text('DN50'));
    await settleStorage(t);
    await openDraft(t, row, scan: conflictSheet());
    expect(find.textContaining('CUT 1048.0'), findsWidgets);
    await t.runAsync(() async {
      await t.tap(find.text('Zapisz projekt'));
    });
    for (int i = 0; i < 30; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
      if (find.text('Lista cięć').evaluate().isNotEmpty) break;
    }
    final saved = await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      return (await SegmentDao().listForProject(project.id)).single;
    });
    final p = await t.runAsync(() async =>
        (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id));
    expect(p!.diameterMm, 60.3);
    expect(p.currentDiameterMm, 60.3);
    expect(p.wallThicknessMm, 3.91);
    expect(p.lineNo, 'DN100-P-4');
    expect(saved!.wallThicknessMm, 3.91);
    expect(saved.diameterMm, 60.3);
    expect(saved.isoMm, 1200);
    expect(saved.cutMm, 1048);
    await settleStorage(t);
  });
}
