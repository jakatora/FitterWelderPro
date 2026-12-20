import 'package:cut_list_app/domain/iso3d/orbit_camera.dart';
import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'dart:math' as math;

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

  test('reset izometryczny: oś UP pionowo, E i N pod 30° do poziomu', () {
    final camera = OrbitCamera.fit(scene);
    expect(camera.isometric, isTrue);
    const size = Size(400, 800);
    final origin = camera.project(PipeSceneVec.zero, size)!;
    final up = camera.project(const PipeSceneVec(0, 0, 200), size)!;
    final east = camera.project(const PipeSceneVec(200, 0, 0), size)!;
    final north = camera.project(const PipeSceneVec(0, 200, 0), size)!;
    expect(up.screen.dx, closeTo(origin.screen.dx, 0.6));
    expect(up.screen.dy, lessThan(origin.screen.dy));
    double angleFromHorizontal(Offset delta) =>
        math.atan2(-delta.dy, delta.dx.abs()) * 180 / math.pi;
    expect(
      angleFromHorizontal(east.screen - origin.screen).abs(),
      closeTo(30, 0.4),
    );
    expect(
      angleFromHorizontal(north.screen - origin.screen).abs(),
      closeTo(30, 0.4),
    );
    // Orthographic: equal lengths stay equal, no perspective shrink.
    final near = camera.project(const PipeSceneVec(0, 0, 0), size)!;
    final far = camera.project(const PipeSceneVec(0, 0, 400), size)!;
    final mid = camera.project(const PipeSceneVec(0, 0, 200), size)!;
    expect(
      (mid.screen - near.screen).distance,
      closeTo((far.screen - mid.screen).distance, 0.4),
    );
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

  test('widok z góry: +X w prawo, +Y w górę, pion nie przesuwa punktu', () {
    final camera = OrbitCamera.oriented(scene, OrbitCameraPreset.plan);
    expect(camera.preset, OrbitCameraPreset.plan);
    expect(camera.isometric, isFalse);
    const size = Size(400, 800);
    final origin = camera.project(PipeSceneVec.zero, size)!;
    final east = camera.project(const PipeSceneVec(200, 0, 0), size)!;
    final north = camera.project(const PipeSceneVec(0, 200, 0), size)!;
    final up = camera.project(const PipeSceneVec(0, 0, 200), size)!;
    expect(east.screen.dx, greaterThan(origin.screen.dx));
    expect(east.screen.dy, closeTo(origin.screen.dy, 0.6));
    expect(north.screen.dy, lessThan(origin.screen.dy));
    expect(north.screen.dx, closeTo(origin.screen.dx, 0.6));
    expect(up.screen.dx, closeTo(origin.screen.dx, 0.6));
    expect(up.screen.dy, closeTo(origin.screen.dy, 0.6));
  });

  test('elewacja z przodu: +X w prawo, UP w górę, północ tylko w głąb', () {
    final camera = OrbitCamera.oriented(scene, OrbitCameraPreset.front);
    const size = Size(400, 800);
    final origin = camera.project(PipeSceneVec.zero, size)!;
    final east = camera.project(const PipeSceneVec(200, 0, 0), size)!;
    final up = camera.project(const PipeSceneVec(0, 0, 200), size)!;
    final north = camera.project(const PipeSceneVec(0, 200, 0), size)!;
    expect(east.screen.dx, greaterThan(origin.screen.dx));
    expect(up.screen.dy, lessThan(origin.screen.dy));
    expect(north.screen.dx, closeTo(origin.screen.dx, 0.6));
    expect(north.screen.dy, closeTo(origin.screen.dy, 0.6));
  });

  test('elewacja z boku: +Y w prawo, UP w górę, wschód tylko w głąb', () {
    final camera = OrbitCamera.oriented(scene, OrbitCameraPreset.side);
    const size = Size(400, 800);
    final origin = camera.project(PipeSceneVec.zero, size)!;
    final north = camera.project(const PipeSceneVec(0, 200, 0), size)!;
    final up = camera.project(const PipeSceneVec(0, 0, 200), size)!;
    final east = camera.project(const PipeSceneVec(200, 0, 0), size)!;
    expect(north.screen.dx, greaterThan(origin.screen.dx));
    expect(up.screen.dy, lessThan(origin.screen.dy));
    expect(east.screen.dx, closeTo(origin.screen.dx, 0.6));
    expect(east.screen.dy, closeTo(origin.screen.dy, 0.6));
  });

  test('obrót z widoku planu schodzi do swobodnej orbity', () {
    final plan = OrbitCamera.oriented(scene, OrbitCameraPreset.plan);
    final moved = plan.orbit(30, -12);
    expect(moved.preset, OrbitCameraPreset.free);
    expect(moved.isometric, isFalse);
    expect(moved.pitchDeg, lessThanOrEqualTo(OrbitCamera.maxPitchDeg));
  });

  test('etykieta kierunku składa osie rolling offsetu', () {
    expect(
      directionLabelOf(
          const PipeSceneVec(500, 300, 400), PipeSceneFrame.geographic),
      'E/N/UP',
    );
    expect(
      directionLabelOf(const PipeSceneVec(0, 0, -1), PipeSceneFrame.geographic),
      'DOWN',
    );
  });
}
