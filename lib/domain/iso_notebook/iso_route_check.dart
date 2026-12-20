/// Live site checks for an ISO notebook route.
///
/// Only real workshop problems are reported: a missing or illegal length, a
/// CUT that cannot be sawn, a pup so short that two fittings leave no room
/// for a weld, and a near-miss loop that looks like a tape-measure error.
/// A clean route returns an empty list — the UI then shows nothing.
library;

import 'dart:ui' show Offset;

import '../iso3d/iso_north_mapping.dart';
import '../iso3d/pipe_scene.dart';
import 'iso_route.dart';
import 'iso_spool_plan.dart';
import 'sketch_cut.dart';
import 'spatial_route.dart';

enum IsoRouteIssueLevel { error, warning }

class IsoRouteIssue {
  const IsoRouteIssue({
    required this.code,
    required this.level,
    required this.pipeLabel,
    required this.messagePl,
    required this.messageEn,
  });

  final String code;
  final IsoRouteIssueLevel level;
  final String pipeLabel;
  final String messagePl;
  final String messageEn;

  String message({required bool polish}) => polish ? messagePl : messageEn;
}

/// Straight CUT below this between two fittings leaves no room to weld or fit.
const double kIsoCriticalShortCutMm = 50;

/// Axis window for a near-miss loop — a typical tape blunder, not a design gap.
const double kIsoNearLoopAxisMm = 50;

List<IsoRouteIssue> checkIsoRoute({
  required List<IsoRoutePipe> pipes,
  List<IsoRouteFitting> fittings = const [],
  IsoSpoolPlan? spoolPlan,
  double jointTolerance = kSketchJointTolerance,
  int? northDir,
}) {
  final issues = <IsoRouteIssue>[];
  if (pipes.isEmpty) return issues;

  for (final pipe in pipes) {
    if (pipe.isReference) continue;
    final isoText = pipe.iso?.trim() ?? '';
    if (isoText.isEmpty) {
      issues.add(IsoRouteIssue(
        code: 'missing_length',
        level: IsoRouteIssueLevel.error,
        pipeLabel: pipe.label,
        messagePl: '${pipe.label}: brak długości — wpisz wymiar ISO.',
        messageEn: '${pipe.label}: missing length — enter the ISO dimension.',
      ));
      continue;
    }
    final isoMm = isoRouteLengthMm(isoText);
    if (isoMm == null || isoMm <= 0) {
      issues.add(IsoRouteIssue(
        code: 'invalid_length',
        level: IsoRouteIssueLevel.error,
        pipeLabel: pipe.label,
        messagePl:
            '${pipe.label}: nieprawidłowa długość „$isoText” — popraw wymiar ISO.',
        messageEn:
            '${pipe.label}: invalid length "$isoText" — correct the ISO dimension.',
      ));
      continue;
    }

    final cut = pipe.cutMm;
    if (cut != null && cut.isFinite && cut <= 0) {
      issues.add(IsoRouteIssue(
        code: 'cut_not_positive',
        level: IsoRouteIssueLevel.error,
        pipeLabel: pipe.label,
        messagePl:
            '${pipe.label}: CUT ${cut.toStringAsFixed(1)} mm — odcinek nie da się uciąć, sprawdź ISO i odliczenia.',
        messageEn:
            '${pipe.label}: CUT ${cut.toStringAsFixed(1)} mm — the piece cannot be sawn; check ISO and take-outs.',
      ));
      continue;
    }

    if (cut != null &&
        cut.isFinite &&
        cut > 0 &&
        cut < kIsoCriticalShortCutMm &&
        _bothEndsFitted(pipe, fittings, jointTolerance)) {
      issues.add(IsoRouteIssue(
        code: 'short_pup',
        level: IsoRouteIssueLevel.error,
        pipeLabel: pipe.label,
        messagePl:
            '${pipe.label}: CUT ${cut.toStringAsFixed(1)} mm między dwiema kształtkami — brak miejsca na spoinę lub montaż.',
        messageEn:
            '${pipe.label}: CUT ${cut.toStringAsFixed(1)} mm between two fittings — no room to weld or assemble.',
      ));
    }
  }

  final plan = spoolPlan ??
      planIsoSpools(
        pipes: pipes,
        fittings: fittings,
        jointTolerance: jointTolerance,
      );
  for (final breakId in plan.midPipeBreakIds) {
    IsoRouteFitting? mark;
    for (final fitting in fittings) {
      if (fitting.id == breakId) mark = fitting;
    }
    if (mark == null) continue;
    final pipe = isoRouteNearestPipe(pipes, mark.pos, jointTolerance * 2);
    final label = pipe?.label ?? '';
    issues.add(IsoRouteIssue(
      code: 'mid_pipe_spool_break',
      level: IsoRouteIssueLevel.warning,
      pipeLabel: label,
      messagePl: label.isEmpty
          ? 'Podział spoola leży w środku rury — rozdziel odcinek spoiną montażową.'
          : '$label: podział spoola leży w środku odcinka — rozdziel rurę spoiną FW, inaczej CUT nie trafi do jednego prefabrykatu.',
      messageEn: label.isEmpty
          ? 'A spool break sits mid-pipe — split the run with a field weld.'
          : '$label: spool break sits mid-run — split the pipe with an FW weld, otherwise the CUT cannot belong to one spool.',
    ));
  }

  issues.addAll(_nearLoopIssues(
    pipes: pipes,
    jointTolerance: jointTolerance,
    northDir: northDir,
  ));

  issues.sort((a, b) {
    final byPipe = a.pipeLabel.compareTo(b.pipeLabel);
    if (byPipe != 0) return byPipe;
    return a.code.compareTo(b.code);
  });
  return issues;
}

