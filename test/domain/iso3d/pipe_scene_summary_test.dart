import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const elbowScene = PipeScene(
    title: 'DN100',
    frame: PipeSceneFrame.geographic,
    warnings: [],
    fittings: [
      PipeSceneFitting(
        id: 'e1',
        kind: PipeSceneFittingKind.elbow,
        at: PipeSceneVec(1200, 0, 0),
        dn: 100,
      ),
      PipeSceneFitting(
        id: 'f1',
        kind: PipeSceneFittingKind.flange,
        at: PipeSceneVec(1200, 800, 0),
        dn: 100,
      ),
    ],
    runs: [
      PipeSceneRun(
        id: 's1',
        label: 'R1',
        start: PipeSceneVec(0, 0, 0),
        end: PipeSceneVec(1200, 0, 0),
        lengthMm: 1200,
        cutMm: 890,
        directionLabel: 'E',
        odMm: 114.3,
        dn: 100,
      ),
      PipeSceneRun(
        id: 's2',
        label: 'R2',
        start: PipeSceneVec(1200, 0, 0),
        end: PipeSceneVec(1200, 800, 0),
        lengthMm: 800,
        cutMm: 640.5,
        directionLabel: 'N',
        odMm: 114.3,
        dn: 100,
      ),
    ],
  );

  test('podsumowanie sumuje ISO i CUT z silnika, bez wymyślania długości', () {
    final summary = elbowScene.summary;
    expect(summary.runCount, 2);
    expect(summary.isoTotalMm, 2000);
    expect(summary.cutTotalMm, closeTo(1530.5, 1e-9));
    expect(summary.cutKnownCount, 2);
    expect(summary.fittingCount, 2);
    // One elbow joint → two circumferential TIG rings, plus the flange weld.
    expect(summary.weldCount, 3);
  });

  test('brak CUT zostawia kreskę, NaN i zera nie wchodzą do sumy', () {
    const scene = PipeScene(
      title: 'x',
      frame: PipeSceneFrame.notebookGrid,
      warnings: [],
      fittings: [],
      runs: [
        PipeSceneRun(
          id: 's1',
          label: 'R1',
          start: PipeSceneVec(0, 0, 0),
          end: PipeSceneVec(500, 0, 0),
          lengthMm: 500,
          directionLabel: '+I',
          odMm: 60.3,
        ),
        PipeSceneRun(
          id: 's2',
          label: 'R2',
          start: PipeSceneVec(500, 0, 0),
          end: PipeSceneVec(500, 0, 400),
          lengthMm: double.nan,
          cutMm: double.infinity,
          directionLabel: '+III',
          odMm: 60.3,
        ),
      ],
    );
    final summary = scene.summary;
    expect(summary.isoTotalMm, 500);
    expect(summary.cutTotalMm, isNull);
    expect(summary.weldCount, 2);
  });
}
