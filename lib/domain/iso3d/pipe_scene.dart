/// Shared offline 3D pipe scene used by the ISO notebook and the ISO scanner.
///
/// Coordinates are millimetres. With a geographic frame, +X = east, +Y = north,
/// +Z = up — the same convention as `scan_geometry.dart`. Without a north
/// arrow the notebook keeps its I / II / III grid: X = I, Y = II, Z = III.
///
/// Centreline lengths come from the drawing dimensions, never from paper
/// pixels. Cut lengths are copied from the existing CUT engines and are never
/// recomputed here.
library;

import 'dart:math' as math;

import '../../data/nps_dn_od_r.dart';
import '../../services/flange_catalog.dart';
import '../../services/scan_geometry.dart';

part 'weld_neck_body.dart';

/// A point or direction in the preview frame, millimetres.
class PipeSceneVec {
  const PipeSceneVec(this.x, this.y, this.z);
  static const zero = PipeSceneVec(0, 0, 0);
  static const east = PipeSceneVec(1, 0, 0);
  static const north = PipeSceneVec(0, 1, 0);
  static const up = PipeSceneVec(0, 0, 1);

  final double x, y, z;

  bool get isFinite => x.isFinite && y.isFinite && z.isFinite;

  double get length {
    if (!isFinite) return double.nan;
    final scale = math.max(x.abs(), math.max(y.abs(), z.abs()));
    if (scale == 0) return 0;
    final a = x / scale, b = y / scale, c = z / scale;
    return scale * math.sqrt(a * a + b * b + c * c);
  }

  PipeSceneVec operator +(PipeSceneVec o) =>
      PipeSceneVec(x + o.x, y + o.y, z + o.z);
  PipeSceneVec operator -(PipeSceneVec o) =>
      PipeSceneVec(x - o.x, y - o.y, z - o.z);
  PipeSceneVec operator *(double k) => PipeSceneVec(x * k, y * k, z * k);
  PipeSceneVec operator -() => PipeSceneVec(-x, -y, -z);

  double dot(PipeSceneVec o) => x * o.x + y * o.y + z * o.z;

  PipeSceneVec? get unit {
    final l = length;
    if (!l.isFinite || l < 1e-12) return null;
    return PipeSceneVec(x / l, y / l, z / l);
  }

  factory PipeSceneVec.fromScan(Vec3 v) => PipeSceneVec(v.x, v.y, v.z);

  @override
  bool operator ==(Object other) =>
      other is PipeSceneVec && x == other.x && y == other.y && z == other.z;
  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() =>
      'PipeSceneVec(${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)}, ${z.toStringAsFixed(3)})';
}

enum PipeSceneFrame {
  /// Scanner, or notebook with a north arrow: X east, Y north, Z up.
  geographic,

  /// Notebook without a north arrow: X = I, Y = II, Z = III.
  notebookGrid,
}

enum PipeSceneFittingKind {
  elbow,
  tee,
  olet,
  valve,
  gateValve,
  ballValve,
  globeValve,
  butterflyValve,
  checkValve,
  flange,
  blindFlange,
  reducer,
  support,
  instrument,
  spoolBreak,
  other,
}

/// Maps a notebook tool name or a scanner type onto the 3D fitting kind.
PipeSceneFittingKind fittingKindOf(String raw) {
  final t = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  return switch (t) {
    'elbow90' || 'elbow45' || 'elbow' || 'bend' => PipeSceneFittingKind.elbow,
    'tee' || 'reducingtee' || 'redtee' || 'cross' => PipeSceneFittingKind.tee,
    'olet' || 'weldolet' => PipeSceneFittingKind.olet,
    'gatevalve' || 'gate' => PipeSceneFittingKind.gateValve,
    'ballvalve' || 'ball' => PipeSceneFittingKind.ballValve,
    'globevalve' || 'globe' => PipeSceneFittingKind.globeValve,
    'butterflyvalve' || 'butterfly' => PipeSceneFittingKind.butterflyValve,
    'checkvalve' || 'check' => PipeSceneFittingKind.checkValve,
    'valve' => PipeSceneFittingKind.valve,
    'blindflange' || 'blind' => PipeSceneFittingKind.blindFlange,
    'flange' => PipeSceneFittingKind.flange,
    'reducer' ||
    'concentricreducer' ||
    'eccentricreducer' =>
      PipeSceneFittingKind.reducer,
    'support' => PipeSceneFittingKind.support,
    'instrument' || 'gauge' || 'manometer' => PipeSceneFittingKind.instrument,
    'spoolbreak' || 'spool' => PipeSceneFittingKind.spoolBreak,
    _ when t.endsWith('valve') => PipeSceneFittingKind.valve,
    _ => PipeSceneFittingKind.other,
  };
}

