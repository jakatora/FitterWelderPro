import 'dart:collection';
import 'dart:ui';
import 'pid_info.dart';
import 'pid_reader.dart';

Offset _a(PipeTrace p) => Offset(p.x1, p.y1);
Offset _b(PipeTrace p) => Offset(p.x2, p.y2);
Offset _other(PipeTrace p, Offset point) => point == _a(p) ? _b(p) : _a(p);

typedef PidFlowLeg = ({PipeTrace part, Offset start, Offset end});

enum PidFlowSide { suction, pump, discharge }

class PidFlowStep {
  const PidFlowStep(this.part, this.side, {this.header = false, this.anchor});
  final PipeTrace part;
  final PidFlowSide side;
  final bool header;
  final Offset? anchor;

  String title(bool pl) {
    if (header) {
      return switch (side) {
        PidFlowSide.suction => pl ? 'Kolektor ssawny' : 'Suction header',
        _ => pl ? 'Kolektor tłoczny' : 'Discharge header',
      };
    }
    return [part.info.noun(pl), part.info.tag].where((s) => s.isNotEmpty).join(' ');
  }
}

typedef _Header = ({Offset joint, List<PipeTrace> pipes});
typedef _SidePath = ({List<PidFlowLeg> outward, _Header header});

class PidPumpFlow {
  PidPumpFlow._(this.pump, this.suction, this.discharge, _Header inlet, _Header outlet)
      : parts = [
          ...{
            ...inlet.pipes,
            ...suction.map((e) => e.part),
            pump,
            ...discharge.map((e) => e.part),
            ...outlet.pipes
          }
        ],
        steps = [
          PidFlowStep(inlet.pipes.first, PidFlowSide.suction, header: true, anchor: inlet.joint),
          for (final leg in suction)
            if (leg.part.info.kind != PidKind.pipe) PidFlowStep(leg.part, PidFlowSide.suction),
          PidFlowStep(pump, PidFlowSide.pump),
          for (final leg in discharge)
            if (leg.part.info.kind != PidKind.pipe) PidFlowStep(leg.part, PidFlowSide.discharge),
          PidFlowStep(outlet.pipes.first, PidFlowSide.discharge, header: true, anchor: outlet.joint)
        ];
  final PipeTrace pump;
  final List<PidFlowLeg> suction, discharge;
  final List<PipeTrace> parts;
  final List<PidFlowStep> steps;

  /// Only show neighbours for a component on one verified pump branch.
  /// Route labels narrow the search; membership requires the actual component.
  static PidPumpFlow? forComponent(PipeTrace part, List<PipeTrace> drawing) {
    if (part.info.kind == PidKind.pump) return resolve(part, drawing);
    final route = part.info.route;
    if (route.isEmpty || part.info.needsReview || part.info.kind == PidKind.pipe) return null;
    PidPumpFlow? match;
    for (final pump in drawing.where(
        (p) => p.info.kind == PidKind.pump && (p.info.from == route || p.info.to == route))) {
      final flow = resolve(pump, drawing);
      if (flow == null || !flow.steps.any((s) => identical(s.part, part))) continue;
      if (match != null) return null;
      match = flow;
    }
    return match;
  }

  String description(PidFlowStep step, bool pl) {
    final info = step.part.info;
    if (step.header) {
      final label = info.original.isNotEmpty ? info.original : info.tag;
      return [label, 'DN ${info.dn}'].where((s) => s.isNotEmpty).join(' · ');
    }
    if (step.side == PidFlowSide.pump) {
      return pl
          ? 'Ssanie DN ${suction.last.part.info.dn} · Tłoczenie DN ${discharge.first.part.info.dn}'
          : 'Suction DN ${suction.last.part.info.dn} · Discharge DN ${discharge.first.part.info.dn}';
    }
    if (info.kind == PidKind.reducer) {
      final legs = step.side == PidFlowSide.suction ? suction : discharge;
      final i = legs.indexWhere((e) => e.part == step.part);
      if (i > 0 && i + 1 < legs.length) {
        final before = legs[i - 1].part.info.dn, after = legs[i + 1].part.info.dn;
        if (before.isNotEmpty && after.isNotEmpty) {
          final eccentric = RegExp(r'\bexz\b', caseSensitive: false).hasMatch(info.original);
          return [
            pl ? 'Z DN $before na DN $after' : 'DN $before to DN $after',
            if (eccentric) pl ? 'mimośrodowa' : 'eccentric'
          ].join(' · ');
        }
      }
    }
    if (info.kind == PidKind.valve && info.displayedValve == ValveType.unknown) {
      return [
        if (info.dn.isNotEmpty) 'DN ${info.dn}',
        pl ? 'typ do potwierdzenia' : 'type unconfirmed'
      ].join(' · ');
    }
    return info.dn.isNotEmpty ? 'DN ${info.dn}' : info.original;
  }