bool _bothEndsFitted(
  IsoRoutePipe pipe,
  List<IsoRouteFitting> fittings,
  double tol,
) {
  bool fitted(Offset end) {
    for (final fitting in fittings) {
      if (!isoRouteIsAssemblyFitting(fitting.toolName)) continue;
      if (isoRouteNear(fitting.pos, end, tol)) return true;
    }
    return false;
  }

  return fitted(pipe.a) && fitted(pipe.b);
}

IsoSpatialVector? _pipeDirection(IsoRoutePipe pipe) {
  final stored = pipe.spatialDirection;
  if (stored != null) {
    try {
      return stored.unit;
    } catch (_) {
      return null;
    }
  }
  final heading = closestIsoHeading(pipe.b.dx - pipe.a.dx, pipe.b.dy - pipe.a.dy);
  if (heading == null) return null;
  return IsoSpatialVector.gridHeading(heading);
}

int _paperNode(List<Offset> nodes, Offset p, double tol) {
  for (var i = 0; i < nodes.length; i++) {
    if (isoRouteNear(nodes[i], p, tol)) return i;
  }
  nodes.add(p);
  return nodes.length - 1;
}

IsoRouteIssue _nearLoopIssue({
  required String pipeLabel,
  required String otherLabel,
  required double dx,
  required double dy,
  required double dz,
  required double gap,
}) {
  final labels = pipeLabel == otherLabel ? pipeLabel : '$pipeLabel / $otherLabel';
  return IsoRouteIssue(
    code: 'near_loop',
    level: IsoRouteIssueLevel.warning,
    pipeLabel: pipeLabel,
    messagePl:
        'Pętla prawie domknięta ($labels): rozbieżność ${gap.toStringAsFixed(1)} mm '
        '(ΔX ${dx.toStringAsFixed(1)}, ΔY ${dy.toStringAsFixed(1)}, ΔZ ${dz.toStringAsFixed(1)}). '
        'Sprawdź pomiar taśmą — to ostrzeżenie, nie blokada.',
    messageEn:
        'Loop almost closed ($labels): mismatch ${gap.toStringAsFixed(1)} mm '
        '(ΔX ${dx.toStringAsFixed(1)}, ΔY ${dy.toStringAsFixed(1)}, ΔZ ${dz.toStringAsFixed(1)}). '
        'Check the tape measurement — warning only.',
  );
}