String fittingKindLabel(PipeSceneFittingKind kind, {bool english = false}) =>
    switch (kind) {
      PipeSceneFittingKind.elbow => english ? 'Elbow' : 'Kolano',
      PipeSceneFittingKind.tee => english ? 'Tee' : 'Trójnik',
      PipeSceneFittingKind.olet => 'Olet',
      PipeSceneFittingKind.valve => english ? 'Valve' : 'Zawór',
      PipeSceneFittingKind.gateValve => english ? 'Gate valve' : 'Zasuwa',
      PipeSceneFittingKind.ballValve => english ? 'Ball valve' : 'Zawór kulowy',
      PipeSceneFittingKind.globeValve =>
        english ? 'Globe valve' : 'Zawór grzybkowy',
      PipeSceneFittingKind.butterflyValve =>
        english ? 'Butterfly valve' : 'Zawór motylkowy',
      PipeSceneFittingKind.checkValve =>
        english ? 'Check valve' : 'Zawór zwrotny',
      PipeSceneFittingKind.flange => english ? 'Flange' : 'Kołnierz',
      PipeSceneFittingKind.blindFlange =>
        english ? 'Blind flange' : 'Kołnierz zaślepiający',
      PipeSceneFittingKind.reducer => english ? 'Reducer' : 'Redukcja',
      PipeSceneFittingKind.support => english ? 'Support' : 'Podpora',
      PipeSceneFittingKind.instrument => english ? 'Instrument' : 'Przyrząd',
      PipeSceneFittingKind.spoolBreak =>
        english ? 'Spool break' : 'Podział spoola',
      PipeSceneFittingKind.other => english ? 'Fitting' : 'Element',
    };

/// One straight centreline run.
class PipeSceneRun {
  const PipeSceneRun({
    required this.id,
    required this.label,
    required this.start,
    required this.end,
    required this.lengthMm,
    required this.directionLabel,
    required this.odMm,
    this.cutMm,
    this.dn,
    this.missingDimension = false,
    this.printConflict = false,
    this.route,
    this.startBodyMm = 0,
    this.endBodyMm = 0,
    this.rootGapMm = 0,
    this.startNode,
    this.endNode,
    this.readBackwards = false,
  });

  final String id;
  final String label;
  final PipeSceneVec start, end;

  /// Printed ISO length. Centre distance can differ by reducer half-lengths.
  final double lengthMm;

  /// Saw length from the CUT engine, or null when the cut is not known.
  final double? cutMm;
  final String directionLabel;

  /// Traversal of a scanner stroke from the chosen end of the pipe.
  /// Geometry, fittings and saved edits keep their source orientation.
  final ({String? from, String? to, bool backwards})? route;

  String get routeDirectionLabel => route?.backwards == true
      ? directionLabelOf(-delta, PipeSceneFrame.geographic)
      : directionLabel;

  final double odMm;
  final int? dn;
  final bool missingDimension;
  final bool printConflict;
  final double startBodyMm, endBodyMm, rootGapMm;
  final String? startNode, endNode;

  /// Notebook reading order. Never change the physical nodes for this.
  final bool readBackwards;
  String? get readingStart => readBackwards ? endNode : startNode;
  String? get readingEnd => readBackwards ? startNode : endNode;

  PipeSceneVec get delta => end - start;
  PipeSceneVec get mid => (start + end) * 0.5;
}

/// Connection at one reducer face. The ray always points out of the
/// fitting, even when the pipe was drawn in the other direction.
typedef ReducerLeg = ({
  String id,
  int? dn,
  double od,
  PipeSceneVec away,
  double? h,
  bool? through,
  double iso,
});

