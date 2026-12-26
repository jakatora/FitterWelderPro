/// Builds a [PipeScene] from an ISO notebook sketch.
///
/// Paper coordinates only decide connectivity and heading. Physical length is
/// the typed ISO dimension in millimetres. A pipe without a readable dimension
/// is left out of the solid model and reported — the preview never invents a
/// length from the drawn line.
library;

import 'dart:ui' show Offset;

import '../../services/iso_parser.dart';
import '../iso_notebook/spatial_route.dart';
import '../iso_notebook/tee_route.dart';
import 'iso_north_mapping.dart';
import 'elbow_arc.dart';
import 'pipe_scene.dart';

class NotebookPipeInput {
  const NotebookPipeInput({
    required this.id,
    required this.ax,
    required this.ay,
    required this.bx,
    required this.by,
    this.iso,
    this.cutMm,
    this.takeoutA,
    this.takeoutB,
    this.faceA,
    this.faceB,
    this.throughA,
    this.throughB,
    this.gapMm = 0,
    this.spatialDirection,
    this.dn,
    this.label,
    this.dimensionWarning,
  });

  final String id;
  final double ax, ay, bx, by;
  final String? iso;
  final double? cutMm;
  final bool? throughA, throughB;
  final double? takeoutA, takeoutB;
  final bool? faceA, faceB;
  final double gapMm;
  final IsoSpatialVector? spatialDirection;
  final int? dn;
  final String? label;
  final String? dimensionWarning;

  Offset get a => Offset(ax, ay);
  Offset get b => Offset(bx, by);
}

class NotebookFittingInput {
  const NotebookFittingInput({
    required this.id,
    required this.x,
    required this.y,
    required this.toolName,
    this.dn,
    this.label = '',
    this.scanRef = '',
    this.spatialBend,
    this.dnOut,
    this.bodyLengthMm,
    this.elbowTakeoutMm,
    this.weldNeck = false,
    this.spatialTee,
    this.firstHeading,
    this.secondHeading,
  });

  final String id;
  final double x, y;
  final String toolName;
  final int? dnOut;
  final double? bodyLengthMm, elbowTakeoutMm;
  final bool weldNeck;
  final int? dn;
  final String label;
  final String scanRef;
  final IsoSpatialElbow? spatialBend;
  final IsoSpatialTee? spatialTee;
  final int? firstHeading, secondHeading;

  // Paper leg headings point away from the node, while a spatial bend's
  // incoming direction points towards the node. Never infer a 45° slope.
  ({IsoSpatialVector a, IsoSpatialVector b})? get gridLegs {
    final a = firstHeading, b = secondHeading;
    if (a == null ||
        b == null ||
        a < 0 ||
        b < 0 ||
        a > 5 ||
        b > 5 ||
        a % 3 == b % 3) {
      return null;
    }
    return (
      a: IsoSpatialVector.gridHeading(a),
      b: IsoSpatialVector.gridHeading(b)
    );
  }

  IsoSpatialElbow? get bend {
    final legs = gridLegs;
    return spatialBend ??
        (toolName == 'elbow90' && legs != null
            ? IsoSpatialElbow(incoming: legs.a * -1, outgoing: legs.b)
            : null);
  }

  IsoSpatialTee? get tee {
    final legs = gridLegs;
    return spatialTee ??
        (toolName == 'tee' && legs != null
            ? IsoSpatialTee(run: legs.b, branch: legs.a)
            : null);
  }

  Offset get pos => Offset(x, y);
}

class _Node {
  _Node(this.paper);
  final Offset paper;
  PipeSceneVec? world;
}

double? _isoMm(String? iso) {
  if (iso == null || iso.trim().isEmpty) return null;
  try {
    final mm = parseIsoExpression(iso);
    return mm.isFinite && mm > 0 ? mm : null;
  } catch (_) {
    return null;
  }
}

IsoSpatialVector? _directionOf(NotebookPipeInput pipe) {
  final stored = pipe.spatialDirection;
  if (stored != null) {
    try {
      return stored.unit;
    } catch (_) {
      return null;
    }
  }
  final heading = closestIsoHeading(pipe.bx - pipe.ax, pipe.by - pipe.ay);
  if (heading == null) return null;
  return IsoSpatialVector.gridHeading(heading);
}

