/// Builds a [PipeScene] from a scanned isometric and, when available, the
/// planned cut lengths. Displacement uses the same rule as the scan planner:
/// printed projections first, otherwise direction × dimension.
library;

import '../../services/iso_scanner_ai.dart';
import '../../services/scan_geometry.dart';
import '../../services/scan_to_project.dart';
import 'pipe_scene.dart';

Vec3? scanSegmentDisplacement(AiSegment segment, {double? isoMm}) {
  final proj = projectionVector(segment.projections);
  if (proj != null) return proj;
  final dir = directionVector(segment.direction);
  final len = isoMm ?? segment.dimensionMm;
  if (dir == null || len == null || !len.isFinite || len <= 0) return null;
  return dir * len;
}

PipeSceneFittingKind _kindOf(AiComponent component) {
  final tool = scanToolName(component);
  if (tool != null) return fittingKindOf(tool);
  if (component.type == 'valve' && (component.valveType ?? '').isNotEmpty) {
    return fittingKindOf('${component.valveType}Valve');
  }
  if (component.type == 'flange' && component.flangeType == 'BL') {
    return PipeSceneFittingKind.blindFlange;
  }
  return fittingKindOf(component.type);
}

bool _inlineScanFitting(AiComponent component) {
  final kind = _kindOf(component);
  return kind == PipeSceneFittingKind.support ||
      kind == PipeSceneFittingKind.instrument ||
      kind == PipeSceneFittingKind.spoolBreak;
}

String _nodeKey(String? id, String fallback) =>
    (id == null || id.isEmpty) ? fallback : id;