/// A concentric reducer is a physical length between two faces. Keep the
/// printed dimensions and CUT intact, placing the joint at the body centre.
class ReducerBody {
  final PipeSceneVec axis;
  final int largeDn, smallDn;
  final double largeOd, smallOd, length;
  final String largeRun, smallRun;
  final bool _largeThrough, _smallThrough;
  const ReducerBody._(
      this.axis,
      this.largeDn,
      this.smallDn,
      this.largeOd,
      this.smallOd,
      this.length,
      this.largeRun,
      this.smallRun,
      this._largeThrough,
      this._smallThrough);

  double get half => length / 2;
  double correction(String id) {
    if (id == largeRun) return _largeThrough ? -half : half;
    if (id == smallRun) return _smallThrough ? -half : half;
    return 0;
  }

  static ReducerBody? resolve(List<ReducerLeg> legs,
      {int? largeDn, int? smallDn}) {
    if (legs.length != 2) return null;
    final a = legs.first, b = legs.last;
    if (a.id == b.id || a.dn == null || b.dn == null || a.dn == b.dn) {
      return null;
    }
    final (big, small) = a.dn! > b.dn! ? (a, b) : (b, a);
    final axis = small.away.unit, back = big.away.unit;
    if (axis == null ||
        back == null ||
        axis.dot(back) > -.999999 ||
        (largeDn != null && largeDn != big.dn) ||
        (smallDn != null && smallDn != small.dn) ||
        small.dn! <= 0 ||
        big.od <= small.od) {
      return null;
    }
    for (final l in legs) {
      final h = l.h;
      if (h == null ||
          !h.isFinite ||
          h <= 0 ||
          !l.od.isFinite ||
          l.od <= 0 ||
          l.through == null ||
          !l.iso.isFinite ||
          l.iso <= (l.through! ? h : 0)) {
        return null;
      }
    }
    if ((big.h! - small.h!).abs() > .001) return null;
    return ReducerBody._(axis, big.dn!, small.dn!, big.od, small.od, big.h!,
        big.id, small.id, big.through!, small.through!);
  }
}

/// The port dimensions belong to the approved plan, not to the pixel
/// positions of the pipe or the order in which the user drew the legs.
typedef TeeLeg = ({
  String id,
  int? dn,
  double od,
  PipeSceneVec away,
  double? takeout,
  bool? face,
  double iso,
});

class TeeBody {
  final PipeSceneVec axis, branch;
  final int runDn, branchDn;
  final double runOd, branchOd, c, m;
  final String branchId;
  final Set<String> _faces;
  const TeeBody._(this.axis, this.branch, this.runDn, this.branchDn, this.runOd,
      this.branchOd, this.c, this.m, this.branchId, this._faces);

  double reach(String id) => id == branchId ? m : c;
  double correction(String id) => _faces.contains(id) ? reach(id) : 0;

  static TeeBody? resolve(List<TeeLeg> legs,
      {int? runDn,
      int? branchDn,
      String? branchId,
      List<String> runIds = const []}) {
    if (legs.length != 3 || legs.map((l) => l.id).toSet().length != 3) {
      return null;
    }
    for (final l in legs) {
      final takeout = l.takeout;
      if (l.away.unit == null ||
          (l.dn ?? 0) <= 0 ||
          !l.od.isFinite ||
          l.od <= 0 ||
          takeout == null ||
          !takeout.isFinite ||
          takeout <= 0 ||
          l.face == null ||
          !l.iso.isFinite ||
          l.iso <= (l.face! ? 0 : takeout)) {
        return null;
      }
    }
    for (var i = 0; i < 3; i++) {
      final a = legs[i], b = legs[(i + 1) % 3], tap = legs[(i + 2) % 3];
      final axis = a.away.unit!, branch = tap.away.unit!;
      if (axis.dot(b.away.unit!) > -.999999 ||
          axis.dot(branch).abs() > .000001) {
        continue;
      }
      if (a.dn != b.dn ||
          (a.od - b.od).abs() > .001 ||
          (a.takeout! - b.takeout!).abs() > .001 ||
          a.dn! < tap.dn! ||
          (a.dn == tap.dn ? (a.od - tap.od).abs() > .001 : a.od <= tap.od) ||
          a.takeout! <= tap.od / 2 ||
          tap.takeout! <= a.od / 2 ||
          (runDn != null && a.dn != runDn) ||
          (branchDn != null && tap.dn != branchDn) ||
          (branchId != null && tap.id != branchId) ||
          runIds.any((id) => id != a.id && id != b.id)) {
        return null;
      }
      return TeeBody._(axis, branch, a.dn!, tap.dn!, a.od, tap.od, a.takeout!,
          tap.takeout!, tap.id, {
        for (final l in legs)
          if (l.face!) l.id
      });
    }
    return null;
  }
}

