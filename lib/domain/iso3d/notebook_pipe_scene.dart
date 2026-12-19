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
import 'iso_north_mapping.dart';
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
    this.spatialDirection,
    this.dn,
    this.label,
  });

  final String id;
  final double ax, ay, bx, by;
  final String? iso;
  final double? cutMm;
  final IsoSpatialVector? spatialDirection;
  final int? dn;
  final String? label;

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
    this.spatialBend,
    this.spatialTee,
  });

  final String id;
  final double x, y;
  final String toolName;
  final int? dn;
  final String label;
  final IsoSpatialElbow? spatialBend;
  final IsoSpatialTee? spatialTee;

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
  List<NotebookFittingInput> fittings = const [],
  int? northDir,
  double jointTolerance = 14.4,
  String title = 'Zeszyt ISO',
}) {
  final mapping =
      northDir == null ? null : IsoNorthMapping.fromNorthDir(northDir);
  final frame =
      mapping == null ? PipeSceneFrame.notebookGrid : PipeSceneFrame.geographic;
  final warnings = <String>[];
  final nodes = <_Node>[];
  final usable = <({
    NotebookPipeInput pipe,
    int a,
    int b,
    IsoSpatialVector dir,
    double mm
  })>[];

  for (final pipe in pipes) {
    final dir = _directionOf(pipe);
    final mm = _isoMm(pipe.iso);
    if (dir == null) {
      warnings.add(
          'Odcinek ${pipe.label ?? pipe.id}: brak jednoznacznego kierunku 3D.');
      continue;
    }
    if (mm == null) {
      warnings.add(
          'Odcinek ${pipe.label ?? pipe.id}: brak wymiaru ISO — nie rysuję długości z papieru.');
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
          warnings.add(
              'Odcinek ${pipe.label ?? pipe.id}: kierunek 3D nie zgadza się z linią na szkicu.');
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
      fittings: const [],
      frame: frame,
      warnings: warnings,
      title: title,
    );
  }

  // Place every connected component. The first unused node of a component
  // sits at the origin of that component, then at a shifted origin so two
  // separate runs do not occupy the same point.
  var componentShift = PipeSceneVec.zero;
  final remaining = [...usable];
  while (remaining.isNotEmpty) {
    final seed = remaining.first;
    final startNode = nodes[seed.a];
    startNode.world ??= componentShift;
    final queue = <int>[seed.a, seed.b];
    final seen = <int>{};
    while (queue.isNotEmpty) {
      final nodeId = queue.removeLast();
      if (!seen.add(nodeId)) continue;
      final here = nodes[nodeId].world;
      if (here == null) continue;
      for (final edge in usable) {
        if (edge.a != nodeId && edge.b != nodeId) continue;
        final forward = edge.a == nodeId;
        final from = forward ? edge.a : edge.b;
        final to = forward ? edge.b : edge.a;
        final signed = forward ? edge.dir : edge.dir * -1;
        final delta = notebookVectorToScene(signed, mapping) * edge.mm;
        final next = here + delta;
        final existing = nodes[to].world;
        if (existing == null) {
          nodes[to].world = next;
          queue.add(to);
        } else if ((existing - next).length > 0.6) {
          warnings.add(
              'Odcinek ${edge.pipe.label ?? edge.pipe.id}: łańcuch wymiarów nie zamyka się (${(existing - next).length.toStringAsFixed(1)} mm).');
        }
        queue.add(from);
      }
    }
    remaining.removeWhere(
        (edge) => nodes[edge.a].world != null && nodes[edge.b].world != null);
    if (remaining.isNotEmpty) {
      componentShift =
          componentShift + PipeSceneVec(0, _sceneSpanGuess(nodes), 0);
    }
  }

  final runs = <PipeSceneRun>[];
  for (final edge in usable) {
    final start = nodes[edge.a].world;
    final end = nodes[edge.b].world;
    if (start == null || end == null) {
      warnings.add(
          'Odcinek ${edge.pipe.label ?? edge.pipe.id}: nie da się umieścić w 3D.');
      continue;
    }
    final placed = (end - start).length;
    if ((placed - edge.mm).abs() > 0.6) {
      warnings.add(
          'Odcinek ${edge.pipe.label ?? edge.pipe.id}: długość 3D ${placed.toStringAsFixed(1)} mm ≠ ISO ${edge.mm.toStringAsFixed(1)} mm.');
    }
    final dir = (end - start).unit ?? notebookVectorToScene(edge.dir, mapping);
    runs.add(PipeSceneRun(
      id: edge.pipe.id,
      label: edge.pipe.label ?? edge.pipe.id,
      start: start,
      end: end,
      lengthMm: edge.mm,
      cutMm: edge.pipe.cutMm != null && edge.pipe.cutMm!.isFinite
          ? edge.pipe.cutMm
          : null,
      directionLabel: directionLabelOf(dir, frame),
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
    PipeSceneVec? incoming, outgoing, branch;
    double? angle;
    if (fitting.spatialBend != null) {
      incoming = notebookVectorToScene(fitting.spatialBend!.incoming, mapping);
      outgoing = notebookVectorToScene(fitting.spatialBend!.outgoing, mapping);
      angle = fitting.spatialBend!.degrees;
    } else if (fitting.spatialTee != null) {
      incoming = notebookVectorToScene(fitting.spatialTee!.run, mapping);
      outgoing = -incoming;
      if (fitting.spatialTee!.branch != null) {
        branch = notebookVectorToScene(fitting.spatialTee!.branch!, mapping);
      }
      angle = 90;
    } else {
      final attached = runs
          .where((run) =>
              (run.start - atPoint).length < 0.6 ||
              (run.end - atPoint).length < 0.6)
          .toList();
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
    sceneFittings.add(PipeSceneFitting(
      id: fitting.id,
      kind: _kindOf(fitting.toolName),
      at: atPoint,
      label: fitting.label.isEmpty ? fitting.toolName : fitting.label,
      dn: fitting.dn,
      incoming: incoming ?? inlineAxis,
      outgoing: outgoing,
      branch: branch,
      angleDeg: angle,
      toolName: fitting.toolName,
    ));
  }

  return PipeScene(
    runs: List.unmodifiable(runs),
    fittings: List.unmodifiable(sceneFittings),
    frame: frame,
    warnings: List.unmodifiable(warnings),
    title: title,
  );
}

double _sceneSpanGuess(List<_Node> nodes) {
  var maxY = 0.0;
  for (final node in nodes) {
    final w = node.world;
    if (w != null && w.y.abs() > maxY) maxY = w.y.abs();
  }
  return maxY + 400 < 400 ? 400 : maxY + 400;
}
