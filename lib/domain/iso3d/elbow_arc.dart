/// Circular elbow arcs for the offline 3D preview.
///
/// Centreline lengths stay the ISO millimetres already stored on the scene.
/// The arc only replaces the sharp corner: each straight stops on the tangent
/// point, and the bend radius is the ASME B16.9 long-radius centreline radius
/// (dimension A of a 90° LR elbow), shortened only when a run is too short
/// for two full tangents.
library;

import 'dart:math' as math;

import '../../data/elbow_takeouts.dart';
import 'pipe_scene.dart';

/// Long-radius bend radius in millimetres. B16.9 90° LR dimension A is the
/// centreline radius. Unknown sizes fall back to 1.5 × OD.
double elbowBendRadiusMm(int? dn, double odMm) {
  if (dn != null) {
    for (final row in kElbowTakeouts) {
      if (row.dn == dn) return row.lr90.toDouble();
    }
  }
  final od = odMm.isFinite && odMm > 0 ? odMm : 60.3;
  return 1.5 * od;
}

class ElbowArc {
  const ElbowArc({
    required this.corner,
    required this.tangentIn,
    required this.tangentOut,
    required this.center,
    required this.radiusMm,
    required this.angleDeg,
    required this.incoming,
    required this.outgoing,
    required this.radialIn,
    required this.planeNormal,
    required this.odMm,
    required this.runInId,
    required this.runOutId,
  });

  final PipeSceneVec corner;
  final PipeSceneVec tangentIn;
  final PipeSceneVec tangentOut;
  final PipeSceneVec center;
  final double radiusMm;
  final double angleDeg;
  final PipeSceneVec incoming;
  final PipeSceneVec outgoing;

  /// Unit vector from [center] to [tangentIn].
  final PipeSceneVec radialIn;
  final PipeSceneVec planeNormal;
  final double odMm;
  final String runInId;
  final String runOutId;

  /// Point on the centreline arc, [t] from 0 at [tangentIn] to 1 at [tangentOut].
  PipeSceneVec pointAt(double t) {
    final clamped = t.clamp(0.0, 1.0);
    final radians = angleDeg * math.pi / 180 * clamped;
    final radial = _rotate(radialIn, planeNormal, radians);
    return center + radial * radiusMm;
  }

  List<PipeSceneVec> sample({int steps = 14}) {
    final n = steps < 4 ? 4 : steps;
    return [for (var i = 0; i <= n; i++) pointAt(i / n)];
  }
}

PipeSceneVec _cross(PipeSceneVec a, PipeSceneVec b) => PipeSceneVec(
      a.y * b.z - a.z * b.y,
      a.z * b.x - a.x * b.z,
      a.x * b.y - a.y * b.x,
    );

PipeSceneVec _rotate(PipeSceneVec v, PipeSceneVec axis, double radians) {
  final k = axis.unit ?? PipeSceneVec.up;
  final c = math.cos(radians);
  final s = math.sin(radians);
  return v * c + _cross(k, v) * s + k * (k.dot(v) * (1 - c));
}

