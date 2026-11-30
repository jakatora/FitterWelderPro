import 'dart:collection';
import 'dart:ui';
import 'pid_engineering_data.dart';
import 'pid_info.dart';
import 'pid_reader.dart';

typedef PidNeighbour = ({PidDrawingLink link, PipeTrace? part});
typedef PidPathStep = ({PipeTrace part, PidDrawingLink? via});

/// Mechanical connectivity in one registered project. An instrument signal
/// or intersection on the page never creates a navigable edge.
class PidProjectConnections {
  PidProjectConnections(List<PipeTrace> parts, String file) {
    for (final part in parts) {
      final ref = part.info.drawingReference;
      if (ref != null && ref.file == file) {
        (_placements[ref.id] ??= []).add(part);
      }
    }
  }

  final _placements = <String, List<PipeTrace>>{};

  Iterable<PipeTrace> equipmentAtEnds(List<PidPathStep> path) sync* {
    final ports =
        {path.first.part, path.last.part}.where((part) => part.info.kind == PidKind.nozzle);
    final owners =
        ports.map((p) => p.info.drawingReference!.ownerId).where((s) => s.isNotEmpty).toSet();
    final ends = ports.map((part) => part.info.drawingReference!.id).toSet();
    if (ends.isEmpty) return;
    for (final entries in _placements.values) {
      final equipment = entries.singleOrNull;
      if (equipment != null &&
          equipment.info.source == PidSource.engineering &&
          (owners.contains(equipment.info.drawingReference?.id) ||
              (equipment.info.equipmentReference?.ports.any((p) => ends.contains(p.id)) ??
                  false))) {
        yield equipment;
      }
    }
  }

  /// Match an explicitly drawn flow arrow to a local run of its own segment.
  /// Never transfer a mark onto a neighbouring parallel line or a crossing.
  List<PipeTrace> arrowsFor(List<PipeTrace> strokes) {
    final segments = <String, List<PipeTrace>>{};
    for (final pipe in strokes) {
      final id = pipe.info.drawingReference?.id;
      if (id != null && pipe.length > 0) (segments[id] ??= []).add(pipe);
    }
    final arrows = <PipeTrace>[];
    for (final entries in _placements.values) {
      final arrow = entries.singleOrNull;
      if (arrow == null ||
          arrow.length <= 0 ||
          arrow.info.kind != PidKind.flowArrow ||
          arrow.info.source != PidSource.engineering) {
        continue;
      }
      final parent = arrow.info.drawingReference!.ownerId;
      final runs = segments[parent];
      if (runs == null) continue;
      final a = Offset(arrow.x1, arrow.y1), b = Offset(arrow.x2, arrow.y2);
      final center = (a + b) / 2, axis = (b - a) / arrow.length;
      if (runs.any((p) {
        final u = Offset(p.x2 - p.x1, p.y2 - p.y1) / p.length;
        final delta = center - Offset(p.x1, p.y1);
        final d = delta.dx * u.dx + delta.dy * u.dy;
        return d >= 0 &&
            d <= p.length &&
            (delta - u * d).distance <= .65 &&
            (axis.dx * u.dx + axis.dy * u.dy).abs() >= .97;
      })) {
        arrows.add(arrow);
      }
    }
    return arrows;
  }

  List<PidNeighbour> neighbours(PipeTrace part) {
    final seen = <(String, String, int?)>{};
    final result = <PidNeighbour>[];
    for (final edge in part.info.drawingReference!.links) {
      if (!seen.add((edge.segmentId, edge.itemId, edge.node))) continue;
      final target = _placements[edge.itemId]?.singleOrNull;
      result.add((link: edge, part: target?.info.source == PidSource.engineering ? target : null));
    }
    return result;
  }

  bool _isTerminal(PipeTrace p) =>
      p.info.kind == PidKind.nozzle ||
      p.info.kind == PidKind.offPage ||
      p.info.equipmentReference != null ||
      p.info.kind == PidKind.equipment;

  /// Return one route with the fewest project connections to each reachable
  /// terminal. Different nozzles of an apparatus are separate destinations.
  List<List<PidPathStep>> pathsFrom(PipeTrace start) {
    final previous = <PipeTrace, ({PipeTrace parent, PidDrawingLink edge})>{};
    final visited = {start}, queue = Queue<PipeTrace>()..add(start);
    final results = <List<PidPathStep>>[];
    while (queue.isNotEmpty) {
      final here = queue.removeFirst();
      if (!identical(here, start) && _isTerminal(here)) {
        final path = <PidPathStep>[];
        var part = here;
        while (previous.containsKey(part)) {
          final step = previous[part]!;
          path.add((part: part, via: step.edge));
          part = step.parent;
        }
        results.add([(part: start, via: null), ...path.reversed]);
        continue;
      }
      for (final neighbour in neighbours(here)) {
        final target = neighbour.part;
        if (target == null || !visited.add(target)) continue;
        previous[target] = (parent: here, edge: neighbour.link);
        queue.add(target);
      }
    }
    return results;
  }

  /// Only highlight pipe strokes whose own source record names both devices.
  /// Two adjacent flanges may have no intervening drawn pipe at all.
  List<PipeTrace> strokesFor(List<PidPathStep> path) {
    final strokes = <PipeTrace>{};
    for (var i = 1; i < path.length; i++) {
      final edge = path[i].via!, previous = path[i - 1].part;
      if (previous.info.kind == PidKind.pipe) {
        strokes.add(previous);
        continue;
      }
      final first = previous.info.drawingReference!.id,
          second = path[i].part.info.drawingReference!.id;
      for (final p in _placements[edge.segmentId] ?? const <PipeTrace>[]) {
        if (p.info.kind != PidKind.pipe || p.info.source != PidSource.engineering) {
          continue;
        }
        final ends = p.info.drawingReference!.links.map((l) => l.itemId).toSet();
        if (ends.length == 2 && ends.contains(first) && ends.contains(second)) {
          strokes.add(p);
        }
      }
    }
    return strokes.toList();
  }
}