int _nodeIndex(List<_Node> nodes, Offset p, double tol) {
  for (var i = 0; i < nodes.length; i++) {
    if ((nodes[i].paper - p).distance <= tol) return i;
  }
  nodes.add(_Node(p));
  return nodes.length - 1;
}

PipeSceneFittingKind _kindOf(String tool) => fittingKindOf(tool);

bool _inlineFitting(String tool) =>
    tool == 'support' || tool == 'instrument' || tool == 'spoolBreak';

/// Places a support, instrument or spool break on the nearest pipe, including
/// mid-run. The paper fraction is applied to that pipe's 3D centreline.
({PipeSceneVec at, PipeSceneVec axis})? _placeOnRun(
  NotebookFittingInput fitting,
  List<({NotebookPipeInput pipe, PipeSceneVec start, PipeSceneVec end})> placed,
  double tol,
) {
  ({PipeSceneVec at, PipeSceneVec axis})? best;
  var bestDist = tol;
  for (final item in placed) {
    final a = item.pipe.a;
    final b = item.pipe.b;
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 < 1e-6) continue;
    final t =
        (((fitting.pos - a).dx * ab.dx + (fitting.pos - a).dy * ab.dy) / len2)
            .clamp(0.0, 1.0);
    final foot = a + ab * t;
    final dist = (fitting.pos - foot).distance;
    if (dist > bestDist) continue;
    bestDist = dist;
    final axis = (item.end - item.start).unit ?? PipeSceneVec.east;
    best = (at: item.start + (item.end - item.start) * t, axis: axis);
  }
  return best;
}