class PipeSceneFitting {
  const PipeSceneFitting({
    required this.id,
    required this.kind,
    required this.at,
    this.label = '',
    this.scanRef = '',
    this.dn,
    this.incoming,
    this.outgoing,
    this.branch,
    this.angleDeg,
    this.terminalRunId,
    this.elbowTakeoutMm,
    this.elbowDegrees,
    this.reducer,
    this.tee,
    this.weldNeck,
    this.checkFlange = false,
    this.node,
    this.connection = SceneConnection.sketch,
    this.toolName = '',
  });

  final String id;
  final PipeSceneFittingKind kind;
  final PipeSceneVec at;
  final String label;
  /// Display reference from a scan. Geometry uses the local node instead.
  final String scanRef;
  final int? dn;
  final PipeSceneVec? incoming, outgoing, branch;
  final double? angleDeg;
  final String? terminalRunId;

  /// Distance from the intersection of axes to a weld face, not the radius.
  final double? elbowTakeoutMm, elbowDegrees;
  final ReducerBody? reducer;
  final TeeBody? tee;
  final WeldNeckBody? weldNeck;
  final bool checkFlange;
  bool get missingBody =>
      checkFlange ||
      (kind == PipeSceneFittingKind.tee && tee == null) ||
      (kind == PipeSceneFittingKind.reducer && reducer == null);
  final String? node;
  final SceneConnection connection;
  final String toolName;
}

class PipeScene {
  const PipeScene({
    required this.runs,
    this.omittedRunCount = 0,
    this.dimensionWarnings = const {},
    this.directionWarnings = const {},
    this.reducerWarnings = const {},
    this.canReverseRoute = false,
    required this.fittings,
    required this.frame,
    this.drawingYaw,
    this.inferBends = true,
    this.elbowIssues = const {},
    required this.warnings,
    required this.title,
  });

  /// Index into warnings → original segment ID, even when there is no
  /// drawable run. Never infer the editor target from a translated message.
  final Map<int, String> dimensionWarnings;

  /// An incomplete projection needs the direction editor, not another length.
  final Map<int, String> directionWarnings;

  /// Warning index → reducer ID. These need a face choice, not a new ISO.
  final Map<int, String> reducerWarnings;
  final List<PipeSceneRun> runs;
  final int omittedRunCount;
  final bool canReverseRoute;
  final List<PipeSceneFitting> fittings;
  final PipeSceneFrame frame;
  final double? drawingYaw;
  final bool inferBends;
  final Map<String, String> elbowIssues;
  Iterable<String> get hiddenElbows => elbowIssues.keys;
  final List<String> warnings;
  final String title;

  bool get isEmpty => runs.isEmpty;

  ({PipeSceneVec min, PipeSceneVec max}) get bounds {
    if (runs.isEmpty) {
      return (min: PipeSceneVec.zero, max: PipeSceneVec.zero);
    }
    var minX = runs.first.start.x,
        minY = runs.first.start.y,
        minZ = runs.first.start.z;
    var maxX = minX, maxY = minY, maxZ = minZ;
    void eat(PipeSceneVec p) {
      minX = math.min(minX, p.x);
      minY = math.min(minY, p.y);
      minZ = math.min(minZ, p.z);
      maxX = math.max(maxX, p.x);
      maxY = math.max(maxY, p.y);
      maxZ = math.max(maxZ, p.z);
    }

    for (final run in runs) {
      eat(run.start);
      eat(run.end);
    }
    for (final fitting in fittings) {
      eat(fitting.at);
    }
    return (
      min: PipeSceneVec(minX, minY, minZ),
      max: PipeSceneVec(maxX, maxY, maxZ)
    );
  }

  PipeSceneVec get centre {
    final b = bounds;
    return (b.min + b.max) * 0.5;
  }

  double get spanMm {
    final b = bounds;
    return math.max(1.0, (b.max - b.min).length);
  }

