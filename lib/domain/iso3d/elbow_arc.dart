/// Circular elbow arcs for the offline 3D preview.
///
/// Centreline lengths stay the ISO millimetres already stored on the scene.
/// The arc only replaces the sharp corner: each straight stops on the tangent
/// point. Prefer measured take-outs. The LR table is a schematic fallback
/// for legacy scenes without an explicit component dimension.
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
    this.showWelds = true,
    this.fittingId,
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
  final bool showWelds;
  final String? fittingId;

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
  bool showWelds = true,
  String? fittingId,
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
  final end =
      center + _rotate(radialIn, normal, angle * math.pi / 180) * radius;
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
    showWelds: showWelds,
    fittingId: fittingId,
  );
}

/// Validate against both ends of each pipe. The fitter can enter unequal
/// dimensions, so neither elbow can be limited to a fixed share of the ISO.
PipeScene checkElbowGeometry(PipeScene scene, {required bool english}) {
  final blocked = {...scene.elbowIssues};
  final notes = {...blocked.values};
  final dimensions = {...scene.dimensionWarnings};
  _resolveArcs(scene, (run, clearance, ids) {
    final name = run.label;
    final message = clearance
        ? (english
            ? '$name — no straight pipe left. Check ISO, elbow dimensions and gaps.'
            : '$name — brak miejsca na rurę. Sprawdź ISO, wymiary kolan i szczeliny.')
        : (english
            ? '$name — check the elbow angle and centre-to-end. Bend hidden.'
            : '$name — sprawdź kąt i wymiar kolana do osi. Łuk ukryty.');
    if (notes.add(message) &&
        clearance &&
        run.id.isNotEmpty &&
        scene.runs.where((r) => r.label == name).length == 1) {
      dimensions[scene.warnings.length + notes.length - 1] = run.id;
    }
    for (final id in ids.whereType<String>()) {
      blocked[id] = message;
    }
  });
  if (notes.isEmpty && blocked.isEmpty) return scene;
  return PipeScene(
    runs: scene.runs,
    omittedRunCount: scene.omittedRunCount,
    canReverseRoute: scene.canReverseRoute,
    dimensionWarnings: Map.unmodifiable(dimensions),
    directionWarnings: scene.directionWarnings,
    reducerWarnings: scene.reducerWarnings,
    fittings: scene.fittings,
    frame: scene.frame,
    inferBends: scene.inferBends,
    drawingYaw: scene.drawingYaw,
    title: scene.title,
    elbowIssues: Map.unmodifiable(blocked),
    warnings: List.unmodifiable([...scene.warnings, ...notes]),
  );
}

List<ElbowArc> elbowArcsForScene(PipeScene scene) => _resolveArcs(scene, null);

List<ElbowArc> _resolveArcs(
    PipeScene scene,
    void Function(PipeSceneRun run, bool clearance, Iterable<String?> ids)?
        warn) {
  final arcs = <ElbowArc>[];
  final ends = <PipeSceneRun, List<ElbowArc>>{};
  void add(SceneEnd a, PipeSceneVec outgoing, PipeSceneFitting? fitting,
      [SceneEnd? b]) {
    if (scene.elbowIssues.containsKey(fitting?.id)) return;
    final incoming = a.intoJoint;
    final angle = sceneBendAngleDeg(incoming, outgoing);
    final dn = a.run.dn ?? b?.run.dn ?? fitting?.dn;
    final od = math.max(a.run.odMm, b?.run.odMm ?? a.run.odMm);
    final takeout = fitting?.elbowTakeoutMm;
    final expected = fitting?.elbowDegrees;
    final radius = takeout == null
        ? elbowBendRadiusMm(dn, od)
        : takeout / math.tan(angle * math.pi / 360);
    final invalid = (expected != null && (angle - expected).abs() > 2) ||
        (takeout != null && radius <= od / 2);
    final arc = invalid
        ? null
        : buildElbowArc(
            corner: a.point,
            incoming: incoming,
            outgoing: outgoing,
            radiusMm: radius,
            odMm: od,
            runInId: a.run.id,
            showWelds: fitting == null ||
                fitting.connection == SceneConnection.welded ||
                fitting.connection == SceneConnection.sketch,
            fittingId: fitting?.id,
            runOutId: b?.run.id ?? '',
          );
    if (arc == null) {
      warn?.call(a.run, false, [fitting?.id]);
      return;
    }
    arcs.add(arc);
    (ends[a.run] ??= []).add(arc);
    if (b != null) (ends[b.run] ??= []).add(arc);
  }

  for (final joint in SceneJoint.of(scene)) {
    if (!joint.bend) {
      final fitting = joint.parts.singleOrNull;
      if (joint.ends.length == 2 &&
          fitting?.kind == PipeSceneFittingKind.elbow) {
        warn?.call(joint.ends.first.run, false, [fitting!.id]);
      }
      continue;
    }
    final b = joint.ends.last;
    add(joint.ends.first, -b.intoJoint, joint.parts.singleOrNull, b);
  }
  for (final fitting in scene.fittings) {
    if (fitting.terminalRunId == null || fitting.outgoing == null) continue;
    final run =
        scene.runs.where((r) => r.id == fitting.terminalRunId).singleOrNull;
    if (run == null) continue;
    add(SceneEnd(run, (run.start - fitting.at).length < .8), fitting.outgoing!,
        fitting);
  }

  final rejected = <ElbowArc>{};
  for (final entry in ends.entries) {
    final run = entry.key;
    var left = run.delta.length - run.startBodyMm - run.endBodyMm;
    final gap = run.rootGapMm;
    if (run.startBodyMm > 0) left -= gap;
    if (run.endBodyMm > 0) left -= gap;
    for (final arc in entry.value) {
      left -= (arc.corner - arc.tangentIn).length;
      if (arc.showWelds) left -= gap;
    }
    if (left > 1e-6) continue;
    warn?.call(run, true, entry.value.map((arc) => arc.fittingId));
    rejected.addAll(entry.value);
  }
  return arcs.where((arc) => !rejected.contains(arc)).toList();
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
  start = start + dir * run.startBodyMm;
  end = end - dir * run.endBodyMm;
  // A clearance can only belong to a connected end. Check it against
  // the approved cut before drawing it. Leave an open end in place.
  final gap = run.rootGapMm, cut = run.cutMm;
  final aGap = (start - run.start).length > .001 ? gap : 0.0;
  final bGap = (run.end - end).length > .001 ? gap : 0.0;
  if (gap > 0 &&
      gap.isFinite &&
      cut != null &&
      cut > 0 &&
      ((end - start).dot(dir) - cut - aGap - bGap).abs() < .001) {
    start = start + dir * aGap;
    end = end - dir * bGap;
  }
  return (start: start, end: end);
}
