import 'dart:math' as math;

import 'package:cut_list_app/domain/iso3d/iso_north_mapping.dart';
import 'package:cut_list_app/domain/iso3d/notebook_pipe_scene.dart';
import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:cut_list_app/domain/iso_notebook/spatial_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('oś +I 2000 mm i skręt −III 1000 mm dają koniec (2000, 0, −1000)', () {
    final scene = buildNotebookPipeScene(pipes: [
      const NotebookPipeInput(
        id: 'p1',
        ax: 0,
        ay: 0,
        bx: 64,
        by: 0,
        iso: '2000',
        cutMm: 1690,
        label: 'R1',
        dn: 100,
      ),
      NotebookPipeInput(
        id: 'p2',
        ax: 64,
        ay: 0,
        bx: 64 + 32 * 0.5,
        by: -32 * math.sqrt(3) / 2,
        iso: '1000',
        label: 'R2',
        dn: 100,
      ),
    ]);
    expect(scene.warnings, isEmpty);
    expect(scene.frame, PipeSceneFrame.notebookGrid);
    expect(scene.runs, hasLength(2));
    expect(scene.runs[0].lengthMm, 2000);
    expect(scene.runs[0].cutMm, 1690);
    expect(scene.runs[0].directionLabel, '+I');
    expect(scene.runs[0].end.x, closeTo(2000, 1e-9));
    expect(scene.runs[0].end.y, closeTo(0, 1e-9));
    expect(scene.runs[0].end.z, closeTo(0, 1e-9));
    expect(scene.runs[1].directionLabel, '−III');
    expect(scene.runs[1].end.x, closeTo(2000, 1e-6));
    expect(scene.runs[1].end.z, closeTo(-1000, 1e-6));
    expect((scene.runs[1].end - scene.runs[1].start).length, closeTo(1000, 1e-6));
  });

  test('strzałka N na +I mapuje +I na N i zachowuje długość ISO', () {
    final mapping = IsoNorthMapping.fromNorthDir(0)!;
    final north = mapping.toGeographic(IsoSpatialVector.gridHeading(0));
    expect(north.y, closeTo(1, 1e-9));
    expect(north.x.abs() + north.z.abs(), closeTo(0, 1e-9));

    final scene = buildNotebookPipeScene(
      northDir: 0,
      pipes: const [
        NotebookPipeInput(
          id: 'p1',
          ax: 0,
          ay: 0,
          bx: 64,
          by: 0,
          iso: '1500',
          label: 'R1',
        ),
      ],
    );
    expect(scene.frame, PipeSceneFrame.geographic);
    expect(scene.runs.single.directionLabel, 'N');
    expect(scene.runs.single.end.y, closeTo(1500, 1e-9));
    expect(scene.runs.single.end.x, closeTo(0, 1e-9));
  });

  test('nachylenie 45° ze spatialDirection ma długość ISO, nie długość z papieru',
      () {
    final dir = IsoSpatialVector.gridHeading(0)
        .turnTowards(IsoSpatialVector.gridHeading(1), 45);
    final paper = dir.projected;
    final scene = buildNotebookPipeScene(pipes: [
      NotebookPipeInput(
        id: 'slope',
        ax: 0,
        ay: 0,
        bx: paper.x * 80,
        by: paper.y * 80,
        iso: '707.1',
        spatialDirection: dir,
        label: 'R1',
      ),
    ]);
    expect(scene.warnings, isEmpty);
    final run = scene.runs.single;
    expect(run.lengthMm, closeTo(707.1, 1e-9));
    expect((run.end - run.start).length, closeTo(707.1, 1e-6));
    expect(run.directionLabel, contains('+I'));
    expect(run.directionLabel, contains('−III'));
  });

  test('brak wymiaru ISO nie wymyśla długości z linii na szkicu', () {
    final scene = buildNotebookPipeScene(pipes: const [
      NotebookPipeInput(id: 'p1', ax: 0, ay: 0, bx: 64, by: 0),
    ]);
    expect(scene.runs, isEmpty);
    expect(scene.warnings.single, contains('brak wymiaru ISO'));
  });

  test('cale w wymiarze ISO są przeliczane na mm przed złożeniem 3D', () {
    final scene = buildNotebookPipeScene(pipes: const [
      NotebookPipeInput(
        id: 'p1',
        ax: 0,
        ay: 0,
        bx: 64,
        by: 0,
        iso: '10"',
      ),
    ]);
    expect(scene.runs.single.lengthMm, closeTo(254, 1e-9));
    expect(scene.runs.single.end.x, closeTo(254, 1e-9));
  });
}