  /// Compact totals for the 3D preview chip. Lengths stay the stored ISO
  /// millimetres; CUT is summed only from values the cut engine already gave.
  PipeSceneSummary get summary => PipeSceneSummary.fromScene(this);
}

/// Source IDs define connectivity even where two different vertices land
/// on the same XYZ coordinates. Geometry is a fallback for older hand-built
/// scenes that carry no topology at all.
class SceneEnd {
  const SceneEnd(this.run, this.atStart);
  final PipeSceneRun run;
  final bool atStart;
  String? get node => atStart ? run.startNode : run.endNode;
  PipeSceneVec get point => atStart ? run.start : run.end;
  PipeSceneVec get intoJoint => atStart ? -run.delta : run.delta;
}

class SceneJoint {
  SceneJoint(this.node, this.at, this.inferBends);
  final bool inferBends;
  final String? node;
  final PipeSceneVec at;
  final ends = <SceneEnd>[];
  final parts = <PipeSceneFitting>[];

  bool get bend {
    if (!inferBends && parts.isEmpty) return false;
    if (ends.length != 2 || identical(ends.first.run, ends.last.run)) {
      return false;
    }
    if (parts.isNotEmpty &&
        (parts.length != 1 ||
            parts.single.kind != PipeSceneFittingKind.elbow)) {
      return false;
    }
    final angle = sceneBendAngleDeg(ends.first.intoJoint, -ends.last.intoJoint);
    return angle.isFinite && angle >= 8 && angle <= 172;
  }

  static Iterable<SceneJoint> of(PipeScene scene) {
    final named = <String, SceneJoint>{};
    final legacy = <SceneJoint>[];
    SceneJoint group(String? node, PipeSceneVec point) {
      if (node != null) {
        return named.putIfAbsent(
            node, () => SceneJoint(node, point, scene.inferBends));
      }
      for (final j in legacy) {
        if ((j.at - point).length <= .8) return j;
      }
      final result = SceneJoint(null, point, scene.inferBends);
      legacy.add(result);
      return result;
    }

    for (final run in scene.runs) {
      for (final start in [true, false]) {
        final end = SceneEnd(run, start);
        group(end.node, end.point).ends.add(end);
      }
    }
    for (final part in scene.fittings) {
      if (part.kind == PipeSceneFittingKind.support ||
          part.kind == PipeSceneFittingKind.instrument ||
          part.kind == PipeSceneFittingKind.spoolBreak) {
        continue;
      }
      group(part.node, part.at).parts.add(part);
    }
    return named.values.followedBy(legacy);
  }
}

/// Estimated pipe-to-fitting joints only. This is not a weld register.
enum SceneConnection { welded, mechanical, unknown, sketch }

/// Route totals shown on the 3D preview. Never invents a missing CUT.
class PipeSceneSummary {
  const PipeSceneSummary({
    required this.runCount,
    this.omittedRunCount = 0,
    required this.isoTotalMm,
    this.disputedRunCount = 0,
    required this.cutTotalMm,
    required this.cutKnownCount,
    required this.fittingCount,
    required this.weldCount,
    this.incompleteJoints = false,
  });

  final int runCount;
  final int omittedRunCount;
  int get sourceRunCount => runCount + omittedRunCount;
  final double isoTotalMm;
  final int disputedRunCount;

  /// Sum of known CUT lengths, or null when no run carries a usable CUT.
  final double? cutTotalMm;
  final int cutKnownCount;
  final int fittingCount;
  final int weldCount;
  final bool incompleteJoints;

