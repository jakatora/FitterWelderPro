/// Builds a [PipeScene] from a scanned isometric and, when available, the
/// planned cut lengths. Displacement uses the same rule as the scan planner:
/// printed projections first, otherwise direction × dimension.
library;

import 'dart:ui' show Offset;

import '../../services/iso_scanner_ai.dart';
import '../../services/local_iso_dimensions.dart' show localIsoWitness;
import '../../services/iso_dimension_dots.dart' show IsoDotLine;
import '../../services/scan_directions.dart' show ScanDirections;
import '../../services/scan_geometry.dart';
import '../../services/prefab_engine.dart' show SideStop;
import '../../services/scan_graph.dart';
import '../../services/scan_to_project.dart';
import 'elbow_arc.dart';
import 'pipe_scene.dart';

Vec3? scanSegmentDisplacement(AiSegment segment, {double? isoMm}) =>
    scanRunDisplacement(segment, isoMm: isoMm);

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

// Do not use the planner's BW fallback as evidence for a weld count.
SceneConnection _connection(AiComponent part) {
  final end = (part.endType ?? '').trim().toUpperCase();
  final flange = (part.flangeType ?? '').trim().toUpperCase();
  final marking = (part.label ?? '').toUpperCase();
  final method = scanEndType(part);
  if (method == 'THD' ||
      method == 'FL' ||
      const {'THD', 'BL', 'LJ'}.contains(flange) ||
      RegExp(r'\b(THD|THRD|NPT|SCRD|SCREWED|THREADED)\b').hasMatch(marking)) {
    return SceneConnection.mechanical;
  }
  if (end == 'BW' ||
      end == 'SW' ||
      method == 'SW' ||
      flange == 'WN' ||
      flange == 'SW' ||
      flange == 'SO' ||
      RegExp(r'\b(WN|BW|SW)\b').hasMatch(marking)) {
    return SceneConnection.welded;
  }
  return SceneConnection.unknown;
}

bool _inlineScanFitting(AiComponent component) {
  final kind = _kindOf(component);
  return kind == PipeSceneFittingKind.support ||
      kind == PipeSceneFittingKind.instrument ||
      kind == PipeSceneFittingKind.spoolBreak;
}

String _nodeKey(String? id, String fallback) =>
    (id == null || id.isEmpty) ? fallback : id;

/// A dimension line is parallel to its run. Its signs in the original
/// sheet choose a camera quadrant, never a new direction or a length.
double? _sheetYaw(AiScanResult scan) {
  if (scan.envelope?['localIso'] == true) return _localChainYaw(scan);
  final raw = scan.envelope?['result'];
  if (raw is! Map || raw['segments'] is! List) return null;
  final byId = {for (final s in scan.segments) s.id: s};
  final views = <int>{};
  for (final row in (raw['segments'] as List).whereType<Map>()) {
    final s = byId[row['id']];
    final xy = row['dimensionLine'];
    if (s == null ||
        s.auxiliary ||
        s.confidence == AiConfidence.low ||
        xy is! List ||
        xy.length != 6 ||
        !xy.every((x) => x is num && x.isFinite && x >= 0 && x <= 4096)) {
      continue;
    }
    final delta = directionVector(s.direction);
    if (delta == null ||
        delta.z.abs() > .001 ||
        (delta.x.abs() < .999 && delta.y.abs() < .999)) {
      continue;
    }
    final dx = (xy[2] as num) - (xy[0] as num),
        dy = (xy[3] as num) - (xy[1] as num);
    if (dx.abs() < 8 || dy.abs() < 5) continue;
    final cosSign = delta.x.abs() > .999 ? dx * delta.x : -dy * delta.y;
    final sinSign = delta.x.abs() > .999 ? dy * delta.x : dx * delta.y;
    views.add(
        cosSign > 0 ? (sinSign > 0 ? 45 : -45) : (sinSign > 0 ? 135 : -135));
  }
  return views.singleOrNull?.toDouble();
}

