import 'dart:math' as math;

import 'package:cut_list_app/domain/iso3d/elbow_arc.dart';
import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('kolano 90° DN100 ma promień LR 152 mm i styczne na obu końcach', () {
    final arc = buildElbowArc(
      corner: const PipeSceneVec(1000, 0, 0),
      incoming: PipeSceneVec.east,
      outgoing: PipeSceneVec.north,
      radiusMm: elbowBendRadiusMm(100, 114.3),
      odMm: 114.3,
      runInId: 'a',
      runOutId: 'b',
    )!;
    expect(arc.radiusMm, 152);
    expect(arc.angleDeg, closeTo(90, 1e-6));
    expect(arc.tangentIn.x, closeTo(1000 - 152, 1e-6));
    expect(arc.tangentOut.y, closeTo(152, 1e-6));
    expect((arc.pointAt(0) - arc.tangentIn).length, closeTo(0, 1e-6));
    expect((arc.pointAt(1) - arc.tangentOut).length, closeTo(0, 1e-6));
    // Mid-arc stays on the centreline circle.
    expect((arc.pointAt(0.5) - arc.center).length, closeTo(152, 1e-6));
  });

  test('krótki odcinek skraca promień, a styczna nie wychodzi poza rurę', () {
    final arc = buildElbowArc(
      corner: PipeSceneVec.zero,
      incoming: PipeSceneVec.east,
      outgoing: PipeSceneVec.up,
      radiusMm: 152,
      odMm: 114.3,
      runInId: 'a',
      runOutId: 'b',
      tangentInMm: 80,
      tangentOutMm: 80,
    )!;
    expect(arc.radiusMm, lessThan(152));
    expect((arc.corner - arc.tangentIn).length, closeTo(80, 1e-6));
    expect((arc.tangentOut - arc.corner).length, closeTo(80, 1e-6));
  });

  test('prosty przelot nie dostaje łuku kolana', () {
    expect(
      buildElbowArc(
        corner: PipeSceneVec.zero,
        incoming: PipeSceneVec.east,
        outgoing: PipeSceneVec.east,
        radiusMm: 152,
        odMm: 114.3,
        runInId: 'a',
        runOutId: 'b',
      ),
      isNull,
    );
  });

  test('trasa E potem N dostaje jedno kolano i przycięte proste', () {
    const scene = PipeScene(
      title: 't',
      frame: PipeSceneFrame.geographic,
      warnings: [],
      fittings: [],
      runs: [
        PipeSceneRun(
          id: 's1',
          label: '1',
          start: PipeSceneVec(0, 0, 0),
          end: PipeSceneVec(1000, 0, 0),
          lengthMm: 1000,
          directionLabel: 'E',
          odMm: 114.3,
          dn: 100,
        ),
        PipeSceneRun(
          id: 's2',
          label: '2',
          start: PipeSceneVec(1000, 0, 0),
          end: PipeSceneVec(1000, 800, 0),
          lengthMm: 800,
          directionLabel: 'N',
          odMm: 114.3,
          dn: 100,
        ),
      ],
    );
    final arcs = elbowArcsForScene(scene);
    expect(arcs, hasLength(1));
    expect(arcs.single.angleDeg, closeTo(90, 1e-6));
    final first = trimmedRun(scene.runs[0], arcs);
    final second = trimmedRun(scene.runs[1], arcs);
    expect(first.end.x, closeTo(1000 - arcs.single.radiusMm, 1e-6));
    expect(second.start.y, closeTo(arcs.single.radiusMm, 1e-6));
    expect((first.end - arcs.single.tangentIn).length, closeTo(0, 1e-6));
    expect((second.start - arcs.single.tangentOut).length, closeTo(0, 1e-6));
  });

  test('rolling offset zachowuje długość cięciwy łuku', () {
    final dir = const PipeSceneVec(500, 300, 400).unit!;
    final arc = buildElbowArc(
      corner: const PipeSceneVec(500, 300, 400),
      incoming: dir,
      outgoing: PipeSceneVec.up,
      radiusMm: 114,
      odMm: 88.9,
      runInId: 'roll',
      runOutId: 'up',
    )!;
    final chord = (arc.tangentOut - arc.tangentIn).length;
    final expected = 2 * arc.radiusMm * math.sin(arc.angleDeg * math.pi / 360);
    expect(chord, closeTo(expected, 1e-6));
  });
}
