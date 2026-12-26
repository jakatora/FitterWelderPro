/// Orbit camera for the offline pipe preview. Pure math, no Flutter widgets.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'pipe_scene.dart';

/// Named orthographic views a fitter can snap to without orbiting by hand.
enum OrbitCameraPreset {
  /// Locked piping isometric: UP vertical, the other two axes at 30°.
  isometric,

  /// Plan: looking down, +X to the right, +Y toward the top of the screen.
  plan,

  /// Front elevation: looking north, +X to the right, +Z up.
  front,

  /// Side elevation: looking west from +X, +Y to the right, +Z up.
  side,

  /// Free orbit from yaw and pitch after a finger drag.
  free,
}

class OrbitCamera {
  const OrbitCamera({
    required this.target,
    required this.yawDeg,
    required this.pitchDeg,
    required this.distanceMm,
    this.pan = Offset.zero,
    OrbitCameraPreset? preset,
    bool isometric = false,
  }) : preset = preset ??
            (isometric ? OrbitCameraPreset.isometric : OrbitCameraPreset.free);

  /// Default view: true orthographic isometric. The vertical scene axis
  /// (UP, or notebook III) stands straight up; the other two axes lie at 30°
  /// to the horizontal, 120° apart, with no perspective foreshortening.
  factory OrbitCamera.fit(PipeScene scene) =>
      OrbitCamera.oriented(scene, OrbitCameraPreset.isometric);

  /// Fits [scene] in a named orthographic view. [OrbitCameraPreset.free]
  /// falls back to the piping isometric so Reset and ISO 30° stay aligned.
  factory OrbitCamera.oriented(PipeScene scene, OrbitCameraPreset preset) {
    final view =
        preset == OrbitCameraPreset.free ? OrbitCameraPreset.isometric : preset;
    final seed = _seedAngles(view);
    return OrbitCamera(
      target: scene.centre,
      yawDeg: view == OrbitCameraPreset.isometric
          ? scene.drawingYaw ?? seed.yawDeg
          : seed.yawDeg,
      pitchDeg: seed.pitchDeg,
      distanceMm: scene.spanMm * 1.15,
      preset: view,
    );
  }

  /// Standard piping ISO: E down-right, N up-right and UP vertical.
  static const isometricYawDeg = 45.0;
  static const isometricPitchDeg = 35.264389682754654;

  final PipeSceneVec target;
  final double yawDeg;
  final double pitchDeg;
  final double distanceMm;
  final Offset pan;

  /// Named view, or [OrbitCameraPreset.free] after the fitter orbits.
  final OrbitCameraPreset preset;

  /// When true, projection is the locked piping isometric, not a free orbit.
  bool get isometric => preset == OrbitCameraPreset.isometric;

  static const minPitchDeg = -80.0;
  static const maxPitchDeg = 80.0;
  static const minDistanceFactor = 0.15;
  static const maxDistanceFactor = 12.0;

  OrbitCamera copyWith({
    PipeSceneVec? target,
    double? yawDeg,
    double? pitchDeg,
    double? distanceMm,
    Offset? pan,
    bool? isometric,
    OrbitCameraPreset? preset,
  }) =>
      OrbitCamera(
        target: target ?? this.target,
        yawDeg: yawDeg ?? this.yawDeg,
        pitchDeg: pitchDeg ?? this.pitchDeg,
        distanceMm: distanceMm ?? this.distanceMm,
        pan: pan ?? this.pan,
        preset: preset ??
            (isometric == null
                ? this.preset
                : (isometric
                    ? OrbitCameraPreset.isometric
                    : OrbitCameraPreset.free)),
      );

  OrbitCamera orbit(double dxPx, double dyPx) {
    final seed = preset == OrbitCameraPreset.free ? this : _asFreeOrbitSeed();
    final yaw = seed.yawDeg + dxPx * 0.35;
    final pitch = (seed.pitchDeg + dyPx * 0.35).clamp(minPitchDeg, maxPitchDeg);
    return seed.copyWith(
      yawDeg: yaw,
      pitchDeg: pitch.toDouble(),
      preset: OrbitCameraPreset.free,
    );
  }

  OrbitCamera zoomBy(double factor, {required double sceneSpanMm,
      double? detailSpanMm}) {
    if (!factor.isFinite || factor <= 0) return this;
    final next = (distanceMm / factor).clamp(
      // A focused branch can be much smaller than the full pipeline.
      // Keep zoom continuous there, without limiting the way back out.
      math.min(sceneSpanMm, detailSpanMm ?? sceneSpanMm) * minDistanceFactor,
      sceneSpanMm * maxDistanceFactor,
    );
    return copyWith(distanceMm: next.toDouble());
  }