/// [plan] supplies CUT lengths and merged olet headers. When it is omitted
/// the scene still shows ISO geometry, and [cutMm] stays null.
PipeScene buildScanPipeScene(
  AiScanResult scan, {
  ScanPlan? plan,
  List<PlannedSegment>? plannedSegments,
  String title = 'Skaner ISO',
}) {
  final warnings = <String>[];
  final plannedByPart = <String, PlannedSegment>{};
  final planned = plannedSegments ?? plan?.segments ?? const <PlannedSegment>[];
  for (final segment in planned) {
    plannedByPart[segment.sourceId] = segment;
    for (final part in segment.partIds) {
      plannedByPart[part] = segment;
    }
  }

  final nodes = <String, PipeSceneVec?>{};
  String openId(AiSegment s, {required bool from}) =>
      _nodeKey(from ? s.fromId : s.toId, '${s.id}:${from ? 'from' : 'to'}');

  for (final segment in scan.segments) {
    if (segment.auxiliary) continue;
    nodes.putIfAbsent(openId(segment, from: true), () => null);
    nodes.putIfAbsent(openId(segment, from: false), () => null);
  }

  final pending = [
    for (final segment in scan.segments)
      if (!segment.auxiliary) segment
  ];

  var shift = PipeSceneVec.zero;
  while (pending.isNotEmpty) {
    final seed = pending.first;
    final seedFrom = openId(seed, from: true);
    nodes[seedFrom] ??= shift;
    var progressed = true;
    while (progressed) {
      progressed = false;
      for (final segment in List<AiSegment>.from(pending)) {
        final from = openId(segment, from: true);
        final to = openId(segment, from: false);
        final planned = plannedByPart[segment.id];
        final displacement =
            scanSegmentDisplacement(segment, isoMm: planned?.isoMm);
        if (displacement == null) {
          warnings.add(
              'Odcinek ${segment.id}: brak kierunku albo wymiaru — pomijam w 3D.');
          pending.remove(segment);
          progressed = true;
          continue;
        }
        final delta = PipeSceneVec.fromScan(displacement);
        final start = nodes[from];
        final end = nodes[to];
        if (start == null && end == null) continue;
        if (start != null && end == null) {
          nodes[to] = start + delta;
          pending.remove(segment);
          progressed = true;
        } else if (start == null && end != null) {
          nodes[from] = end - delta;
          pending.remove(segment);
          progressed = true;
        } else {
          final expected = start! + delta;
          if ((expected - end!).length > 0.6) {
            warnings.add(
                'Odcinek ${segment.id}: łańcuch 3D nie zamyka się (${(expected - end).length.toStringAsFixed(1)} mm).');
          }
          pending.remove(segment);
          progressed = true;
        }
      }
    }
    if (pending.isNotEmpty) {
      shift = shift + const PipeSceneVec(0, 800, 0);
    }
  }

  final runs = <PipeSceneRun>[];
  for (final segment in scan.segments) {
    if (segment.auxiliary) continue;
    final from = nodes[openId(segment, from: true)];
    final to = nodes[openId(segment, from: false)];
    if (from == null || to == null) continue;
    final planned = plannedByPart[segment.id];
    final length = (to - from).length;
    final iso = planned?.isoMm ??
        (segment.projections.isNotEmpty
            ? skewLengthMm(segment.projections)
            : segment.dimensionMm);
    if (iso != null && (length - iso).abs() > 0.6) {
      warnings.add(
          'Odcinek ${segment.id}: długość 3D ${length.toStringAsFixed(1)} mm ≠ ISO ${iso.toStringAsFixed(1)} mm.');
    }
    final dir = (to - from).unit ?? PipeSceneVec.east;
    runs.add(PipeSceneRun(
      id: segment.id,
      label: planned?.label ?? segment.id,
      start: from,
      end: to,
      lengthMm: iso ?? length,
      cutMm: planned?.cutMm,
      directionLabel: directionLabelOf(dir, PipeSceneFrame.geographic),
      odMm: planned?.diameterMm ?? previewOdMm(planned?.dn ?? segment.dn),
      dn: planned?.dn ?? segment.dn,
    ));
  }

  final fittings = <PipeSceneFitting>[];
  for (final component in scan.components) {
    var at = nodes[component.id];
    PipeSceneVec? inlineAxis;
    if (at == null && _inlineScanFitting(component)) {
      for (final runId in component.runIds) {
        for (final run in runs) {
          if (run.id != runId) continue;
          at = run.mid;
          inlineAxis = run.delta.unit;
          break;
        }
        if (at != null) break;
      }
      if (at == null) {
        for (final id in component.connectedTo) {
          final node = nodes[id];
          if (node == null) continue;
          at = node;
          break;
        }
      }
    }
    if (at == null) continue;
    final attached = <PipeSceneRun>[
      for (final run in runs)
        if ((run.start - at).length < 0.6 || (run.end - at).length < 0.6) run
    ];
    PipeSceneVec? incoming, outgoing, branch;
    double? angle;
    if (attached.isNotEmpty) {
      incoming = (attached[0].start - at).length < 0.6
          ? attached[0].delta
          : -attached[0].delta;
    }
    if (attached.length >= 2) {
      outgoing = (attached[1].start - at).length < 0.6
          ? attached[1].delta
          : -attached[1].delta;
      angle = sceneBendAngleDeg(incoming!, outgoing);
    }
    if (attached.length >= 3) {
      branch = (attached[2].start - at).length < 0.6
          ? attached[2].delta
          : -attached[2].delta;
    }
    fittings.add(PipeSceneFitting(
      id: component.id,
      kind: _kindOf(component),
      at: at,
      label: component.label ??
          component.instrumentTag ??
          scanToolName(component) ??
          component.type,
      dn: int.tryParse(component.sizeLarge ?? ''),
      incoming: incoming ?? inlineAxis,
      outgoing: outgoing,
      branch: branch,
      angleDeg: angle ?? component.angleDeg,
      toolName: scanToolName(component) ?? component.type,
    ));
  }

  return PipeScene(
    runs: List.unmodifiable(runs),
    fittings: List.unmodifiable(fittings),
    frame: PipeSceneFrame.geographic,
    warnings: List.unmodifiable(warnings),
    title: title,
  );
}

/// Convenience: plan the scan, then build the scene with those CUT values.
PipeScene buildScanPipeSceneWithCuts(
  AiScanResult scan, {
  double gapMm = 0,
  double? diameterMm,
  double? wallThicknessMm,
  String title = 'Skaner ISO',
}) {
  ScanPlan? plan;
  try {
    plan = planFromScan(
      scan,
      gapMm: gapMm,
      diameterMm: diameterMm,
      wallThicknessMm: wallThicknessMm,
    );
  } catch (_) {
    plan = null;
  }
  return buildScanPipeScene(scan, plan: plan, title: title);
}