// The offline reader preserves the measured solid lines, but a line
// walker can find either tip first. Orient them by the connected ends
// before comparing to the directions the fitter entered. Never reverse
// a run, infer north or move a fitting just to make the view match.
double? _localChainYaw(AiScanResult scan) {
  final parts = scan.segments;
  if (scan.envelope?['localChainLr90Dn'] is! int || parts.length < 2) {
    return null;
  }
  final pipes = <IsoDotLine>[];
  for (final s in parts) {
    final mark = localIsoWitness(scan, s.id, s.dimensionMm);
    if (mark == null || mark.isOffset || s.auxiliary) return null;
    pipes.add(mark.pipe);
  }
  final views = <int>{};
  final horizontal = <String>{};
  IsoDotLine? previous;
  for (final (i, s) in parts.indexed) {
    if (i > 0 && (s.fromId == null || s.fromId != parts[i-1].toId)) return null;
    final l = pipes[i];
    final neighbor = previous ?? pipes[1];
    bool joins(Offset p) => (neighbor.b - p).distance < .014 ||
        i == 0 && (neighbor.a - p).distance < .014;
    if (joins(l.a) == joins(l.b)) return null;
    final reverse = i == 0 ? joins(l.a) : joins(l.b);
    final directed = reverse ? (a: l.b, b: l.a) : l;
    previous = directed;
    final d = directed.b - directed.a;
    final axis = directionVector(s.direction);
    if (axis == null || !d.isFinite || d.distance < .014) return null;
    if (axis.z.abs() > .999) {
      if (d.dx.abs() > d.dy.abs() * .25 || d.dy * axis.z >= 0) return null;
      continue;
    }
    if (axis.x.abs() < .999 && axis.y.abs() < .999 ||
        d.dx.abs() < d.distance * .18 || d.dy.abs() < d.distance * .12) {
      return null;
    }
    final east = axis.x.abs() > .999;
    horizontal.add(east ? 'EW' : 'NS');
    final cosSign = east ? d.dx * axis.x : -d.dy * axis.y;
    final sinSign = east ? d.dy * axis.x : d.dx * axis.y;
    views.add(cosSign > 0 ? (sinSign > 0 ? 45 : -45) : (sinSign > 0 ? 135 : -135));
  }
  return horizontal.length == 2 ? views.singleOrNull?.toDouble() : null;
}