  OrbitCamera panBy(Offset delta) => copyWith(pan: pan + delta);

  /// Camera basis: right, up, forward (from target toward the eye).
  ({PipeSceneVec right, PipeSceneVec up, PipeSceneVec forward}) get basis {
    switch (preset) {
      case OrbitCameraPreset.isometric:
        // Locked and freely rotated views share a right-handed basis.
        return copyWith(
                preset: OrbitCameraPreset.free, pitchDeg: isometricPitchDeg)
            .basis;
      case OrbitCameraPreset.plan:
        return (
          right: PipeSceneVec.east,
          up: PipeSceneVec.north,
          forward: PipeSceneVec.up,
        );
      case OrbitCameraPreset.front:
        return (
          right: PipeSceneVec.east,
          up: PipeSceneVec.up,
          forward: PipeSceneVec.north * -1,
        );
      case OrbitCameraPreset.side:
        return (
          right: PipeSceneVec.north,
          up: PipeSceneVec.up,
          forward: PipeSceneVec.east,
        );
      case OrbitCameraPreset.free:
        final yaw = yawDeg * math.pi / 180;
        final pitch = pitchDeg * math.pi / 180;
        final cp = math.cos(pitch), sp = math.sin(pitch);
        final cy = math.cos(yaw), sy = math.sin(yaw);
        // Eye sits at target + distance * forward.
        final forward =
            PipeSceneVec(sy * cp, -cy * cp, sp).unit ?? PipeSceneVec.east;
        var right = PipeSceneVec(-forward.y, forward.x, 0).unit;
        right ??= PipeSceneVec.east;
        final up = PipeSceneVec(
              right.y * forward.z - right.z * forward.y,
              right.z * forward.x - right.x * forward.z,
              right.x * forward.y - right.y * forward.x,
            ).unit ??
            PipeSceneVec.up;
        return (right: right, up: -up, forward: forward);
    }
  }

  PipeSceneVec get eye => target + basis.forward * distanceMm;

  /// Orthographic projection. [depth] grows toward the camera.
  /// Parallel pipes stay parallel; isometric reset keeps 30° / 30° / vertical.
  ({Offset screen, double depth})? project(PipeSceneVec point, Size size) {
    if (size.width <= 0 || size.height <= 0) return null;
    final b = basis;
    final rel = point - target;
    final camX = rel.dot(b.right);
    final camY = rel.dot(b.up);
    final camZ = distanceMm - rel.dot(b.forward);
    // Orthographic zoom changes scale, not a near clipping plane. A
    // foreground valve stays visible even when its depth crosses zero.
    if (!camZ.isFinite) return null;
    // fit() stores distance = span * 1.15, so the route fills the view and
    // the pipe diameter stays readable. Zoom changes distance and this scale.
    final pxPerMm = math.min(size.width, size.height) *
        0.78 *
        1.15 /
        math.max(distanceMm, 1);
    final sx = size.width / 2 + pan.dx + camX * pxPerMm;
    final sy = size.height / 2 + pan.dy - camY * pxPerMm;
    if (!sx.isFinite || !sy.isFinite) return null;
    return (screen: Offset(sx, sy), depth: camZ);
  }

  OrbitCamera _asFreeOrbitSeed() {
    final seed = _seedAngles(
      preset == OrbitCameraPreset.plan ? OrbitCameraPreset.plan : preset,
    );
    // Plan sits at pitch 90°, which free orbit cannot hold. Seed from the
    // nearest reachable pitch so the first drag continues from the plan.
    final pitch =
        preset == OrbitCameraPreset.plan ? maxPitchDeg : seed.pitchDeg;
    return copyWith(
      yawDeg: isometric ? yawDeg : seed.yawDeg,
      pitchDeg: pitch,
      preset: OrbitCameraPreset.free,
    );
  }
}

({double yawDeg, double pitchDeg}) _seedAngles(OrbitCameraPreset preset) {
  return switch (preset) {
    OrbitCameraPreset.isometric || OrbitCameraPreset.free => (
        yawDeg: OrbitCamera.isometricYawDeg,
        pitchDeg: OrbitCamera.isometricPitchDeg,
      ),
    OrbitCameraPreset.plan => (yawDeg: 0.0, pitchDeg: 90.0),
    OrbitCameraPreset.front => (yawDeg: 0.0, pitchDeg: 0.0),
    OrbitCameraPreset.side => (yawDeg: 90.0, pitchDeg: 0.0),
  };
}
