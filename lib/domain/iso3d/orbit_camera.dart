/// Orbit camera for the offline pipe preview. Pure math, no Flutter widgets.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'pipe_scene.dart';

class OrbitCamera {
  const OrbitCamera({
    required this.target,
    required this.yawDeg,
    required this.pitchDeg,
    required this.distanceMm,
    this.pan = Offset.zero,
    this.isometric = false,
  });

  /// Default view: true orthographic isometric. The vertical scene axis
  /// (UP, or notebook III) stands straight up; the other two axes lie at 30°
  /// to the horizontal, 120° apart, with no perspective foreshortening.
  factory OrbitCamera.fit(PipeScene scene) {
    final span = scene.spanMm;
    return OrbitCamera(
      target: scene.centre,
      yawDeg: isometricYawDeg,
      pitchDeg: isometricPitchDeg,
      distanceMm: span * 1.15,
      isometric: true,
    );
  }

  /// Eye direction of the locked isometric view: from +X +Y +Z.
  static const isometricYawDeg = 135.0;
  static const isometricPitchDeg = 35.264389682754654;

  final PipeSceneVec target;
  final double yawDeg;
  final double pitchDeg;
  final double distanceMm;
  final Offset pan;

  /// When true, projection is the locked piping isometric, not a free orbit.
  final bool isometric;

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
  }) =>
      OrbitCamera(
        target: target ?? this.target,
        yawDeg: yawDeg ?? this.yawDeg,
        pitchDeg: pitchDeg ?? this.pitchDeg,
        distanceMm: distanceMm ?? this.distanceMm,
        pan: pan ?? this.pan,
        isometric: isometric ?? this.isometric,
      );

  OrbitCamera orbit(double dxPx, double dyPx) {
    final yaw = yawDeg + dxPx * 0.35;
    final pitch = (pitchDeg + dyPx * 0.35).clamp(minPitchDeg, maxPitchDeg);
    return copyWith(
      yawDeg: yaw,
      pitchDeg: pitch.toDouble(),
      isometric: false,
    );
  }

  OrbitCamera zoomBy(double factor, {required double sceneSpanMm}) {
    if (!factor.isFinite || factor <= 0) return this;
    final next = (distanceMm / factor).clamp(
      sceneSpanMm * minDistanceFactor,
      sceneSpanMm * maxDistanceFactor,
    );
    return copyWith(distanceMm: next.toDouble());
  }

  OrbitCamera panBy(Offset delta) => copyWith(pan: pan + delta);

  /// Camera basis: right, up, forward (from target toward the eye).
  ({PipeSceneVec right, PipeSceneVec up, PipeSceneVec forward}) get basis {
    if (isometric) {
      // Z stays vertical. +X and +Y fall 30° from the horizontal.
      const right = PipeSceneVec(0.7071067811865476, -0.7071067811865476, 0);
      const up = PipeSceneVec(-0.4082482904638631, -0.4082482904638631, 0.8164965809277261);
      const forward = PipeSceneVec(0.5773502691896258, 0.5773502691896258, 0.5773502691896258);
      return (right: right, up: up, forward: forward);
    }
    final yaw = yawDeg * math.pi / 180;
    final pitch = pitchDeg * math.pi / 180;
    final cp = math.cos(pitch), sp = math.sin(pitch);
    final cy = math.cos(yaw), sy = math.sin(yaw);
    // Eye sits at target + distance * forward.
    final forward = PipeSceneVec(sy * cp, -cy * cp, sp).unit ?? PipeSceneVec.east;
    var right = PipeSceneVec(forward.y, -forward.x, 0).unit;
    right ??= PipeSceneVec.east;
    final up = PipeSceneVec(
      right.y * forward.z - right.z * forward.y,
      right.z * forward.x - right.x * forward.z,
      right.x * forward.y - right.y * forward.x,
    ).unit ??
        PipeSceneVec.up;
    return (right: right, up: up, forward: forward);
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
    if (camZ <= 1e-6) return null;
    // fit() stores distance = span * 1.15, so the route fills the view and
    // the pipe diameter stays readable. Zoom changes distance and this scale.
    final pxPerMm =
        math.min(size.width, size.height) * 0.78 * 1.15 / math.max(distanceMm, 1);
    final sx = size.width / 2 + pan.dx + camX * pxPerMm;
    final sy = size.height / 2 + pan.dy - camY * pxPerMm;
    if (!sx.isFinite || !sy.isFinite) return null;
    return (screen: Offset(sx, sy), depth: camZ);
  }
}
