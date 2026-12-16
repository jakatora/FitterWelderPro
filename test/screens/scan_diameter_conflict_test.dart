import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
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
      expect(s.dnConflict, (heading: 100, run: 50));
    }
    final after = planFromScan(scan,
        diameterMm: 114.3,
        fitter: const ScanFitterInput(segmentDn: {'right': 50}));
    expect(after.segments.map((e) => e.dn), [50, 50]);
    expect(after.segments.map((e) => e.cutMm), [500 - 76, 1000 - 2 * 76]);
  });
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
    expect(saved!.wallThicknessMm, 3.91);
    expect(saved.diameterMm, 60.3);
    expect(saved.isoMm, 1200);
    expect(saved.cutMm, 1048);
    await settleStorage(t);
  });
}
