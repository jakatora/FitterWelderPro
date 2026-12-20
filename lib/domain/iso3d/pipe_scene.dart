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
import '../../services/scan_geometry.dart';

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

String fittingKindLabel(PipeSceneFittingKind kind) => switch (kind) {
      PipeSceneFittingKind.elbow => 'Kolano',
      PipeSceneFittingKind.tee => 'Trójnik',
      PipeSceneFittingKind.olet => 'Olet',
      PipeSceneFittingKind.valve => 'Zawór',
      PipeSceneFittingKind.gateValve => 'Zasuwa',
      PipeSceneFittingKind.ballValve => 'Zawór kulowy',
      PipeSceneFittingKind.globeValve => 'Zawór grzybkowy',
      PipeSceneFittingKind.butterflyValve => 'Zawór motylkowy',
      PipeSceneFittingKind.checkValve => 'Zawór zwrotny',
      PipeSceneFittingKind.flange => 'Kołnierz',
      PipeSceneFittingKind.blindFlange => 'Kołnierz zaślepiający',
      PipeSceneFittingKind.reducer => 'Redukcja',
      PipeSceneFittingKind.support => 'Podpora',
      PipeSceneFittingKind.instrument => 'Przyrząd',
      PipeSceneFittingKind.spoolBreak => 'Podział spoola',
      PipeSceneFittingKind.other => 'Element',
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
    this.spoolId,
  });

  final String id;
  final String label;
  final PipeSceneVec start, end;

  /// ISO / centreline length used to place [end], millimetres.
  final double lengthMm;

  /// Saw length from the CUT engine, or null when the cut is not known.
  final double? cutMm;
  final String directionLabel;
  final double odMm;
  final int? dn;
  final bool missingDimension;

  /// Prefab spool (`SP-01`…) when the notebook route was split; otherwise null.
  final String? spoolId;

  PipeSceneVec get delta => end - start;
  PipeSceneVec get mid => (start + end) * 0.5;
}

class PipeSceneFitting {
  const PipeSceneFitting({
    required this.id,
    required this.kind,
    required this.at,
    this.label = '',
    this.dn,
    this.incoming,
    this.outgoing,
    this.branch,
    this.angleDeg,
    this.toolName = '',
    this.spoolId,
    this.spoolIds = const [],
  });

  final String id;
  final PipeSceneFittingKind kind;
  final PipeSceneVec at;
  final String label;
  final int? dn;
  final PipeSceneVec? incoming, outgoing, branch;
  final double? angleDeg;
  final String toolName;
  final String? spoolId;
  final List<String> spoolIds;

  bool belongsToSpool(String spoolId) =>
      this.spoolId == spoolId || spoolIds.contains(spoolId);
}

class PipeScene {
  const PipeScene({
    required this.runs,
    required this.fittings,
    required this.frame,
    required this.warnings,
    required this.title,
    this.shopWeldCount = 0,
    this.fieldWeldCount = 0,
    this.spoolShopWeldCount = const {},
    this.spoolFieldWeldCount = const {},
  });

  final List<PipeSceneRun> runs;
  final List<PipeSceneFitting> fittings;
  final PipeSceneFrame frame;
  final List<String> warnings;
  final String title;
  final int shopWeldCount;
  final int fieldWeldCount;
  final Map<String, int> spoolShopWeldCount;
  final Map<String, int> spoolFieldWeldCount;

  bool get isEmpty => runs.isEmpty;

  List<String> get spoolIds {
    final ids = <String>{
      for (final run in runs)
        if (run.spoolId != null) run.spoolId!,
    }.toList()
      ..sort();
    return ids;
  }

  bool get hasSpoolSplit => spoolIds.length > 1;

  /// Scene limited to one spool. Other runs stay in the model so the preview
  /// can dim them; [summaryFor] then totals only the active spool.
  PipeSceneSummary summaryFor(String? spoolId) =>
      PipeSceneSummary.fromScene(this, spoolId: spoolId);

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

  PipeScene withSpools({
    required Map<String, String> runSpool,
    required Map<String, List<String>> fittingSpools,
    int shopWeldCount = 0,
    int fieldWeldCount = 0,
    Map<String, int> spoolShopWeldCount = const {},
    Map<String, int> spoolFieldWeldCount = const {},
  }) {
    return PipeScene(
      runs: [
        for (final run in runs)
          PipeSceneRun(
            id: run.id,
            label: run.label,
            start: run.start,
            end: run.end,
            lengthMm: run.lengthMm,
            cutMm: run.cutMm,
            directionLabel: run.directionLabel,
            odMm: run.odMm,
            dn: run.dn,
            missingDimension: run.missingDimension,
            spoolId: runSpool[run.id] ?? run.spoolId,
          ),
      ],
      fittings: [
        for (final fitting in fittings)
          PipeSceneFitting(
            id: fitting.id,
            kind: fitting.kind,
            at: fitting.at,
            label: fitting.label,
            dn: fitting.dn,
            incoming: fitting.incoming,
            outgoing: fitting.outgoing,
            branch: fitting.branch,
            angleDeg: fitting.angleDeg,
            toolName: fitting.toolName,
            spoolId: (fittingSpools[fitting.id] ?? const []).isEmpty
                ? fitting.spoolId
                : fittingSpools[fitting.id]!.first,
            spoolIds: fittingSpools[fitting.id] ?? fitting.spoolIds,
          ),
      ],
      frame: frame,
      warnings: warnings,
      title: title,
      shopWeldCount: shopWeldCount,
      fieldWeldCount: fieldWeldCount,
      spoolShopWeldCount: spoolShopWeldCount,
      spoolFieldWeldCount: spoolFieldWeldCount,
    );
  }
}