  /// Traverse the process piping on each identified pump port. Intersections
  /// of drawn lines are not junctions; only explicit segment ends can meet.
  /// Stop at the first unambiguous through header on each side.
  static PidPumpFlow? resolve(PipeTrace pump, List<PipeTrace> drawing) {
    final info = pump.info;
    if (info.kind != PidKind.pump ||
        !drawing.contains(pump) ||
        info.tag.isEmpty ||
        info.needsReview ||
        drawing.where((p) => p.info.kind == PidKind.pump && p.info.tag == info.tag).length != 1) {
      return null;
    }
    final ports = info.equipmentReference?.ports;
    if (ports == null || ports.length != 2 || info.from == info.to) return null;
    final headers = <Offset, List<PipeTrace>>{};
    for (final part in drawing) {
      if (part.info.kind != PidKind.pipe ||
          part.info.needsReview ||
          part.info.route.isEmpty ||
          part.length == 0) {
        continue;
      }
      for (final end in [_a(part), _b(part)]) {
        (headers[end] ??= []).add(part);
      }
    }

    _SidePath? follow(String portId, String route) {
      final port = ports.where((p) => p.id == portId).singleOrNull;
      if (port == null || route.isEmpty || port.lines.length != 1 || port.lines.single != route) {
        return null;
      }
      final inlet = portId == 'inlet';
      final attached = drawing
          .where((p) =>
              p.info.kind == PidKind.pipe &&
              p.info.route == route &&
              !p.info.needsReview &&
              (inlet ? p.info.to : p.info.from) == info.tag)
          .singleOrNull;
      if (attached == null || attached.info.dn.isEmpty || attached.info.dn != port.dn) return null;
      final center = (_a(pump) + _b(pump)) * .5;
      final aDistance = (_a(attached) - center).distance,
          bDistance = (_b(attached) - center).distance;
      if ((aDistance - bDistance).abs() < .01 ||
          aDistance > pump.length && bDistance > pump.length) {
        return null;
      }
      final origin = aDistance < bDistance ? _a(attached) : _b(attached);
      final adjacent = <Offset, List<PipeTrace>>{};
      for (final p in drawing) {
        if (p.length == 0 ||
            p.info.route != route ||
            p.info.needsReview ||
            !const {PidKind.pipe, PidKind.valve, PidKind.reducer, PidKind.flange}
                .contains(p.info.kind)) {
          continue;
        }
        for (final end in [_a(p), _b(p)]) {
          (adjacent[end] ??= []).add(p);
        }
      }
      if (adjacent[origin]?.length != 1) return null;
      final queue = Queue<Offset>()..add(origin);
      final visited = {origin};
      final previous = <Offset, PidFlowLeg>{};
      _Header? header;
      while (queue.isNotEmpty) {
        final here = queue.removeFirst(), edges = adjacent[here]!;
        if (here != origin && edges.length == 1 && edges.single.info.kind == PidKind.pipe) {
          final external = (headers[here] ?? []).where((p) => p.info.route != route).toList();
          if (external.isNotEmpty) {
            if (external.length != 2 || header != null) return null;
            final first = external.first, second = external.last;
            final u = (_other(first, here) - here) / first.length;
            final v = (_other(second, here) - here) / second.length;
            if (first.info.route != second.info.route ||
                first.info.dn.isEmpty ||
                first.info.dn != second.info.dn ||
                u.dx * v.dx + u.dy * v.dy > -.96) {
              return null;
            }
            header = (joint: here, pipes: external);
          }
        }
        for (final edge in edges) {
          if (identical(previous[here]?.part, edge)) continue;
          final next = _other(edge, here);
          if (!visited.add(next)) return null; // parallel paths or a loop
          previous[next] = (part: edge, start: here, end: next);
          queue.add(next);
        }
      }
      if (header == null) return null;
      final path = <PidFlowLeg>[];
      for (var at = header.joint; at != origin;) {
        final leg = previous[at]!;
        path.add(leg);
        at = leg.start;
      }
      return (outward: path.reversed.toList(), header: header);
    }

    final inlet = follow('inlet', info.from), outlet = follow('outlet', info.to);
    if (inlet == null ||
        outlet == null ||
        inlet.header.pipes.first.info.route == outlet.header.pipes.first.info.route) {
      return null;
    }
    return PidPumpFlow._(
        pump,
        [
          for (final leg in inlet.outward.reversed) (part: leg.part, start: leg.end, end: leg.start)
        ],
        outlet.outward,
        inlet.header,
        outlet.header);
  }
}
