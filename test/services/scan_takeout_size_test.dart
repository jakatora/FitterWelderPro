import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';

AiSegment pipe(String id, String? a, String? b) => AiSegment(
    id: id,
    fromId: a,
    toId: b,
    dimensionMm: 1000,
    rawDimension: '1000',
    confidence: AiConfidence.high);
AiScanResult drawing(List<AiSegment> pipes, List<AiComponent> fittings) =>
    AiScanResult(
        schemaVersion: 2,
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-P-4',
            schedule: 'Sch 40',
            material: 'A312 TP304L',
            pipeClass: 'CL150'),
        segments: pipes,
        components: fittings);
PlannedSegment run(ScanPlan p, String id) =>
    p.segments.singleWhere((s) => s.sourceId == id);

void main() {
  final iso = drawing([
    pipe('A', 'E1', 'E2'),
    pipe('B', 'E3', null)
  ], [
    for (final n in ['E1', 'E2', 'E3']) AiComponent(id: n, type: 'elbow90'),
  ]);
  final saved = planFromScan(iso);
  final sizes = {
    'E1@A': saved.fittingSizes['E1']!,
    'E2@A': saved.fittingSizes['E2']!,
    'E3@B': saved.fittingSizes['E3']!
  };
  const manual = {'E1@A': 155.0, 'E2@A': 150.0, 'E3@B': 151.0};
  ScanPlan review(
          {Map<String, int> dn = const {},
          Map<String, double> wall = const {},
          double gap = 0}) =>
      planFromScan(iso,
          gapMm: gap,
          diameterMm: 114.3,
          wallThicknessMm: 6.02,
          fitter: ScanFitterInput(
              segmentDn: dn,
              segmentWallMm: wall,
              takeoutMm: manual,
              measuredSizes: sizes));
  test(
      'DN choice does not resize a disconnected pipe or keep the title block OD',
      () {
    for (final id in ['A', 'B']) {
      final changed = review(dn: {id: 80});
      final edited = run(changed, id);
      final other = run(changed, id == 'A' ? 'B' : 'A');
      expect((edited.dn, edited.diameterMm, edited.wallThicknessMm),
          (80, 88.9, 5.49));
      expect((other.dn, other.diameterMm, other.wallThicknessMm),
          (100, 114.3, 6.02));
      expect(other.cutMm, id == 'A' ? 849 : 695);
      expect(edited.cutMm, isNull);
      expect(edited.start.recheckMeasurement, isTrue);
      if (id == 'A') expect(edited.end.recheckMeasurement, isTrue);
      final gate = evaluateReview(
          plan: changed,
          segments: changed.segments,
          materialGroup: 'SS',
          headerComplete: true);
      expect(gate.savable.single.sourceId, other.sourceId);
      expect(gate.blocked.single.sourceId, id);
    }
  });
  test('wall, both deductions, changing back and gaps', () {
    final revised = review(wall: {'A': 4.5});
    expect(run(revised, 'A').start.recheckMeasurement, isTrue);
    expect(run(revised, 'A').end.recheckMeasurement, isTrue);
    expect(run(revised, 'A').cutMm, isNull);
    expect(run(revised, 'B').cutMm, 849);
    expect(run(review(gap: 2.5), 'A').cutMm, 1000 - 155 - 150 - 2 * 2.5);
    expect(run(review(dn: {'A': 100}), 'A').cutMm, 695);
  });
  test(
      'old measurements without recorded sizes cannot supply either a CUT or a reference preview',
      () {
    final old = planFromScan(iso,
        fitter: const ScanFitterInput(takeoutMm: manual, measuredSizes: {}));
    final a = run(old, 'A');
    expect(a.cutMm, isNull);
    expect(cutMmForStops(a, a.proposedStops), isNull);
    expect(a.withStops(a.proposedStops).cutMm, isNull);
  });
  test(
      'a change at a tee outlet affects the shared fitting, not the opposite elbow',
      () {
    final tee = drawing([
      pipe('run', 'el', 'tee'),
      pipe('next', 'tee', null),
      pipe('out', 'tee', null)
    ], [
      AiComponent(id: 'el', type: 'elbow90'),
      AiComponent(
          id: 'tee',
          type: 'tee',
          sizeLarge: 'DN100',
          sizeSmall: 'DN80',
          runIds: ['run', 'next'],
          branchId: 'out'),
    ]);
    final before = planFromScan(tee);
    final after = planFromScan(tee,
        fitter: ScanFitterInput(
          segmentWallMm: const {'out': 4.0},
          takeoutMm: const {'el@run': 150, 'tee@run': 102},
          measuredSizes: {
            'el@run': before.fittingSizes['el']!,
            'tee@run': before.fittingSizes['tee']!
          },
        ));
    final line = run(after, 'run');
    expect(line.start.recheckMeasurement, isFalse);
    expect(line.start.takeoutMm, 150);
    expect(line.end.recheckMeasurement, isTrue);
    expect(line.cutMm, isNull);
  });
  test('a body dimension is held back even after a face reference is supplied',
      () {
    final flange = drawing([
      pipe('P', 'E', 'F')
    ], [
      AiComponent(id: 'E', type: 'elbow90'),
      AiComponent(id: 'F', type: 'flange', flangeType: 'WN')
    ]);
    final before = planFromScan(flange);
    final after = planFromScan(flange,
        wallThicknessMm: 4.0,
        fitter: ScanFitterInput(
            takeoutMm: const {'F@P': 75},
            measuredSizes: {'F@P': before.fittingSizes['F']!}));
    final s = after.segments.single;
    expect(s.end.recheckMeasurement, isTrue);
    expect(s.end.bodyLengthMm, isNull);
    expect(s.withStops(s.proposedStops).cutMm, isNull);
  });

  test(
      'a wall filling the entire bore blocks the affected run and invalid project headers',
      () {
    final revised = review(wall: {'A': 57.15});
    expect(
        revised.gaps.any((g) =>
            g.code == ScanIssueCode.missingSegmentWall && g.segmentId == 'A'),
        isTrue);
    final impossible = planFromScan(iso, wallThicknessMm: 60);
    expect(impossible.project.isComplete, isFalse);
    expect(impossible.segments.every((s) => s.cutMm == null), isTrue);
    expect(
        impossible.gaps
            .any((g) => g.code == ScanIssueCode.missingWallThickness),
        isTrue);
  });
}