  factory PipeSceneSummary.fromScene(PipeScene scene) {
    var iso = 0.0;
    var cut = 0.0;
    var cutKnown = 0;
    var disputed = 0;
    for (final run in scene.runs) {
      if (run.printConflict) disputed++;
      if (run.lengthMm.isFinite && run.lengthMm > 0) iso += run.lengthMm;
      final cutMm = run.cutMm;
      if (cutMm != null && cutMm.isFinite && cutMm > 0) {
        cut += cutMm;
        cutKnown++;
      }
    }
    var fittings = 0, welds = 0;
    var incomplete = false;
    for (final joint in SceneJoint.of(scene)) {
      if (joint.parts.isEmpty) {
        if (!scene.inferBends && joint.ends.length > 1) incomplete = true;
        if (joint.bend) {
          fittings++;
          welds += 2;
        }
        continue;
      }
      for (final part in joint.parts) {
        if (part.kind != PipeSceneFittingKind.other || part.toolName == 'cap') {
          fittings++;
        }
      }
      if (joint.parts.length != 1 || joint.ends.isEmpty) {
        incomplete = true;
        continue;
      }
      final part = joint.parts.single;
      if (part.toolName == 'weld' || part.toolName == 'fieldWeld') {
        welds++;
        continue;
      }
      if (part.kind == PipeSceneFittingKind.blindFlange ||
          part.connection == SceneConnection.mechanical) {
        continue;
      }
      if (part.connection == SceneConnection.unknown ||
          (part.kind == PipeSceneFittingKind.other && part.toolName != 'cap')) {
        incomplete = true;
        continue;
      }
      // A branch outlet sits on the header wall. The two header halves
      // denote one continuous pipe, not two additional end welds.
      if (part.kind == PipeSceneFittingKind.olet) {
        incomplete = true;
        continue;
      }
      final maxPorts = switch (part.kind) {
        PipeSceneFittingKind.tee => 3,
        PipeSceneFittingKind.flange || PipeSceneFittingKind.other => 1,
        _ => 2
      };
      if (joint.ends.length > maxPorts) {
        incomplete = true;
        continue;
      }
      welds += joint.ends.length;
    }
    return PipeSceneSummary(
      runCount: scene.runs.length,
      omittedRunCount: scene.omittedRunCount,
      isoTotalMm: iso,
      disputedRunCount: disputed,
      cutTotalMm: cutKnown == 0 ? null : cut,
      cutKnownCount: cutKnown,
      fittingCount: fittings,
      weldCount: welds,
      incompleteJoints: incomplete || scene.omittedRunCount > 0,
    );
  }
}

/// Outside diameter used only to draw the pipe body. Prefers the ASME/EN
/// common row for [dn]; unknown sizes fall back to DN50 so the preview stays
/// readable without inventing a fabrication dimension.
double previewOdMm(int? dn) => nominalOdMm(dn) ?? 60.3;

/// Body dimensions must never inherit the display-only fallback OD.
double? nominalOdMm(int? dn) {
  if (dn != null) {
    NpsRow? fallback;
    for (final row in kNpsTable) {
      if (row.dn != dn) continue;
      if (row.series == OdSeries.asmeAndEn1) return row.odMm;
      fallback ??= row;
    }
    if (fallback != null) return fallback.odMm;
  }
  return null;
}

/// Direction label of a unit vector in the scene frame.
String directionLabelOf(PipeSceneVec direction, PipeSceneFrame frame) {
  final u = direction.unit;
  if (u == null) return '?';
  // Use the compass names from the direction picker only for true
  // horizontal bisectors. A rolling or unequal offset needs its axes.
  if (frame == PipeSceneFrame.geographic &&
      u.z.abs() < 1e-6 &&
      (u.x.abs() - u.y.abs()).abs() < 1e-6) {
    return "${u.y > 0 ? 'N' : 'S'}${u.x > 0 ? 'E' : 'W'}";
  }
  final axes = frame == PipeSceneFrame.geographic
      ? const [
          (PipeSceneVec.east, 'E', 'W'),
          (PipeSceneVec.north, 'N', 'S'),
          (PipeSceneVec.up, 'UP', 'DOWN'),
        ]
      : const [
          (PipeSceneVec.east, '+I', '−I'),
          (PipeSceneVec.north, '+II', '−II'),
          (PipeSceneVec.up, '+III', '−III'),
        ];
  final parts = <String>[];
  for (final (axis, plus, minus) in axes) {
    final c = u.dot(axis);
    if (c.abs() < 1e-6) continue;
    parts.add(c >= 0 ? plus : minus);
  }
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.single;
  return parts.join('/');
}

/// Angle in degrees between two directions, 0…180. NaN if either is zero.
double sceneBendAngleDeg(PipeSceneVec a, PipeSceneVec b) {
  final ua = a.unit, ub = b.unit;
  if (ua == null || ub == null) return double.nan;
  final c = ua.dot(ub).clamp(-1.0, 1.0);
  return math.acos(c) * 180 / math.pi;
}