/// [plan] supplies CUT lengths and merged olet headers. When it is omitted
/// the scene still shows ISO geometry, and [cutMm] stays null.
PipeScene buildScanPipeScene(
  AiScanResult scan, {
  ScanPlan? plan,
  List<PlannedSegment>? plannedSegments,
  bool english = false,
  Set<String>? allowedCuts,
  bool useSheetYaw = true,
  bool readFromEnd = false,
  String title = 'Skaner ISO',
}) {
  final warnings = <String>[];
  final dimensionWarnings = <int, String>{};
  final directionWarnings = <int, String>{};
  final unmeasuredEnds = <String>{};
  final disputed = scan.printConflicts;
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

  // Each part of a merged header keeps its own geometry. Its shared
  // cut must never be shown once for each constituent pipe.
  PlannedSegment? singlePlan(AiSegment s) {
    final planned = plannedByPart[s.id];
    return planned?.sourceParts.length == 1 ? planned : null;
  }

  final directions = <AiSegment, PipeSceneVec>{};
  for (final segment in scan.segments) {
    if (segment.auxiliary) continue;
    // A single axial projection is not a substitute for the missing length.
    final angle = !segment.userConfirmed && scan.isAnglePrint(segment.id);
    final missing = angle && !scanUsesProjection(segment);
    final delta = missing
        ? null
        : scanSegmentDisplacement(segment, isoMm: singlePlan(segment)?.isoMm);
    if (delta == null) {
      final incomplete = scanIncompleteLeg(segment);
      final partial = segment.partialProjections.isNotEmpty && !segment.userConfirmed;
      if (missing || incomplete || partial || (scanDimensionMm(segment) == null && segment.projections.isEmpty)) {
        final label = singlePlan(segment)?.label ?? segment.id;
        final ends = [segment.fromId, segment.toId].whereType<String>().toList();
        unmeasuredEnds.addAll(ends);
        final between = ends.length == 2 ? ' (${ends.join(" – ")})' : '';
        if (segment.id.isNotEmpty) dimensionWarnings[warnings.length] = segment.id;
        if (partial) {
          warnings.add(english
              ? 'Run $label$between hidden. Complete the missing projection.'
              : 'Ukryty odcinek $label$between. Uzupełnij brakujący rzut.');
        } else if (missing) {
          warnings.add(english
              ? 'Run $label$between hidden. Possible angle (°). Enter the length.'
              : 'Ukryty odcinek $label$between. Możliwy kąt (°). Wpisz długość.');
        } else if (incomplete && scanDimensionMm(segment) != null) {
          final axis = segment.projections.keys.single;
          final text = english
              ? 'Run $label$between hidden. Only one projection ($axis).'
              : 'Ukryty odcinek $label$between. Tylko jeden rzut ($axis).';
          if (ScanDirections.canConfirmTravel(segment)) {
            dimensionWarnings.remove(warnings.length);
            directionWarnings[warnings.length] = segment.id;
            warnings.add(english
                ? '$text Confirm the length along the pipe and select the direction.'
                : '$text Potwierdź długość wzdłuż rury i wybierz kierunek.');
          } else if (segment.userConfirmed) {
            dimensionWarnings.remove(warnings.length);
            warnings.add(english
                ? '$text Check the slope and both projection lines. Rescan the full offset.'
                : '$text Sprawdź spadek i obie linie pomocnicze. Zeskanuj ponownie cały etaż.');
          } else {
            warnings.add(english
                ? '$text Enter the length along the pipe first.'
                : '$text Najpierw wpisz długość wzdłuż rury.');
          }
        } else {
          warnings.add(english
              ? 'Run $label$between is hidden until its dimension is entered.'
              : 'Odcinek $label$between jest ukryty. Uzupełnij jego wymiar.');
        }
        continue;
      }
      warnings.add(english
          ? 'Run ${segment.id}: missing direction or dimension. Omitted from 3D.'
          : 'Odcinek ${segment.id}: brak kierunku albo wymiaru — pomijam w 3D.');
    } else {
      directions[segment] = PipeSceneVec.fromScan(delta);
    }
  }
  // Start at a terminal, follow the main run, then return to branches.
  // Visiting a run backwards does not reverse its printed direction.
  final incident = <String, List<AiSegment>>{};
  for (final s in directions.keys) {
    for (final from in [true, false]) {
      (incident[openId(s, from: from)] ??= []).add(s);
    }
  }
  // A branch belongs to a port, not to the whole pipe. The same stroke
  // may leave one tee through its branch and enter another on the main run.
  final branches = <(String?, String)>{};
  for (final c in scan.components) {
    final legs = incident[c.id];
    if (legs == null) continue;
    if (c.branchId case final id?) branches.add((c.id, id));
    if (legs.length != 3 || (!isTeeComponent(c) && !isOletComponent(c))) {
      continue;
    }
    final roles = portRoles(c, legs);
    for (final leg in legs) {
      if (roles?[leg.id] == PortRole.branch) branches.add((c.id, leg.id));
    }
  }
  final reducerWarnings = <int, String>{};
  // A standalone preview may have no review gate. Do not show a cut
  // based on a fitting angle the planner has already rejected.
  final disputedPipes = <String>{
    if (plan != null)
      for (final gap in plan.gaps)
        if (gap.segmentId != null &&
            (gap.code == ScanIssueCode.elbowAngleMismatch ||
             gap.code == ScanIssueCode.offsetDimensionMismatch))
          gap.segmentId!,
  };
  final disputedReducers = <String>{};
  final shared = plan?.sharedReducerFaces ?? sharedReducerFacesFor(scan, planned);
  final issues = reducerReferenceIssues(planned, shared);
  for (final issue in issues) {
    disputedPipes.add(issue.segmentId!);
    final id = issue.componentId!;
    if (!disputedReducers.add(id)) continue;
    reducerWarnings[warnings.length] = id;
    final omitted = issue.code == ScanIssueCode.reducerBodyOmitted;
    final affected = {
      for (final other in issues)
        if (other.componentId == id) other.segmentId,
    };
    final labels = planned
        .where((p) => affected.contains(p.sourceId))
        .map((p) => p.label)
        .join(', ');
    warnings.add(english
        ? (omitted
            ? 'Reducer $id was not deducted. Select the same face for both dimensions. Cuts hidden for runs $labels.'
            : 'Reducer $id was deducted twice. Select the near face on one side. Cuts hidden for runs $labels.')
        : (omitted
            ? 'Nie odjęto długości redukcji $id. Wybierz to samo czoło dla obu wymiarów. Ukryte cięcia odcinków $labels.'
            : 'Redukcję $id odjęto dwa razy. Wybierz bliższe czoło po jednej stronie. Ukryte cięcia odcinków $labels.'));
  }
  final bodies = <String, ReducerBody>{};
  for (final c in scan.components
      .where((c) => _kindOf(c) == PipeSceneFittingKind.reducer)) {
    if (disputedReducers.contains(c.id)) continue;
    final legs = <ReducerLeg>[];
    final id = c.id;
    for (final s in incident[id] ?? const <AiSegment>[]) {
      final p = singlePlan(s);
      if (p == null || p.dnConflict != null || p.stops == null) continue;
      final atStart = p.start.componentId == id;
      if (atStart == (p.end.componentId == id)) continue;
      final endpoint = atStart ? p.start : p.end;
      final stop = atStart ? p.stops!.start : p.stops!.end;
      legs.add((
        id: s.id,
        dn: p.dn,
        od: p.diameterMm ?? nominalOdMm(p.dn) ?? double.nan,
        away: s.fromId == id ? directions[s]! : -directions[s]!,
        h: endpoint.bodyLengthMm,
        through: stop == SideStop.centre ? null : stop == SideStop.end,
        iso: directions[s]!.length
      ));
    }
    final sizes = scanComponentSizes(c, scan.sizeNotation);
    final eccentric = c.type.toLowerCase().contains('eccentric') ||
        (c.label ?? '').toUpperCase().contains('ECC');
    final profile = eccentric || incident[id]?.length != 2
        ? null
        : ReducerBody.resolve(legs, largeDn: sizes.$1, smallDn: sizes.$2);
    if (profile != null) {
      bodies[id] = profile;
    } else {
      warnings.add(english
          ? (eccentric
              ? 'Eccentric reducer $id: offset not modelled.'
              : 'Reducer $id: check pipe sizes, length, direction and dimension stops. Body hidden.')
          : (eccentric
              ? 'Redukcja mimośrodowa $id. Przesunięcie osi nie jest pokazane.'
              : 'Redukcja $id. Sprawdź DN, długość, kierunek i końce wymiarów. Korpus ukryty.'));
    }
  }
  final tees = <String, TeeBody>{};
  final teeWarnings = <String, int>{};
  for (final c
      in scan.components.where((c) => _kindOf(c) == PipeSceneFittingKind.tee)) {
    final id = c.id;
    final legs = <TeeLeg>[];
    for (final s in incident[id] ?? const <AiSegment>[]) {
      final p = singlePlan(s);
      if (p == null || p.stops == null || p.dnConflict != null) continue;
      final start = p.start.componentId == id;
      if (start == (p.end.componentId == id)) continue;
      final end = start ? p.start : p.end;
      final stop = start ? p.stops!.start : p.stops!.end;
      legs.add((
        id: s.id,
        dn: p.dn,
        od: p.diameterMm ?? nominalOdMm(p.dn) ?? double.nan,
        away: s.fromId == id ? directions[s]! : -directions[s]!,
        takeout: end.takeoutMm,
        face: stop == SideStop.end ? null : stop == SideStop.face,
        iso: directions[s]!.length
      ));
    }
    final sizes = scanComponentSizes(c, scan.sizeNotation);
    final profile = incident[id]?.length != 3 || c.type.toLowerCase() == 'cross'
        ? null
        : TeeBody.resolve(legs,
            runDn: sizes.$1,
            branchDn: sizes.$2,
            branchId: c.branchId,
            runIds: c.runIds);
    if (profile != null) {
      tees[id] = profile;
    } else if (legs.length == 3 && incident[id]?.length == 3) {
      // Unconfirmed stops are flagged by the review and the '?' marker.
      // Only ask to recheck geometry when all three ports have a reference.
      teeWarnings[id] = warnings.length;
      warnings.add(english
          ? 'Tee $id. Check sizes, dimensions and directions at all three ports.'
          : 'Trójnik $id. Sprawdź DN, wymiary i kierunki trzech przyłączy.');
    }
  }
  final necks = <String, WeldNeckBody>{};
  final checkFlanges = <String>{};
  for (final c in scan.components
      .where((c) => _kindOf(c) == PipeSceneFittingKind.flange)) {
    final id = c.id;
    final s = incident[id]?.singleOrNull;
    if (s == null) continue;
    final p = singlePlan(s);
    if (p == null) continue;
    final start = p.start.componentId == id;
    if (start == (p.end.componentId == id)) continue;
    final end = start ? p.start : p.end;
    if (!end.isWeldNeckFlange) continue;
    final stop = start ? p.stops?.start : p.stops?.end;
    final profile = end.flangeTypeAssumed ||
            p.dnConflict != null ||
            _connection(c) == SceneConnection.mechanical
        ? null
        : WeldNeckBody.resolve(
            towardFace: s.fromId == id ? -directions[s]! : directions[s]!,
            dn: p.dn,
            fittingDn: scanComponentSizes(c, scan.sizeNotation).$1,
            od: p.diameterMm ?? nominalOdMm(p.dn),
            wall: p.wallThicknessMm,
            length: end.bodyLengthMm,
            through: stop == SideStop.face
                ? false
                : stop == SideStop.end
                    ? true
                    : null,
            iso: directions[s]!.length,
            class150: !end.fromFitter && end.bodyLengthMm != null,
          );
    if (profile != null) {
      necks[id] = profile;
    } else {
      checkFlanges.add(id);
    }
  }
  final elbowTakeouts = <String, double>{};
  final faceExtra = <String, double>{};
  final conflicts = <String, String>{};
  for (final c in scan.components
      .where((c) => _kindOf(c) == PipeSceneFittingKind.elbow)) {
    final sizes = <double>{};
    final faces = <String>[];
    for (final s in incident[c.id] ?? const <AiSegment>[]) {
      final p = singlePlan(s);
      if (p == null || p.dnConflict != null) continue;
      final start = p.start.componentId == c.id;
      final endpoint = start ? p.start : p.end;
      if (endpoint.componentId == c.id && endpoint.recheckMeasurement) {
        conflicts[c.id] = endpoint.conflictingMeasurement
            ? (english ? 'Elbow ${c.id} — conflicting centre-to-end dimensions.'
                : 'Kolano ${c.id} — sprzeczne wymiary do osi.')
            : (english ? 'Elbow ${c.id} — recheck the measured dimension.'
                : 'Kolano ${c.id} — sprawdź zapisany wymiar do osi.');
      }
      if (p.stops == null) continue;
      if (start == (p.end.componentId == c.id)) continue;
      final stop = start ? p.stops!.start : p.stops!.end;
      final takeout = (start ? p.start : p.end).takeoutMm;
      if (takeout != null && takeout.isFinite && takeout > 0) {
        sizes.add(takeout);
      }
      if (stop == SideStop.face) faces.add(s.id);
    }
    if (sizes.length > 1) {
      conflicts[c.id] = english
          ? 'Elbow ${c.id} — conflicting centre-to-end dimensions.'
          : 'Kolano ${c.id} — sprzeczne wymiary do osi.';
    } else if (sizes.length == 1) {
      elbowTakeouts[c.id] = sizes.single;
      for (final id in faces) {
        faceExtra[id] = (faceExtra[id] ?? 0) + sizes.single;
      }
    }
  }
  double correction(AiSegment s) =>
      (faceExtra[s.id] ?? 0) +
      (necks[s.fromId]?.correction ?? 0) +
      (necks[s.toId]?.correction ?? 0) +
      (tees[s.fromId]?.correction(s.id) ?? 0) +
      (tees[s.toId]?.correction(s.id) ?? 0) +
      (bodies[s.fromId]?.correction(s.id) ?? 0) +
      (bodies[s.toId]?.correction(s.id) ?? 0);
  for (final s in directions.keys) {
    final v = directions[s]!, adjust = correction(s);
    if (adjust != 0) directions[s] = v.unit! * (v.length + adjust);
  }
  // A missing dimension can split a single planned route into islands.
  // Place the upstream island first even if the reader shuffled the rows.
  final byId = {for (final s in directions.keys) s.id: s};
  final strokes = scan.segments.where((s) => !s.auxiliary).toList();
  final start = planned.isEmpty ? tiedScanStart(strokes) : null;
  final seedRuns = <AiSegment>{
    if (byId[start] case final first?) first,
    for (final pipe in planned)
      for (final id in pipe.sourceParts)
        if (byId[id] case final s?) s,
    ...directions.keys,
  };
  final seeds = [
    for (final side in [true, false])
      for (final s in seedRuns)
        if (!branches.contains((s.toId, s.id)) &&
            !branches.contains((s.fromId, s.id)) &&
            incident[openId(s, from: side)]!.length == 1)
          openId(s, from: side),
    ...incident.keys,
  ];
  final visited = <AiSegment>{};
  final ordered = <AiSegment>[];
  final backwards = <AiSegment>{};
  var islands = 0;
  var highY = 0.0;
  for (final seed in seeds) {
    if (nodes[seed] != null) continue;
    final group = <String>{seed};
    nodes[seed] = PipeSceneVec.zero;
    final stack = [seed];
    while (stack.isNotEmpty) {
      final here = stack.last;
      final options = incident[here]!.where((s) => !visited.contains(s));
      if (options.isEmpty) {
        stack.removeLast();
        continue;
      }
      final s = options.firstWhere((s) => !branches.contains((here, s.id)),
          orElse: () => options.first);
      visited.add(s);
      final from = openId(s, from: true), to = openId(s, from: false);
      final next = here == from ? to : from;
      final expected =
          nodes[here]! + (here == from ? directions[s]! : -directions[s]!);
      final end = nodes[next];
      if (end == null) {
        nodes[next] = expected;
        group.add(next);
        stack.add(next);
      } else if ((expected - end).length > 0.6) {
        warnings.add(english
            ? 'Run ${s.id}: 3D chain does not close (${(expected - end).length.toStringAsFixed(1)} mm).'
            : 'Odcinek ${s.id}: łańcuch 3D nie zamyka się (${(expected - end).length.toStringAsFixed(1)} mm).');
        continue;
      }
      if (here != from) backwards.add(s);
      ordered.add(s);
    }
    final minY =
        group.map((id) => nodes[id]!.y).reduce((a, b) => a < b ? a : b);
    final shift = islands == 0 ? 0.0 : highY + 800 - minY;
    for (final key in group) {
      final moved = nodes[key]! + PipeSceneVec(0, shift, 0);
      nodes[key] = moved;
      if (moved.y > highY) highY = moved.y;
    }
    islands++;
  }

  if (islands > 1) {
    warnings.add(english
        ? 'Separate routes. The distance between them is schematic.'
        : 'Osobne trasy. Odstęp między nimi jest umowny.');
  }
  // A branch, a loop or a gap has no single opposite end. Keep the
  // source vectors and body offsets intact when changing the reading.
  final canReverse = islands == 1 &&
      ordered.length > 1 &&
      ordered.length == strokes.length &&
      byId.length == ordered.length &&
      !byId.containsKey('') &&
      incident.values.every((ports) => ports.length <= 2) &&
      incident.values.where((ports) => ports.length == 1).length == 2;
  final reverse = readFromEnd && canReverse;
  final runs = <PipeSceneRun>[];
  final byNode = <String, List<PipeSceneRun>>{};
  for (final segment in ordered) {
    final from = nodes[openId(segment, from: true)];
    final to = nodes[openId(segment, from: false)];
    if (from == null || to == null) continue;
    final planned = singlePlan(segment);
    final length = (to - from).length - correction(segment);
    final projected = scanProjectedMm(segment);
    final confirmed = segment.userConfirmed && scanTravelAligned(segment);
    final iso = planned?.isoMm ??
        (segment.projections.isNotEmpty && !confirmed
            ? projected
            : scanDimensionMm(segment));
    if (iso != null && (length - iso).abs() > 0.6) {
      if (segment.id.isNotEmpty) dimensionWarnings[warnings.length] = segment.id;
      warnings.add(english
          ? 'Run ${segment.id}: 3D length ${length.toStringAsFixed(1)} mm ≠ ISO ${iso.toStringAsFixed(1)} mm.'
          : 'Odcinek ${segment.id}: długość 3D ${length.toStringAsFixed(1)} mm ≠ ISO ${iso.toStringAsFixed(1)} mm.');
    }
    if (confirmed && projected != null && iso != null &&
        (projected - iso).abs() > kClosureToleranceMm &&
        (length - iso).abs() <= .6) {
      final label = planned?.label ?? segment.id;
      String mm(double v) {
        final text = v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
        return english ? text : text.replaceAll('.', ',');
      }
      final travel = mm(iso), fromLegs = mm(projected);
      if (segment.id.isNotEmpty) dimensionWarnings[warnings.length] = segment.id;
      warnings.add(english
          ? 'Run $label · confirmed $travel mm. Projections give $fromLegs mm. Check before cutting.'
          : 'Odcinek $label · potwierdzono $travel mm. Z rzutów wychodzi $fromLegs mm. Sprawdź przed cięciem.');
    }
    final printConflict = !segment.userConfirmed && disputed.contains(segment.id);
    if (printConflict) {
      final label = planned?.label ?? segment.id;
      if (segment.id.isNotEmpty) dimensionWarnings[warnings.length] = segment.id;
      if (scan.isAnglePrint(segment.id)) {
        warnings.add(english
            ? 'Run $label · possible angle (°). Check the length calculated from projections.'
            : 'Odcinek $label · możliwy kąt (°). Sprawdź długość obliczoną z rzutów.');
      } else if (scan.sharedPrints.contains(segment.id)) {
        warnings.add(english
            ? 'Run $label · line used more than once. Check both ends and enter the dimension.'
            : 'Odcinek $label · linia użyta kilka razy. Sprawdź oba końce i wpisz wymiar.');
      } else {
        warnings.add(english
            ? 'Run $label · conflicting readings. Check both ends and confirm the ISO dimension before cutting.'
            : 'Odcinek $label · różne odczyty. Sprawdź oba końce i potwierdź wymiar ISO przed cięciem.');
      }
    }
    final dir = (to - from).unit ?? PipeSceneVec.east;
    runs.add(PipeSceneRun(
      id: segment.id,
      startNode: openId(segment, from: true),
      endNode: openId(segment, from: false),
      label: planned?.label ?? segment.id,
      start: from,
      end: to,
      lengthMm: iso ?? length,
      startBodyMm: necks[segment.fromId]?.length ??
          bodies[segment.fromId]?.half ??
          tees[segment.fromId]?.reach(segment.id) ??
          0,
      endBodyMm: necks[segment.toId]?.length ??
          bodies[segment.toId]?.half ??
          tees[segment.toId]?.reach(segment.id) ??
          0,
      rootGapMm: planned?.gapMm ?? 0,
      printConflict: printConflict,
      cutMm: planned != null &&
              !printConflict &&
              !disputedPipes.contains(planned.sourceId) &&
              !conflicts.containsKey(segment.fromId) &&
              !conflicts.containsKey(segment.toId) &&
              planned.isComplete &&
              (allowedCuts == null || allowedCuts.contains(planned.sourceId)) &&
              (length - (iso ?? length)).abs() <= 0.6
          ? planned.cutMm
          : null,
      directionLabel: directionLabelOf(dir, PipeSceneFrame.geographic),
      route: backwards.contains(segment) != reverse
          ? (from: segment.toId, to: segment.fromId, backwards: true)
          : (from: segment.fromId, to: segment.toId, backwards: false),
      odMm: planned?.diameterMm ?? previewOdMm(planned?.dn ?? segment.dn),
      dn: planned?.dn ?? segment.dn,
    ));
    // A plausibility check, not a fabrication minimum. Keep the actual
    // calculated length and link the warning to the original dimension.
    final cut = runs.last.cutMm;
    final wall = planned?.wallThicknessMm;
    if (cut != null && wall != null && cut > 0 && cut < wall) {
      final label = runs.last.label;
      if (segment.id.isNotEmpty) dimensionWarnings[warnings.length] = segment.id;
      warnings.add(english
          ? 'Run $label · CUT is shorter than the wall thickness. Recheck the ISO dimension, fittings and gaps.'
          : 'Odcinek $label · CUT jest krótszy niż grubość ścianki. Sprawdź wymiar ISO, kształtki i szczeliny.');
    }
    for (final side in [true, false]) {
      (byNode[openId(segment, from: side)] ??= []).add(runs.last);
    }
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
    // Coincident coordinates alone do not prove that pipes are connected.
    final attached = [...?byNode[component.id]];
    if (attached.length == 3) {
      final legs = scan.segments
          .where((s) =>
              !s.auxiliary &&
              (s.fromId == component.id || s.toId == component.id))
          .toList();
      final roles = portRoles(component, legs);
      if (conflictingTee(component, legs, roles)) {
        final labels = attached.map((r) => r.label).join(', ');
        final overlap = <String>{};
        for (var i = 0; i < attached.length; i++) {
          final a = attached[i], b = attached[(i + 1) % attached.length];
          final u = a.startNode == component.id ? a.delta : -a.delta;
          final v = b.startNode == component.id ? b.delta : -b.delta;
          if ((u.unit?.dot(v.unit ?? PipeSceneVec.zero) ?? 0) > .999999) {
            overlap.addAll([a.label, b.label]);
          }
        }
        final pair = overlap.join(', ');
        final issue = overlap.isNotEmpty
            ? english
                ? 'Tee ${component.id} · runs $pair overlap. Check their directions from the tee before cutting.'
                : 'Trójnik ${component.id} · odcinki $pair nakładają się. Przed cięciem sprawdź ich kierunki względem trójnika.'
            : english
                ? 'Tee ${component.id} — check runs $labels. Two legs must run straight through with a 90° branch.'
                : 'Trójnik ${component.id} — sprawdź odcinki $labels. Dwie rury powinny tworzyć przelot, a trzecia odejście pod kątem 90°.';
        if (teeWarnings[component.id] case final index?) {
          warnings[index] = issue;
        } else {
          warnings.add(issue);
        }
      }
      var index = attached.indexWhere((r) => roles?[r.id] == PortRole.branch);
      if (index < 0 && component.runIds.length == 2) {
        final rest = attached.where((r) => !component.runIds.contains(r.id));
        if (rest.length == 1) index = attached.indexOf(rest.single);
      }
      if (index < 0) {
        for (var i = 0; i < 3; i++) {
          final a = attached[(i + 1) % 3].delta.unit,
              b = attached[(i + 2) % 3].delta.unit;
          if (a != null && b != null && a.dot(b).abs() > .999) {
            index = i;
            break;
          }
        }
      }
      if (index >= 0) attached.add(attached.removeAt(index));
    }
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
      angle = sceneBendAngleDeg(-incoming!, outgoing);
      if (_kindOf(component) == PipeSceneFittingKind.elbow) {
        final expected =
            component.angleDeg ?? (component.type == 'elbow45' ? 45.0 : 90.0);
        if ((angle - expected).abs() > 2) {
          warnings.add(english
              ? 'Elbow ${component.id}: check directions of ${attached[0].label} and ${attached[1].label}. The scan gives ${angle.toStringAsFixed(1)}° instead of $expected°.'
              : 'Kolano ${component.id} — sprawdź kierunki ${attached[0].label} i ${attached[1].label}. Ze skanu wynika ${angle.toStringAsFixed(1)}° zamiast $expected°.');
        }
      }
    } else if (attached.length == 1 &&
        !unmeasuredEnds.contains(component.id) &&
        _kindOf(component) == PipeSceneFittingKind.elbow) {
      final free = directionVector(component.freeDirection);
      if (free == null) {
        warnings.add(english
            ? 'Elbow ${component.id} — missing outlet direction. The bend cannot be shown.'
            : 'Kolano ${component.id} — brak kierunku wolnego końca. Łuk jest ukryty.');
      } else {
        final out = PipeSceneVec.fromScan(free);
        final actual = sceneBendAngleDeg(-incoming!, out);
        final declared = component.angleDeg ??
            (component.type == 'elbow45'
                ? 45.0
                : component.type == 'elbow90'
                    ? 90.0
                    : null);
        if (actual >= 8 &&
            actual <= 172 &&
            (declared == null || (declared - actual).abs() < 1)) {
          outgoing = out;
          angle = actual;
        } else {
          warnings.add(english
              ? 'Check elbow ${component.id}: conflicting port direction.'
              : 'Sprawdź kolano ${component.id}. Kierunek nie zgadza się z kątem.');
        }
      }
    }
    if (attached.length >= 3) {
      branch = (attached[2].start - at).length < 0.6
          ? attached[2].delta
          : -attached[2].delta;
    }
    fittings.add(PipeSceneFitting(
      id: component.id,
      node: component.id,
      connection: _connection(component),
      elbowTakeoutMm: elbowTakeouts[component.id],
      elbowDegrees: component.angleDeg ??
          switch (component.type) {
            'elbow45' => 45.0,
            'elbow90' => 90.0,
            _ => null,
          },
      weldNeck: necks[component.id],
      checkFlange: checkFlanges.contains(component.id),
      reducer: bodies[component.id],
      tee: attached.length == 3 ? tees[component.id] : null,
      kind: _kindOf(component),
      at: at,
      label: component.label ??
          component.instrumentTag ??
          scanToolName(component) ??
          component.type,
      dn: scanComponentSizes(component, scan.sizeNotation).$1 ??
          attached.firstOrNull?.dn,
      incoming: incoming ?? inlineAxis,
      outgoing: outgoing,
      branch: branch,
      angleDeg: angle ?? component.angleDeg,
      terminalRunId: attached.length == 1 &&
              _kindOf(component) == PipeSceneFittingKind.elbow
          ? attached.single.id
          : null,
      toolName: scanToolName(component) ?? component.type,
    ));
  }

  return checkElbowGeometry(
      PipeScene(
        elbowIssues: conflicts,
        dimensionWarnings: Map.unmodifiable(dimensionWarnings),
        directionWarnings: Map.unmodifiable(directionWarnings),
        reducerWarnings: Map.unmodifiable(reducerWarnings),
        runs: List.unmodifiable(reverse ? runs.reversed : runs),
        canReverseRoute: canReverse,
        omittedRunCount:
            scan.segments.where((s) => !s.auxiliary).length - runs.length,
        fittings: List.unmodifiable(fittings),
        frame: PipeSceneFrame.geographic,
        inferBends: false,
        drawingYaw: useSheetYaw ? _sheetYaw(scan) : null,
        warnings: List.unmodifiable(warnings),
        title: title,
      ),
      english: english);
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