/// Builds one elbow where two runs meet at [corner]. [incoming] points into
/// the corner, [outgoing] points away from it. Returns null when the joint is
/// straight, doubled back, or the radius cannot fit.
ElbowArc? buildElbowArc({
  required PipeSceneVec corner,
  required PipeSceneVec incoming,
  required PipeSceneVec outgoing,
  required double radiusMm,
  required double odMm,
  required String runInId,
  required String runOutId,
  double tangentInMm = double.infinity,
  double tangentOutMm = double.infinity,
}) {
  final u = incoming.unit;
  final v = outgoing.unit;
  if (u == null || v == null) return null;
  final angle = sceneBendAngleDeg(u, v);
  if (!angle.isFinite || angle < 8 || angle > 172) return null;
  if (!radiusMm.isFinite || radiusMm <= 0) return null;

  final half = angle * math.pi / 360;
  final tanHalf = math.tan(half);
  if (!tanHalf.isFinite || tanHalf <= 1e-9) return null;

  var radius = radiusMm;
  var tangent = radius * tanHalf;
  final limit = math.min(tangentInMm, tangentOutMm);
  if (limit.isFinite && tangent > limit && limit > 1) {
    tangent = limit;
    radius = tangent / tanHalf;
  }
  if (radius < odMm * 0.35) return null;

  final tangentIn = corner - u * tangent;
  final tangentOut = corner + v * tangent;
  final side = (v - u * u.dot(v)).unit;
  if (side == null) return null;
  final center = tangentIn + side * radius;
  final radialIn = (tangentIn - center).unit;
  final normal = _cross(u, v).unit;
  if (radialIn == null || normal == null) return null;

  // The far tangent must land on the outgoing centreline.
  final end = center + _rotate(radialIn, normal, angle * math.pi / 180) * radius;
  if ((end - tangentOut).length > 0.8) return null;

  return ElbowArc(
    corner: corner,
    tangentIn: tangentIn,
    tangentOut: tangentOut,
    center: center,
    radiusMm: radius,
    angleDeg: angle,
    incoming: u,
    outgoing: v,
    radialIn: radialIn,
    planeNormal: normal,
    odMm: odMm,
    runInId: runInId,
    runOutId: runOutId,
  );
}

class _EndRef {
  _EndRef(this.run, this.atStart);
  final PipeSceneRun run;
  final bool atStart;
  PipeSceneVec get point => atStart ? run.start : run.end;

  /// Direction pointing into the joint along this run.
  PipeSceneVec get intoJoint =>
      atStart ? (run.start - run.end) : (run.end - run.start);
}

/// Elbows implied by the route itself, including joints that have no fitting
/// marker. A tee (three or more runs) is left to the fitting solids.
List<ElbowArc> elbowArcsForScene(PipeScene scene) {
  const tol = 0.8;
  final ends = <_EndRef>[
    for (final run in scene.runs) ...[
      _EndRef(run, true),
      _EndRef(run, false),
    ],
  ];
  final used = <int>{};
  final arcs = <ElbowArc>[];
  for (var i = 0; i < ends.length; i++) {
    if (!used.add(i)) continue;
    final group = <int>[i];
    for (var j = i + 1; j < ends.length; j++) {
      if (used.contains(j)) continue;
      if ((ends[j].point - ends[i].point).length <= tol) {
        group.add(j);
        used.add(j);
      }
    }
    if (group.length != 2) continue;
    final a = ends[group[0]];
    final b = ends[group[1]];
    if (a.run.id == b.run.id) continue;
    // a.intoJoint arrives at the corner; the other run leaves along -intoJoint.
    final incoming = a.intoJoint;
    final outgoing = -b.intoJoint;
    final dn = a.run.dn ?? b.run.dn;
    final od = math.max(a.run.odMm, b.run.odMm);
    final radius = elbowBendRadiusMm(dn, od);
    final arc = buildElbowArc(
      corner: a.point,
      incoming: incoming,
      outgoing: outgoing,
      radiusMm: radius,
      odMm: od,
      runInId: a.run.id,
      runOutId: b.run.id,
      tangentInMm: a.run.lengthMm * 0.45,
      tangentOutMm: b.run.lengthMm * 0.45,
    );
    if (arc != null) arcs.add(arc);
  }
  return arcs;
}

/// Straight centreline left after both end elbows take their tangents.
({PipeSceneVec start, PipeSceneVec end}) trimmedRun(
  PipeSceneRun run,
  List<ElbowArc> arcs,
) {
  var start = run.start;
  var end = run.end;
  final dir = run.delta.unit;
  if (dir == null) return (start: start, end: end);
  for (final arc in arcs) {
    if (arc.runInId == run.id) {
      if ((run.end - arc.corner).length < 0.8) end = arc.tangentIn;
      if ((run.start - arc.corner).length < 0.8) start = arc.tangentIn;
    }
    if (arc.runOutId == run.id) {
      if ((run.start - arc.corner).length < 0.8) start = arc.tangentOut;
      if ((run.end - arc.corner).length < 0.8) end = arc.tangentOut;
    }
  }
  return (start: start, end: end);
}
