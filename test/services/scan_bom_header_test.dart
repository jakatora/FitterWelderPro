import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';

AiBomItem item(String description, int dn, String? schedule, {String? grade}) =>
    AiBomItem(
        item: '$dn',
        description: description,
        size: 'DN$dn',
        schedule: schedule,
        material: grade);

AiScanResult reading(List<AiBomItem> items,
        {int? printed = 100, String? header, bool branch = false}) =>
    AiScanResult.fromEnvelope({
      'result': {
        'titleBlock': {'lineNumber': header},
        'sizeNotation': 'DN',
        'segments': [
          {'id': 'run', 'dn': printed, 'dimensionMm': 1300},
          if (branch) {'id': 'branch', 'dn': 50, 'dimensionMm': 650},
        ],
        'components': [],
        'billOfMaterials': [
          for (final b in items)
            {
              'item': b.item,
              'description': b.description,
              'size': b.size,
              'schedule': b.schedule,
              'material': b.material
            }
        ]
      }
    });

void main() {
  test('a valve or a pipe support does not set the pipe size, wall or material',
      () {
    for (final name in [
      'BALL VALVE',
      'PIPE SUPPORT',
      'PIPE FLANGE',
      'PIPE CLAMP',
      'PIPE ELBOW'
    ]) {
      final scan = reading([item(name, 50, '80', grade: 'A106')]);
      expect(scan.billOfMaterials, hasLength(1));
      final draft = planFromScan(scan).project;
      expect(draft.dn, 100, reason: name);
      expect(draft.wallThicknessMm, isNull, reason: name);
      expect(draft.materialGroup, isNull, reason: name);
      expect(
          planFromScan(reading([item(name, 50, '80')], printed: null))
              .project
              .dn,
          isNull);
    }
  });
  test(
      'separate pipe sizes keep their own schedules and do not depend on BOM order',
      () {
    final pipes = [
      item('PIPE', 50, '80', grade: 'A106'),
      item('STEEL PIPE', 100, '40', grade: 'A312 TP316L')
    ];
    for (final rows in [pipes, pipes.reversed.toList()]) {
      final scan = reading(rows, branch: true, header: 'DN100-CW-14');
      final draft = planFromScan(scan).project;
      expect(draft.dn, 100);
      expect(draft.schedule, '40');
      expect(draft.wallThicknessMm, closeTo(6.02, 0.001));
      expect(draft.materialGroup, 'SS');
      expect(scanScheduleLabels(scan), {'run': '40', 'branch': '80'});
      expect(scanMaterialForReview(scan).group, isNull);
    }
  });
  test(
      'a missing or conflicting schedule cannot be filled with a different wall series',
      () {
    for (final rows in [
      [item('PIPE', 50, '40')],
      [item('PIPE', 100, '80'), item('RURA', 100, '40')],
      [item('ROHR', 100, null), item('VALVE', 100, '80')],
    ]) {
      final scan = reading(rows);
      final draft = planFromScan(scan).project;
      expect(draft.dn, 100);
      expect(draft.wallThicknessMm, isNull);
      expect(scanScheduleLabels(scan)['run'], '');
    }
  });
  test('an unmarked route with two pipe sizes needs a size choice', () {
    final scan = reading([item('ROHR', 100, '40'), item('RURA', 50, '80')],
        printed: null);
    expect(planFromScan(scan).project.dn, isNull);
    expect(scanScheduleLabels(scan)['run'], '');
  });
  test('the reducer outlet gets the wall for its own DN or a blocking question',
      () {
    for (final hasBranch in [true, false]) {
      final scan = AiScanResult(
          sizeNotation: 'DN',
          titleBlock: AiTitleBlock(material: 'A106'),
          segments: [
            AiSegment(id: 'main', toId: 'red', dn: 100, dimensionMm: 1100),
            AiSegment(id: 'side', fromId: 'red', dn: 50, dimensionMm: 600),
          ],
          components: [
            AiComponent(
                id: 'red',
                type: 'reducer',
                sizeLarge: 'DN100',
                sizeSmall: 'DN50')
          ],
          billOfMaterials: [
            item('PIPE', 100, '40'),
            if (hasBranch) item('RURA', 50, '80'),
          ]);
      final plan = planFromScan(scan);
      final outlet = plan.segments.singleWhere((s) => s.sourceId == 'side');
      expect(outlet.wallThicknessMm, hasBranch ? closeTo(5.54, 0.001) : isNull);
      expect(
          plan.gaps.any((g) =>
              g.code == ScanIssueCode.missingSegmentWall &&
              g.segmentId == 'side' &&
              g.blocking),
          !hasBranch);
      final manual = planFromScan(scan,
          fitter: const ScanFitterInput(segmentWallMm: {'side': 4.2}));
      expect(
          manual.segments
              .singleWhere((s) => s.sourceId == 'side')
              .wallThicknessMm,
          4.2);
    }
  });
  test(
      'an unreadable schedule on a run cannot inherit the wall of another series',
      () {
    final scan = AiScanResult(
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-CW', schedule: '40', material: 'A106'),
        segments: [
          AiSegment(id: 'own', dn: 100, schedule: 'SCH ??', dimensionMm: 850)
        ]);
    final plan = planFromScan(scan);
    expect(plan.project.wallThicknessMm, closeTo(6.02, 0.001));
    expect(plan.segments.single.wallThicknessMm, isNull);
    expect(
        plan.gaps.any((g) =>
            g.code == ScanIssueCode.missingSegmentWall &&
            g.segmentId == 'own' &&
            g.blocking),
        isTrue);
    final fixed = planFromScan(scan,
        fitter: const ScanFitterInput(segmentWallMm: {'own': 4.2}));
    expect(fixed.segments.single.wallThicknessMm, 4.2);
    expect(fixed.gaps.any((g) => g.code == ScanIssueCode.missingSegmentWall),
        isFalse);
  });
  test('a caller diameter outside the lookup table keeps its own wall unknown',
      () {
    final scan = reading([item('PIPE', 100, '40')]);
    final draft = planFromScan(scan, diameterMm: 111.2).project;
    expect(draft.diameterMm, 111.2);
    expect(draft.dn, isNull);
    expect(draft.wallThicknessMm, isNull);
  });
}
