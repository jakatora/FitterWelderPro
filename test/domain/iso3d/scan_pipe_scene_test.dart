import 'dart:math' as math;

import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:cut_list_app/domain/iso3d/scan_pipe_scene.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';

AiScanResult _scan(List<AiSegment> segments, List<AiComponent> components) =>
    AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        lineNumber: 'DN100-3D',
        material: 'A312 TP316L',
        schedule: 'Sch 40',
      ),
      segments: segments,
      components: components,
    );

void main() {
  test('łańcuch E 1000 + UP 500 kończy się w (1000, 0, 500)', () {
    final scan = _scan(
      [
        AiSegment(
          id: 's1',
          fromId: 'A',
          toId: 'E1',
          dimensionMm: 1000,
          direction: 'E',
          dn: 100,
        ),
        AiSegment(
          id: 's2',
          fromId: 'E1',
          toId: 'B',
          dimensionMm: 500,
          direction: 'UP',
          dn: 100,
        ),
      ],
      [
        AiComponent(id: 'A', type: 'flange'),
        AiComponent(id: 'E1', type: 'elbow90', angleDeg: 90),
        AiComponent(id: 'B', type: 'flange'),
      ],
    );
    final scene = buildScanPipeScene(scan);
    expect(scene.warnings, isEmpty);
    expect(scene.runs, hasLength(2));
    expect(scene.runs[0].directionLabel, 'E');
    expect(scene.runs[0].end.x, closeTo(1000, 1e-9));
    expect(scene.runs[1].directionLabel, 'UP');
    expect(scene.runs[1].end.x, closeTo(1000, 1e-9));
    expect(scene.runs[1].end.z, closeTo(500, 1e-9));
    final elbow = scene.fittings.firstWhere((f) => f.id == 'E1');
    expect(elbow.kind, PipeSceneFittingKind.elbow);
    expect(elbow.angleDeg, closeTo(90, 1e-6));
  });

  test('rolling offset z rzutów E/N/UP ma długość √(500²+300²+400²)', () {
    final scan = _scan(
      [
        AiSegment(
          id: 'roll',
          fromId: 'A',
          toId: 'B',
          projections: const {'E': 500, 'N': 300, 'UP': 400},
          dn: 80,
        ),
      ],
      [
        AiComponent(id: 'A', type: 'elbow45'),
        AiComponent(id: 'B', type: 'elbow45'),
      ],
    );
    final scene = buildScanPipeScene(scan);
    expect(scene.warnings, isEmpty);
    final run = scene.runs.single;
    final expected = math.sqrt(500 * 500 + 300 * 300 + 400 * 400);
    expect(run.lengthMm, closeTo(expected, 0.05));
    expect((run.end - run.start).length, closeTo(expected, 1e-6));
    expect(run.end.x, closeTo(500, 1e-9));
    expect(run.end.y, closeTo(300, 1e-9));
    expect(run.end.z, closeTo(400, 1e-9));
    expect(run.directionLabel, 'E/N/UP');
  });

  test('CUT w scenie pochodzi z planFromScan, nie z długości 3D', () {
    final scan = _scan(
      [
        AiSegment(
          id: 's1',
          fromId: null,
          toId: 'c1',
          dimensionMm: 1500,
          rawDimension: '1500',
          direction: 'E',
          confidence: AiConfidence.high,
        ),
        AiSegment(
          id: 's2',
          fromId: 'c1',
          toId: null,
          dimensionMm: 900,
          rawDimension: '900',
          direction: 'N',
          confidence: AiConfidence.high,
        ),
      ],
      [
        AiComponent(
          id: 'c1',
          type: 'elbow90',
          label: '90° LR',
          confidence: AiConfidence.high,
        ),
      ],
    );
    final plan =
        planFromScan(scan, gapMm: 3, diameterMm: 114.3, wallThicknessMm: 6.02);
    final scene = buildScanPipeScene(scan, plan: plan);
    expect(scene.runs, hasLength(2));
    for (final run in scene.runs) {
      final planned = plan.segments.firstWhere((s) => s.sourceId == run.id);
      expect(run.cutMm, planned.cutMm);
      expect(run.lengthMm, planned.isoMm);
    }
    expect(scene.runs[0].end.x, closeTo(1500, 1e-6));
    expect(scene.runs[1].end.y, closeTo(900, 1e-6));
  });

  test('skaner rozróżnia zawory, zaślepkę, podporę, przyrząd i spool', () {
    final scan = _scan(
      [
        AiSegment(
            id: 's1',
            fromId: 'A',
            toId: 'GV',
            dimensionMm: 800,
            direction: 'E',
            dn: 100),
        AiSegment(
            id: 's2',
            fromId: 'GV',
            toId: 'BALL',
            dimensionMm: 400,
            direction: 'E',
            dn: 100),
        AiSegment(
            id: 's3',
            fromId: 'BALL',
            toId: 'GLOBE',
            dimensionMm: 400,
            direction: 'E',
            dn: 100),
        AiSegment(
            id: 's4',
            fromId: 'GLOBE',
            toId: 'BFLY',
            dimensionMm: 400,
            direction: 'E',
            dn: 100),
        AiSegment(
            id: 's5',
            fromId: 'BFLY',
            toId: 'CHK',
            dimensionMm: 400,
            direction: 'E',
            dn: 100),
        AiSegment(
            id: 's6',
            fromId: 'CHK',
            toId: 'B',
            dimensionMm: 400,
            direction: 'E',
            dn: 100),
      ],
      [
        AiComponent(
            id: 'A', type: 'flange', flangeType: 'WN', sizeLarge: '100'),
        AiComponent(
            id: 'GV',
            type: 'valve',
            valveType: 'gate',
            label: 'GV-1',
            sizeLarge: '100'),
        AiComponent(id: 'BALL', type: 'valve', valveType: 'ball'),
        AiComponent(id: 'GLOBE', type: 'valve', valveType: 'globe'),
        AiComponent(id: 'BFLY', type: 'valve', valveType: 'butterfly'),
        AiComponent(id: 'CHK', type: 'valve', valveType: 'check'),
        AiComponent(
            id: 'B', type: 'flange', flangeType: 'BL', sizeLarge: '100'),
        AiComponent(
            id: 'sup', type: 'support', runIds: const ['s1'], label: 'PS-1'),
        AiComponent(
            id: 'pi',
            type: 'instrument',
            runIds: const ['s1'],
            instrumentTag: 'PI-101'),
        AiComponent(id: 'sp', type: 'spoolBreak', runIds: const ['s1']),
      ],
    );
    final scene = buildScanPipeScene(scan);
    PipeSceneFitting fitting(String id) =>
        scene.fittings.firstWhere((f) => f.id == id);
    expect(fitting('A').kind, PipeSceneFittingKind.flange);
    expect(fitting('GV').kind, PipeSceneFittingKind.gateValve);
    expect(fitting('BALL').kind, PipeSceneFittingKind.ballValve);
    expect(fitting('GLOBE').kind, PipeSceneFittingKind.globeValve);
    expect(fitting('BFLY').kind, PipeSceneFittingKind.butterflyValve);
    expect(fitting('CHK').kind, PipeSceneFittingKind.checkValve);
    expect(fitting('B').kind, PipeSceneFittingKind.blindFlange);
    expect(fitting('sup').kind, PipeSceneFittingKind.support);
    expect(fitting('sup').at.x, closeTo(400, 1e-6));
    expect(fitting('pi').kind, PipeSceneFittingKind.instrument);
    expect(fitting('pi').label, 'PI-101');
    expect(fitting('sp').kind, PipeSceneFittingKind.spoolBreak);
  });

  test('odcinek bez kierunku nie dostaje wymyślonej osi', () {
    final scan = _scan(
      [
        AiSegment(id: 's1', fromId: 'A', toId: 'B', dimensionMm: 800),
      ],
      [
        AiComponent(id: 'A', type: 'weld'),
        AiComponent(id: 'B', type: 'weld'),
      ],
    );
    final scene = buildScanPipeScene(scan);
    expect(scene.runs, isEmpty);
    expect(scene.warnings, isNotEmpty);
  });
}