/// Route totals shown on the 3D preview. Never invents a missing CUT.
class PipeSceneSummary {
  const PipeSceneSummary({
    required this.runCount,
    required this.isoTotalMm,
    required this.cutTotalMm,
    required this.cutKnownCount,
    required this.fittingCount,
    required this.weldCount,
    this.shopWeldCount = 0,
    this.fieldWeldCount = 0,
    this.spoolId,
  });

  final int runCount;
  final double isoTotalMm;

  /// Sum of known CUT lengths, or null when no run carries a usable CUT.
  final double? cutTotalMm;
  final int cutKnownCount;
  final int fittingCount;
  final int weldCount;
  final int shopWeldCount;
  final int fieldWeldCount;
  final String? spoolId;

  factory PipeSceneSummary.fromScene(PipeScene scene, {String? spoolId}) {
    var iso = 0.0;
    var cut = 0.0;
    var cutKnown = 0;
    var runCount = 0;
    for (final run in scene.runs) {
      if (spoolId != null && run.spoolId != spoolId) continue;
      runCount++;
      if (run.lengthMm.isFinite && run.lengthMm > 0) iso += run.lengthMm;
      final cutMm = run.cutMm;
      if (cutMm != null && cutMm.isFinite && cutMm > 0) {
        cut += cutMm;
        cutKnown++;
      }
    }
    var fittings = 0;
    var welds = _impliedElbowWelds(scene, spoolId: spoolId);
    for (final fitting in scene.fittings) {
      if (spoolId != null && !fitting.belongsToSpool(spoolId)) continue;
      final kind = fitting.kind;
      if (kind == PipeSceneFittingKind.support ||
          kind == PipeSceneFittingKind.instrument ||
          kind == PipeSceneFittingKind.spoolBreak) {
        continue;
      }
      fittings++;
      if (kind == PipeSceneFittingKind.flange ||
          kind == PipeSceneFittingKind.blindFlange ||
          kind == PipeSceneFittingKind.olet) {
        welds += 1;
      } else if (kind == PipeSceneFittingKind.tee) {
        welds += 3;
      } else if (kind == PipeSceneFittingKind.valve ||
          kind == PipeSceneFittingKind.gateValve ||
          kind == PipeSceneFittingKind.ballValve ||
          kind == PipeSceneFittingKind.globeValve ||
          kind == PipeSceneFittingKind.butterflyValve ||
          kind == PipeSceneFittingKind.checkValve ||
          kind == PipeSceneFittingKind.reducer) {
        welds += 2;
      }
    }
    final shop = spoolId == null
        ? scene.shopWeldCount
        : (scene.spoolShopWeldCount[spoolId] ?? 0);
    final field = spoolId == null
        ? scene.fieldWeldCount
        : (scene.spoolFieldWeldCount[spoolId] ?? 0);
    return PipeSceneSummary(
      runCount: spoolId == null ? scene.runs.length : runCount,
      isoTotalMm: iso,
      cutTotalMm: cutKnown == 0 ? null : cut,
      cutKnownCount: cutKnown,
      fittingCount: fittings,
      weldCount: welds,
      shopWeldCount: shop,
      fieldWeldCount: field,
      spoolId: spoolId,
    );
  }
}

int _impliedElbowWelds(PipeScene scene, {String? spoolId}) {
  const tol = 0.8;
  var joints = 0;
  final ends = <PipeSceneVec>[
    for (final run in scene.runs)
      if (spoolId == null || run.spoolId == spoolId) ...[run.start, run.end],
  ];
  final used = <int>{};
  for (var i = 0; i < ends.length; i++) {
    if (!used.add(i)) continue;
    var n = 1;
    for (var j = i + 1; j < ends.length; j++) {
      if (used.contains(j)) continue;
      if ((ends[j] - ends[i]).length <= tol) {
        used.add(j);
        n++;
      }
    }
    if (n == 2) joints++;
  }
  return joints * 2;
}

/// Outside diameter used only to draw the pipe body. Prefers the ASME/EN
/// common row for [dn]; unknown sizes fall back to DN50 so the preview stays
/// readable without inventing a fabrication dimension.
double previewOdMm(int? dn) {
  if (dn != null) {
    NpsRow? fallback;
    for (final row in kNpsTable) {
      if (row.dn != dn) continue;
      if (row.series == OdSeries.asmeAndEn1) return row.odMm;
      fallback ??= row;
    }
    if (fallback != null) return fallback.odMm;
  }
  return 60.3;
}

/// Direction label of a unit vector in the scene frame.
String directionLabelOf(PipeSceneVec direction, PipeSceneFrame frame) {
  final u = direction.unit;
  if (u == null) return '?';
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