bool _nearMiss(PipeSceneVec a, PipeSceneVec b) {
  final dx = (a.x - b.x).abs();
  final dy = (a.y - b.y).abs();
  final dz = (a.z - b.z).abs();
  final gap = (a - b).length;
  return gap > 0.6 &&
      dx < kIsoNearLoopAxisMm &&
      dy < kIsoNearLoopAxisMm &&
      dz < kIsoNearLoopAxisMm;
}

List<IsoRouteIssue> _nearLoopIssues({
  required List<IsoRoutePipe> pipes,
  required double jointTolerance,
  required int? northDir,
}) {
  final mapping =
      northDir == null ? null : IsoNorthMapping.fromNorthDir(northDir);
  final usable = <({IsoRoutePipe pipe, int a, int b, PipeSceneVec delta})>[];
  final nodes = <Offset>[];
  for (final pipe in pipes) {
    if (pipe.isReference) continue;
    final mm = isoRouteLengthMm(pipe.iso);
    final dir = _pipeDirection(pipe);
    if (mm == null || mm <= 0 || dir == null) continue;
    usable.add((
      pipe: pipe,
      a: _paperNode(nodes, pipe.a, jointTolerance),
      b: _paperNode(nodes, pipe.b, jointTolerance),
      delta: notebookVectorToScene(dir, mapping) * mm,
    ));
  }
  if (usable.length < 2) return const [];

  final world = List<PipeSceneVec?>.filled(nodes.length, null);
  final remaining = [...usable];
  final issues = <IsoRouteIssue>[];
  final seen = <String>{};

  void consider(String label, String other, PipeSceneVec a, PipeSceneVec b) {
    if (!_nearMiss(a, b)) return;
    final key = ([label, other]..sort()).join('|');
    if (!seen.add(key)) return;
    issues.add(_nearLoopIssue(
      pipeLabel: label,
      otherLabel: other,
      dx: (a.x - b.x).abs(),
      dy: (a.y - b.y).abs(),
      dz: (a.z - b.z).abs(),
      gap: (a - b).length,
    ));
  }

  while (remaining.isNotEmpty) {
    final seed = remaining.first;
    world[seed.a] ??= PipeSceneVec.zero;
    final queue = <int>[seed.a];
    final visited = <int>{};
    while (queue.isNotEmpty) {
      final nodeId = queue.removeLast();
      if (!visited.add(nodeId)) continue;
      final here = world[nodeId];
      if (here == null) continue;
      for (final edge in usable) {
        if (edge.a != nodeId && edge.b != nodeId) continue;
        final forward = edge.a == nodeId;
        final to = forward ? edge.b : edge.a;
        final next = here + (forward ? edge.delta : edge.delta * -1);
        final existing = world[to];
        if (existing == null) {
          world[to] = next;
          queue.add(to);
        } else {
          consider(edge.pipe.label, edge.pipe.label, existing, next);
        }
        queue.add(forward ? edge.a : edge.b);
      }
    }
    remaining.removeWhere(
        (edge) => world[edge.a] != null && world[edge.b] != null);
  }

  // Paper ends drawn apart can still land within a tape-measure miss in 3D.
  final degree = List<int>.filled(nodes.length, 0);
  final nodeLabel = List<String>.filled(nodes.length, '');
  for (final edge in usable) {
    degree[edge.a]++;
    degree[edge.b]++;
    nodeLabel[edge.a] = edge.pipe.label;
    nodeLabel[edge.b] = edge.pipe.label;
  }
  final open = <int>[
    for (var i = 0; i < nodes.length; i++)
      if (degree[i] == 1 && world[i] != null) i,
  ];
  if (open.length == 2) {
    consider(
      nodeLabel[open[0]],
      nodeLabel[open[1]],
      world[open[0]]!,
      world[open[1]]!,
    );
  }
  return issues;
}