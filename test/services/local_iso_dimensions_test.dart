import 'dart:convert';
import 'package:cut_list_app/services/local_iso_dimensions.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('selected ends keep their order and only welded sides take a gap', () {
    const open = LocalIsoEnd.open;
    const e45 = LocalIsoEnd.elbow45;
    const e90 = LocalIsoEnd.elbow90;
    final read = localIsoDraft([
      (mm: 1500, dn: 100, start: open, end: open),
      (mm: 1500, dn: 100, start: open, end: e45),
      (mm: 1500, dn: 100, start: e45, end: e90),
      (mm: 1500, dn: 100, start: e90, end: open),
    ]);
    final plan = planFromScan(
        read.copyWith(segments: [
          for (final s in read.segments) s.copyWith(userConfirmed: true)
        ]),
        wallThicknessMm: 3.05,
        gapMm: 2);
    // DN100 LR table in mm. 45° = 64, 90° = 152, gap per welded end.
    expect(plan.segments.map((s) => s.cutMm), [1500, 1434, 1280, 1346]);
    expect(
        plan.segments.first.stops!
            .label(polish: false, startOpen: true, endOpen: true),
        'pipe end – pipe end');
    expect(plan.segments[1].stops!.label(polish: false, startOpen: true),
        'pipe end – centre');
    expect(plan.segments[2].start.takeoutMm, 64);
    expect(plan.segments[2].end.takeoutMm, 152);
  });

  test('metric editor rejects ambiguous, invalid, and rounded input', () {
    for (final s in [
      '1,500',
      '1.500',
      '100 mm',
      'NaN',
      '0',
      '0.5',
      '-1',
      '1e3',
      '1000000'
    ]) {
      expect(localIsoMm(s), isNull, reason: s);
    }
    for (final n in [10.0, 1000.0, 1000.01, 1000.10, 999999.99]) {
      expect(localIsoMm(localIsoNumber(n)), n);
    }
    expect(localIsoMm(' 12,5 '), 12.5);
    for (final n in [double.nan, double.infinity, 0.0, 3.141, 1000000.0]) {
      expect(
          () => localIsoDraft([
                (mm: n, dn: 100, start: LocalIsoEnd.open, end: LocalIsoEnd.open)
              ]),
          throwsArgumentError);
    }
    expect(() => localIsoDraft([]), throwsArgumentError);
    expect(localDimensions(List.generate(65, (i) => '${i + 1} mm')),
        hasLength(60));
  });
  test(
      'only standalone metric dimensions, no title data, ranges or converted inches',
      () {
    final result = localDimensions([
      '1500 mm',
      'S1 1500 mm',
      'S2: 900,5 MM',
      'L = 152.5mm',
      'DN 80 mm',
      'OD 88.9 mm',
      '1 500 mm',
      'Ø42 mm',
      '-900 mm',
      '2 x 700 mm',
      'DN100',
      '1500',
      '34 in',
      '1000 ± 4 mm',
      '20.000 mm',
      '0 mm',
      'ISO-477 1500 mm',
      '12/09',
      '5O0 mm',
      '1000 mm 400 mm',
      '0.5 m',
      'EL +5 mm',
      '12-15 mm',
    ]);
    expect(result, [1500, 900.5, 152.5]);
  });
  test('no confident cut, no fabricated welds or shared elbows in the archive',
      () {
    const e = LocalIsoEnd.elbow90;
    final scan = localIsoDraft([
      (mm: 1500, dn: 100, start: e, end: e),
      (mm: 1500, dn: 100, start: e, end: LocalIsoEnd.open),
      (mm: 1500, dn: 100, start: LocalIsoEnd.other, end: LocalIsoEnd.open),
    ], drawing: 'ISO-477', sheet: '02/09', revision: 'A');
    final stored =
        AiScanResult.fromEnvelope(jsonDecode(jsonEncode(scan.envelope)));
    expect(stored.titleBlock.sheet, '02/09');
    expect(stored.titleBlock.units, 'mm');
    expect(stored.weldMarks, isEmpty);
    expect(stored.components.map((e) => e.id).toSet().length, 4);
    final plan = planFromScan(stored, wallThicknessMm: 3.05);
    expect(plan.runCount, 3);
    expect(
        plan.gaps
            .where((g) => g.code == ScanIssueCode.lowConfidence && g.blocking),
        hasLength(3));
    expect(
        plan.gaps
            .any((g) => g.code == ScanIssueCode.missingTakeout && g.blocking),
        isTrue);
    expect(plan.segments.map((x) => x.sourceId), ['S1', 'S2', 'S3'],
        reason: plan.segments
            .map((p) =>
                '${p.sourceId} ${p.start.componentId} ${p.end.componentId} ${p.cutMm}')
            .join(' '));
    expect(plan.segments.last.cutMm, isNull);
    final checked = planFromScan(
        stored.copyWith(segments: [
          for (final s in stored.segments) s.copyWith(userConfirmed: true)
        ]),
        wallThicknessMm: 3.05);
    expect(checked.segments.first.cutMm, 1196);
    expect(checked.segments[1].cutMm, 1348);
    expect(checked.segments.last.cutMm, isNull);
  });
}
