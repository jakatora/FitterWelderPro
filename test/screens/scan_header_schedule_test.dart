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
import 'scan_header_review_test.dart' show headerSample;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult headerSchedules(
    {bool reversed = false,
    String? first = 'SCH 40',
    String? middle,
    String? last = '80'}) {
  final base = headerSample(three: true, reversed: reversed);
  return base.copyWith(segments: [
    base.segments[0].copyWith(schedule: first),
    base.segments[1].copyWith(schedule: middle),
    base.segments[2].copyWith(schedule: last),
  ]);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('check all three spans of one pipe before committing its wall', () {
    for (final reversed in [false, true]) {
      for (final scan in [
        headerSchedules(reversed: reversed),
        headerSchedules(reversed: reversed, middle: '?', last: '40'),
        headerSchedules(
            reversed: reversed, first: null, middle: 'SCH 80', last: '40'),
      ]) {
        final blocked = planFromScan(scan, gapMm: 1.5);
        final pipe = blocked.segments.single;
        expect(pipe.sourceParts, ['A', 'B', 'C']);
        expect(pipe.wallThicknessMm, isNull);
        expect(pipe.isComplete, isFalse);
        expect(blocked.gapsFor(pipe.sourceId).single.code,
            ScanIssueCode.missingSegmentWall);
        expect(
            segmentRowFor(pipe,
                id: 's',
                projectId: 'p',
                diameterMm: 114.3,
                wallThicknessMm: 3.05,
                nowMs: 12),
            isNull);
        final corrected = planFromScan(scan,
            gapMm: 1.5,
            fitter: const ScanFitterInput(segmentWallMm: {'A+B+C': 4.2}));
        expect(corrected.gaps, isEmpty);
        expect(corrected.segments.single.wallThicknessMm, 4.2);
        expect(corrected.segments.single.cutMm,
            800 + 254 + 450 - 2 * 152 - 2 * 1.5);
      }
    }
  });
  test(
      'equivalent schedules, a single legible series or a blank header remain usable',
      () {
    for (final scan in [
      headerSchedules(first: 'S10', middle: 'SCH 10S', last: '10s'),
      headerSchedules(first: null, middle: 'SCH 10S', last: null),
      headerSchedules(first: null, middle: null, last: null),
    ]) {
      final plan = planFromScan(scan);
      expect(plan.gaps, isEmpty);
      expect(plan.segments.single.wallThicknessMm, 3.05);
    }
  });
  testWidgets(
      'the measured header wall survives closing review and reaches the single saved cut',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2500);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'QA-merged-wall', envelopeJson: '{}', createdAt: 5742);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: headerSchedules());
    expect(find.textContaining('SCH 40'), findsWidgets);
    expect(find.textContaining('SCH 80'), findsWidgets);
    await hit(t, keyOf('scan-size-A+B+C'));
    await hit(t, keyOf('scan-set-wall'));
    await t.enterText(find.byType(TextField).last, '4,2');
    await hit(t, find.text('Zapisz'));
    await settleStorage(t);
    await openDraft(t, row, scan: headerSchedules());
    expect(find.textContaining('4.2'), findsWidgets);
    expect(find.textContaining('SCH 80'), findsNothing);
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
    expect(saved!.wallThicknessMm, 4.2);
    expect(saved.isoMm, 1504);
    expect(saved.cutMm, 1200);
    await settleStorage(t);
  });
}
