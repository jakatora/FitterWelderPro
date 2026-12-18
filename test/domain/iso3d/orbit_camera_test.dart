import 'package:cut_list_app/domain/iso3d/orbit_camera.dart';
import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const scene = PipeScene(
    title: 't',
    frame: PipeSceneFrame.geographic,
    warnings: [],
    fittings: [],
    runs: [
      PipeSceneRun(
        id: 's1',
        label: 'R1',
        start: PipeSceneVec(0, 0, 0),
        end: PipeSceneVec(1000, 0, 0),
        lengthMm: 1000,
        directionLabel: 'E',
        odMm: 114.3,
      ),
    ],
  );

  test('środek sceny pada blisko środka ekranu po dopasowaniu', () {
    final camera = OrbitCamera.fit(scene);
    final projected = camera.project(scene.centre, const Size(400, 800));
    expect(projected, isNotNull);
    expect(projected!.screen.dx, closeTo(200, 1.0));
    expect(projected.screen.dy, closeTo(400, 1.0));
  });

  test('reset po obrocie i zoomie wraca do kamery dopasowanej', () {
    final fitted = OrbitCamera.fit(scene);
    final moved = fitted.orbit(40, -20).zoomBy(1.5, sceneSpanMm: scene.spanMm);
    expect(moved.yawDeg, isNot(fitted.yawDeg));
    expect(moved.distanceMm, isNot(fitted.distanceMm));
    final reset = OrbitCamera.fit(scene);
    expect(reset.yawDeg, fitted.yawDeg);
    expect(reset.pitchDeg, fitted.pitchDeg);
    expect(reset.distanceMm, fitted.distanceMm);
  });

  test('etykieta kierunku składa osie rolling offsetu', () {
    expect(
      directionLabelOf(const PipeSceneVec(500, 300, 400), PipeSceneFrame.geographic),
      'E/N/UP',
    );
    expect(
      directionLabelOf(const PipeSceneVec(0, 0, -1), PipeSceneFrame.geographic),
      'DOWN',
    );
  });
}