/// Reconstruct the notebook route in 3D.
PipeScene buildNotebookPipeScene({
  required List<NotebookPipeInput> pipes,
  bool english = false,
  List<NotebookFittingInput> fittings = const [],
  int? northDir,
  double jointTolerance = 14.4,
  String title = 'Zeszyt ISO',
  // The full sketch also sees pipes omitted from 3D due to missing values.
  Set<String>? reversedReadingIds,
}) {
  final mapping =
      northDir == null ? null : IsoNorthMapping.fromNorthDir(northDir);
  final frame =
      mapping == null ? PipeSceneFrame.notebookGrid : PipeSceneFrame.geographic;
  final warnings = <String>[];
  final dimensionWarnings = <int, String>{};
  final nodes = <_Node>[];
  final usable = <({
    NotebookPipeInput pipe,
    int a,
    int b,
    IsoSpatialVector dir,
    double mm
  })>[];

  for (final pipe in pipes) {
    if (pipe.dimensionWarning case final reason?) {
      warnings.add('${pipe.label ?? pipe.id} · $reason');
    }
    final dir = _directionOf(pipe);
    final mm = _isoMm(pipe.iso);
    if (dir == null) {
      warnings.add(english
          ? 'Run ${pipe.label ?? pipe.id}: ambiguous 3D direction.'
          : 'Odcinek ${pipe.label ?? pipe.id}: brak jednoznacznego kierunku 3D.');
      continue;
    }
    if (mm == null) {
      dimensionWarnings[warnings.length] = pipe.id;
      warnings.add(english
          ? 'Run ${pipe.label ?? pipe.id}: missing ISO dimension. Sketch length ignored.'
          : 'Odcinek ${pipe.label ?? pipe.id}: brak wymiaru ISO — nie rysuję długości z papieru.');
      continue;
    }
    if (pipe.spatialDirection != null) {
      final projected = dir.projected;
      final paper = Offset(pipe.bx - pipe.ax, pipe.by - pipe.ay);
      final paperLen = paper.distance;
      if (paperLen > 1e-9) {
        final align = (projected.x * paper.dx + projected.y * paper.dy) /
            (Offset(projected.x, projected.y).distance * paperLen);
        if (!align.isFinite || align < 1 - 1e-6) {
          warnings.add(english
              ? 'Run ${pipe.label ?? pipe.id}: 3D direction conflicts with the sketch.'
              : 'Odcinek ${pipe.label ?? pipe.id}: kierunek 3D nie zgadza się z linią na szkicu.');
          continue;
        }
      }
    }
    usable.add((
      pipe: pipe,
      a: _nodeIndex(nodes, pipe.a, jointTolerance),
      b: _nodeIndex(nodes, pipe.b, jointTolerance),
      dir: dir,
      mm: mm,
    ));
  }

  if (usable.isEmpty) {
    return PipeScene(
      runs: const [],
      omittedRunCount: pipes.length,
      dimensionWarnings: Map.unmodifiable(dimensionWarnings),
      fittings: const [],
      frame: frame,
      warnings: warnings,
      title: title,
    );
  }

  final bodies = <int, ReducerBody>{};
  for (final fitting in fittings
      .where((f) => _kindOf(f.toolName) == PipeSceneFittingKind.reducer)) {
    final node = nodes
        .indexWhere((n) => (n.paper - fitting.pos).distance <= jointTolerance);
    final legs = <ReducerLeg>[];
    if (node >= 0) {
      for (final edge in usable) {
        if (edge.a != node && edge.b != node) continue;
        final forward = edge.a == node;
        final pipe = edge.pipe;
        legs.add((
          id: pipe.id,
          dn: pipe.dn,
          od: nominalOdMm(pipe.dn) ?? double.nan,
          away: notebookVectorToScene(
              forward ? edge.dir : edge.dir * -1, mapping),
          h: fitting.bodyLengthMm,
          through: forward ? pipe.throughA : pipe.throughB,
          iso: edge.mm
        ));
      }
    }
    final eccentric = fitting.label.toUpperCase().contains('ECC');
    final profile = eccentric
        ? null
        : ReducerBody.resolve(legs,
            largeDn: fitting.dn, smallDn: fitting.dnOut);
    if (profile != null) {
      bodies[node] = profile;
    } else {
      warnings.add(english
          ? (eccentric
              ? 'Eccentric reducer: offset not modelled.'
              : 'Reducer: check both pipe sizes, length and dimension stops. Body hidden.')
          : (eccentric
              ? 'Redukcja mimośrodowa. Przesunięcie osi nie jest pokazane.'
              : 'Redukcja. Sprawdź DN obu rur, długość i końce wymiarów. Korpus ukryty.'));
    }
  }
  final tees = <int, TeeBody>{};
  for (final fitting in fittings.where((f) => f.toolName == 'tee')) {
    final node = nodes
        .indexWhere((n) => (n.paper - fitting.pos).distance <= jointTolerance);
    if (node < 0) continue;
    final legs = <TeeLeg>[];
    for (final edge in usable) {
      if (edge.a != node && edge.b != node) continue;
      final forward = edge.a == node;
      final p = edge.pipe;
      legs.add((
        id: p.id,
        dn: p.dn,
        od: nominalOdMm(p.dn) ?? double.nan,
        away:
            notebookVectorToScene(forward ? edge.dir : edge.dir * -1, mapping),
        takeout: forward ? p.takeoutA : p.takeoutB,
        face: forward ? p.faceA : p.faceB,
        iso: edge.mm
      ));
    }
    final profile =
        TeeBody.resolve(legs, runDn: fitting.dn, branchDn: fitting.dnOut);
    if (profile != null && !bodies.containsKey(node)) {
      tees[node] = profile;
    } else if (legs.length == 3 && legs.any((l) => l.takeout != null)) {
      warnings.add(english
          ? 'Tee. Check sizes, dimensions and directions at all three ports.'
          : 'Trójnik. Sprawdź DN, wymiary i kierunki trzech przyłączy.');
    }
  }
  final necks = <int, WeldNeckBody>{};
  final checkFlanges = <String>{};
  for (final f in fittings.where((f) => f.toolName == 'flange' && f.weldNeck)) {
    final node =
        nodes.indexWhere((n) => (n.paper - f.pos).distance <= jointTolerance);
    if (node < 0) continue;
    final edge = usable.where((e) => e.a == node || e.b == node).singleOrNull;
    if (edge == null) continue;
    final forward = edge.a == node;
    final p = edge.pipe;
    final profile = WeldNeckBody.resolve(
        towardFace:
            notebookVectorToScene(forward ? edge.dir * -1 : edge.dir, mapping),
        dn: p.dn,
        fittingDn: f.dn,
        od: nominalOdMm(p.dn),
        length: f.bodyLengthMm,
        through: forward ? p.throughA : p.throughB,
        iso: edge.mm);
    if (profile != null) {
      necks[node] = profile;
    } else {
      checkFlanges.add(f.id);
    }
  }
  // A dimension to a weld face does not include that elbow's take-out.
  // Place its virtual intersection farther away, then trim the solid once.
  final faceExtra = <String, double>{};
  for (final f in fittings.where((f) => (f.elbowTakeoutMm ?? 0) > 0)) {
    final node =
        nodes.indexWhere((n) => (n.paper - f.pos).distance <= jointTolerance);
    if (node < 0) continue;
    for (final edge in usable) {
      final p = edge.pipe;
      if ((edge.a == node && p.faceA == true) ||
          (edge.b == node && p.faceB == true)) {
        faceExtra[p.id] = (faceExtra[p.id] ?? 0) + f.elbowTakeoutMm!;
      }
    }
  }
  double span(int a, int b, String id, double iso) =>
      iso +
      (faceExtra[id] ?? 0) +
      (necks[a]?.correction ?? 0) +
      (necks[b]?.correction ?? 0) +
      (tees[a]?.correction(id) ?? 0) +
      (tees[b]?.correction(id) ?? 0) +
      (bodies[a]?.correction(id) ?? 0) +
      (bodies[b]?.correction(id) ?? 0);

  // Place every connected component. The first unused node of a component
  // sits at the origin of that component, then at a shifted origin so two
  // separate runs do not occupy the same point.
  final conflicting = <String>{};
  var separate = false;
  var componentShift = PipeSceneVec.zero;
  final readBackwards = reversedReadingIds ?? <String>{};
  final branchIds = {for (final tee in tees.values) tee.branchId};
  final degree = List<int>.filled(nodes.length, 0);
  for (final edge in usable) {
    degree[edge.a]++;
    degree[edge.b]++;
  }
  final remaining = [...usable];
  while (remaining.isNotEmpty) {
    final seed = remaining.first;
    final startNode = nodes[seed.a];
    startNode.world ??= componentShift;
    // Only enqueue nodes after their world position is known.
    final queue = <int>[seed.a];
    final seen = <int>{};
    while (queue.isNotEmpty) {
      final nodeId = queue.removeLast();
      if (!seen.add(nodeId)) continue;
      final here = nodes[nodeId].world;
      if (here == null) continue;
      for (final edge in usable) {
        if (edge.a != nodeId && edge.b != nodeId) continue;
        final forward = edge.a == nodeId;
        final to = forward ? edge.b : edge.a;
        final signed = forward ? edge.dir : edge.dir * -1;
        final delta = notebookVectorToScene(signed, mapping) *
            span(edge.a, edge.b, edge.pipe.id, edge.mm);
        final next = here + delta;
        final existing = nodes[to].world;
        if (existing == null) {
          nodes[to].world = next;
          queue.add(to);
        } else if ((existing - next).length > 0.6 &&
            conflicting.add(edge.pipe.id)) {
          warnings.add(english
              ? 'Run ${edge.pipe.label ?? edge.pipe.id}: dimension chain does not close (${(existing - next).length.toStringAsFixed(1)} mm).'
              : 'Odcinek ${edge.pipe.label ?? edge.pipe.id}: łańcuch wymiarów nie zamyka się (${(existing - next).length.toStringAsFixed(1)} mm).');
        }
      }
    }
    // A branch may have been drawn first, even from its free end. Anchor
    // this component to the inlet of the through run, as in the scanner.
    // A/B coordinates stay in drawing order for fittings and take-outs.
    // Only the direction caption follows the reader along the route.
    final joints = seen.where(tees.containsKey);
    if (joints.isNotEmpty) {
      int? start;
      final joint = joints.singleOrNull;
      if (joint != null) {
        final branch = tees[joint]!.branchId;
        final path = openTeeRoute<int>(
          edges: [for (final e in remaining) (a: e.a, b: e.b)],
          same: (a, b) => a == b,
          joint: joint,
          branchIndex: remaining.indexWhere((e) => e.pipe.id == branch),
        );
        if (path != null) {
          if (reversedReadingIds == null && usable.length == pipes.length) {
            for (final step in path) {
              if (step.reversed) readBackwards.add(remaining[step.index].pipe.id);
            }
          }
          final first = remaining[path.first.index];
          start = path.first.reversed ? first.b : first.a;
        }
      }
      start ??= remaining
          .where((edge) =>
              seen.contains(edge.a) &&
              degree[edge.a] == 1 &&
              !branchIds.contains(edge.pipe.id))
          .firstOrNull
          ?.a;
      if (start != null && start != seed.a) {
        final shift = componentShift - nodes[start].world!;
        for (final id in seen) {
          nodes[id].world = nodes[id].world! + shift;
        }
      }
    }
    remaining.removeWhere(
        (edge) => nodes[edge.a].world != null && nodes[edge.b].world != null);
    if (remaining.isNotEmpty) {
      separate = true;
      componentShift =
          componentShift + PipeSceneVec(0, _sceneSpanGuess(nodes), 0);
    }
  }

  if (separate) {
    warnings.add(english
        ? 'Separate routes. The distance between them is schematic.'
        : 'Osobne trasy. Odstęp między nimi jest umowny.');
  }
  final runs = <PipeSceneRun>[];
  for (final edge in usable) {
    if (conflicting.contains(edge.pipe.id)) continue;
    final start = nodes[edge.a].world;
    final end = nodes[edge.b].world;
    if (start == null || end == null) {
      warnings.add(english
          ? 'Run ${edge.pipe.label ?? edge.pipe.id}: cannot position in 3D.'
          : 'Odcinek ${edge.pipe.label ?? edge.pipe.id}: nie da się umieścić w 3D.');
      continue;
    }
    final placed = (end - start).length;
    if ((placed - span(edge.a, edge.b, edge.pipe.id, edge.mm)).abs() > 0.6) {
      warnings.add(english
          ? 'Run ${edge.pipe.label ?? edge.pipe.id}: 3D length ${placed.toStringAsFixed(1)} mm ≠ ISO ${edge.mm.toStringAsFixed(1)} mm.'
          : 'Odcinek ${edge.pipe.label ?? edge.pipe.id}: długość 3D ${placed.toStringAsFixed(1)} mm ≠ ISO ${edge.mm.toStringAsFixed(1)} mm.');
    }
    final dir = (end - start).unit ?? notebookVectorToScene(edge.dir, mapping);
    runs.add(PipeSceneRun(
      id: edge.pipe.id,
      startNode: edge.a.toString(),
      endNode: edge.b.toString(),
      readBackwards: readBackwards.contains(edge.pipe.id),
      label: edge.pipe.label ?? edge.pipe.id,
      start: start,
      end: end,
      lengthMm: edge.mm,
      startBodyMm: necks[edge.a]?.length ??
          bodies[edge.a]?.half ??
          tees[edge.a]?.reach(edge.pipe.id) ??
          0,
      endBodyMm: necks[edge.b]?.length ??
          bodies[edge.b]?.half ??
          tees[edge.b]?.reach(edge.pipe.id) ??
          0,
      rootGapMm: edge.pipe.gapMm,
      cutMm: edge.pipe.cutMm != null && edge.pipe.cutMm!.isFinite
          ? edge.pipe.cutMm
          : null,
      directionLabel: directionLabelOf(
          readBackwards.contains(edge.pipe.id) ? dir * -1 : dir, frame),
      odMm: previewOdMm(edge.pipe.dn),
      dn: edge.pipe.dn,
    ));
  }

  final placedRuns =
      <({NotebookPipeInput pipe, PipeSceneVec start, PipeSceneVec end})>[
    for (final run in runs)
      for (final edge in usable)
        if (edge.pipe.id == run.id)
          (pipe: edge.pipe, start: run.start, end: run.end),
  ];

  final sceneFittings = <PipeSceneFitting>[];
  for (final fitting in fittings) {
    if (fitting.toolName == 'northArrow' ||
        fitting.toolName == 'flowArrow' ||
        fitting.toolName == 'text' ||
        fitting.toolName == 'weld' ||
        fitting.toolName == 'fieldWeld') {
      continue;
    }
    _Node? node;
    for (final candidate in nodes) {
      if ((candidate.paper - fitting.pos).distance <= jointTolerance) {
        node = candidate;
        break;
      }
    }
    var at = node?.world;
    PipeSceneVec? inlineAxis;
    if (at == null && _inlineFitting(fitting.toolName)) {
      final placed = _placeOnRun(fitting, placedRuns, jointTolerance * 2);
      at = placed?.at;
      inlineAxis = placed?.axis;
    }
    if (at == null) continue;
    final atPoint = at;
    final nodeId = node == null ? null : nodes.indexOf(node).toString();
    final attached = runs
        .where((r) =>
            nodeId != null && (r.startNode == nodeId || r.endNode == nodeId))
        .toList();
    String? terminal;
    PipeSceneVec? incoming, outgoing, branch;
    double? angle;
    if (fitting.bend case final bend?) {
      incoming = notebookVectorToScene(bend.incoming, mapping);
      outgoing = notebookVectorToScene(bend.outgoing, mapping);
      angle = bend.degrees;
    } else if (fitting.tee case final tee?) {
      incoming = notebookVectorToScene(tee.run, mapping);
      outgoing = -incoming;
      if (tee.branch != null) {
        branch = notebookVectorToScene(tee.branch!, mapping);
      }
      angle = 90;
    } else {
      if (attached.length >= 2) {
        incoming = (attached[0].start - atPoint).length < 0.6
            ? attached[0].delta
            : -attached[0].delta;
        outgoing = (attached[1].start - atPoint).length < 0.6
            ? attached[1].delta
            : -attached[1].delta;
        angle = sceneBendAngleDeg(incoming, outgoing);
      }
      if (attached.length >= 3) {
        branch = (attached[2].start - atPoint).length < 0.6
            ? attached[2].delta
            : -attached[2].delta;
      }
    }
    if (_kindOf(fitting.toolName) == PipeSceneFittingKind.elbow &&
        attached.length == 1) {
      final run = attached.single;
      final into = (run.startNode == nodeId ? -run.delta : run.delta).unit;
      terminal = run.id;
      // The sketch may have been drawn in either direction. Orient both
      // stored rays from the actual connected pipe toward the free port.
      final a = incoming?.unit, b = outgoing?.unit;
      if (into != null && a != null && b != null && into.dot(a) > .999) {
        outgoing = b;
      } else if (into != null &&
          a != null &&
          b != null &&
          into.dot(-b) > .999) {
        outgoing = -a;
      } else {
        outgoing = null;
        warnings.add(english
            ? 'Elbow on ${run.label}: check the free port direction. Bend hidden.'
            : 'Kolano na odcinku ${run.label} — sprawdź kierunek wolnego końca. Łuk jest ukryty.');
      }
      incoming = into;
    }
    sceneFittings.add(PipeSceneFitting(
      node: nodeId,
      terminalRunId: terminal,
      elbowTakeoutMm: fitting.elbowTakeoutMm,
      elbowDegrees: fitting.spatialBend?.degrees ??
          switch (fitting.toolName) {
            'elbow45' => 45.0,
            'elbow90' => 90.0,
            _ => null,
          },
      id: fitting.id,
      kind: _kindOf(fitting.toolName),
      at: atPoint,
      label: fitting.label.isEmpty ? fitting.toolName : fitting.label,
      scanRef: fitting.scanRef,
      dn: fitting.dn,
      weldNeck:
          node == null || !fitting.weldNeck ? null : necks[nodes.indexOf(node)],
      checkFlange: checkFlanges.contains(fitting.id),
      tee: node != null && fitting.toolName == 'tee' && attached.length == 3
          ? tees[nodes.indexOf(node)]
          : null,
      reducer: node == null ||
              _kindOf(fitting.toolName) != PipeSceneFittingKind.reducer
          ? null
          : bodies[nodes.indexOf(node)],
      incoming: incoming ?? inlineAxis,
      outgoing: outgoing,
      branch: branch,
      angleDeg: angle,
      toolName: fitting.toolName,
    ));
  }

  return checkElbowGeometry(
      PipeScene(
        runs: List.unmodifiable(runs),
        omittedRunCount: pipes.length - runs.length,
        dimensionWarnings: Map.unmodifiable(dimensionWarnings),
        fittings: List.unmodifiable(sceneFittings),
        frame: frame,
        warnings: List.unmodifiable(warnings),
        title: title,
      ),
      english: english);
}

double _sceneSpanGuess(List<_Node> nodes) {
  var maxY = 0.0;
  for (final node in nodes) {
    final w = node.world;
    if (w != null && w.y.abs() > maxY) maxY = w.y.abs();
  }
  return maxY + 400 < 400 ? 400 : maxY + 400;
}
