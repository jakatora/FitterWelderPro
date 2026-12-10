import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_pump_flow.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final ref = jsonDecode(File('assets/pid/reviewed_bg27.json').readAsStringSync());
  final original = (ref['parts'] as List).cast<Map>().map(PipeTrace.read).toList();
  test('a valve opens only its verified branch, even when neighbouring branches look alike', () {
    for (final (valve, pump) in [
      ('27.04.06', '27.04.03'),
      ('27.04.16', '27.04.13'),
      ('27.04.26', '27.04.23')
    ]) {
      final part = original.singleWhere((p) => p.info.tag == valve);
      final flow = PidPumpFlow.forComponent(part, original)!;
      expect(flow.pump.info.tag, pump);
      expect(flow.steps[4].part, same(part));
      expect(PidPumpFlow.forComponent(part, original.where((p) => p.info.tag != pump).toList()),
          isNull);
    }
    final service = original.singleWhere((p) => p.info.tag == '27.04.17');
    expect(PidPumpFlow.forComponent(service, original), isNull);
  });
  test('the diagram and isolated branch keep relative pipe diameters and reducer end radii', () {
    final mesh = PipeMesh(original);
    final pump = original.firstWhere((p) => p.info.kind == PidKind.pump);
    final flow = PidPumpFlow.resolve(pump, original)!;
    final branch = PipeMesh(flow.parts, referenceRadius: mesh.radius, boreScale: mesh.bores);
    final reducer = flow.steps[2].part;
    final idx = flow.suction.indexWhere((l) => l.part == reducer);
    double diameter(TubeRing ring) =>
        ring.map((p) => p.z).reduce(math.max) - ring.map((p) => p.z).reduce(math.min);
    for (final m in [mesh, branch]) {
      final before = m.tubes.firstWhere((t) => t.line == flow.suction[idx - 1].part);
      final after = m.tubes.firstWhere((t) => t.line == flow.suction[idx + 1].part);
      expect(diameter(before.a) / diameter(after.a), closeTo(150 / 80, 1e-7));
      double endBore(Offset end) {
        return [
          for (final t in m.tubes.where((t) => t.line == reducer)) ...[t.a, t.b]
        ]
            .where((r) =>
                (r.fold(Offset.zero, (a, p) => a + Offset(p.x, p.y)) / r.length.toDouble() - end)
                    .distance <
                .001)
            .map(diameter)
            .reduce(math.max);
      }

      expect(endBore(flow.suction[idx].start), closeTo(diameter(before.a), 1e-6));
      expect(endBore(flow.suction[idx].end), closeTo(diameter(after.a), 1e-6));
    }
  });
  test('explicit outside diameters take priority over differing nominal ratios', () {
    final a = PipeTrace(0, 0, 40, 0, TraceInk.red,
        const PidInfo(dn: '50', outerDiameterMm: 60.3, source: PidSource.engineering));
    final b = PipeTrace(0, 20, 40, 20, TraceInk.red,
        const PidInfo(dn: '15', outerDiameterMm: 21.3, source: PidSource.engineering));
    final bores = PipeMesh([a, b]).bores;
    expect(bores.outer, isTrue);
    expect(bores.factor(a.info) / bores.factor(b.info), closeTo(60.3 / 21.3, 1e-7));
  });
  for (final reverse in [false, true]) {
    test('BG27 pump bodies and discharge ports retain sheet coordinates when reversed: $reverse',
        () {
      final baseline = PipeMesh(original);
      final parts = [
        for (final p in original)
          if (reverse) PipeTrace(p.x2, p.y2, p.x1, p.y1, p.ink, p.info) else p
      ];
      final mesh = PipeMesh(parts);
      for (final p in parts.where((p) => p.info.kind == PidKind.pump)) {
        final tag = p.info.tag;
        final guide = mesh.spanGuides.singleWhere((g) => g.line == p);
        final expected = baseline.spanGuides.singleWhere((g) => g.line.info.tag == tag);
        final branch = PidPumpFlow.resolve(p, parts)!;
        expect(Offset(guide.to.x, guide.to.y), branch.discharge.first.start);
        expect(Offset(guide.from.x, guide.from.y),
            within(distance: 1e-7, from: Offset(expected.from.x, expected.from.y)));
        final solids = mesh.tubes.where((s) => s.line == p).toList();
        final reference = baseline.tubes.where((s) => s.line.info.tag == tag).toList();
        expect(solids.length, reference.length);
        for (var i = 0; i < solids.length; i++) {
          final vertex = solids[i].a.first, old = reference[i].a.first;
          expect(Offset(vertex.x, vertex.y), within(distance: 1e-7, from: Offset(old.x, old.y)));
        }
      }
    });
    test('verified BG27 process paths with reversed digitization: $reverse', () {
      final parts = reverse
          ? [for (final p in original) PipeTrace(p.x2, p.y2, p.x1, p.y1, p.ink, p.info)]
          : original;
      final pumps = parts.where((p) => p.info.kind == PidKind.pump);
      for (final pump in pumps) {
        final flow = PidPumpFlow.resolve(pump, parts)!;
        final series = pump.info.tag.substring(0, pump.info.tag.length - 1);
        expect(flow.steps[1].part.info.tag, '${series}1');
        expect(flow.steps[4].part.info.tag, '${series}6');
        expect(flow.steps[6].part.info.tag, '${series}8');
        expect(flow.steps[1].part.info.displayedValve, ValveType.butterfly);
        expect(flow.steps[6].part.info.displayedValve, ValveType.butterfly);
        expect(flow.description(flow.steps[4], true), 'DN 65 · typ do potwierdzenia');
        // On this photographed sheet the inlet approaches from the right,
        // while the discharge rises towards the second header.
        expect(flow.suction.last.start.dx, greaterThan(flow.suction.last.end.dx));
        expect(flow.discharge.first.start.dy, greaterThan(flow.discharge.first.end.dy));
        expect(flow.steps.first.part.info.route, 'HV00-200-VA-6 · A');
        expect(flow.steps.last.part.info.route, 'HV00-200-VA-6 · B');
        expect(flow.suction.first.start, flow.steps.first.anchor);
        expect(flow.discharge.last.end, flow.steps.last.anchor);
        expect(flow.parts.where((p) => p.info.dn == '15' || p.info.kind == PidKind.instrument),
            isEmpty);
        expect(flow.parts.where((p) => p.info.kind == PidKind.pump), [pump]);
        expect(flow.steps.map((s) => s.part.info.kind), [
          PidKind.pipe,
          PidKind.valve,
          PidKind.reducer,
          PidKind.pump,
          PidKind.valve,
          PidKind.reducer,
          PidKind.valve,
          PidKind.pipe
        ]);
        expect(flow.description(flow.steps[2], true), 'Z DN 150 na DN 80 · mimośrodowa');
        expect(flow.description(flow.steps[5], false), 'DN 65 to DN 150');
        for (final legs in [flow.suction, flow.discharge]) {
          for (var i = 1; i < legs.length; i++) {
            expect(legs[i].start, legs[i - 1].end);
          }
        }
      }
    });
  }
  test('lost, ambiguous, or only intersecting paths cannot certify a through-flow', () {
    final pump = original.firstWhere((p) => p.info.kind == PidKind.pump);
    final valve = original.firstWhere((p) => p.info.tag == '27.04.01');
    expect(PidPumpFlow.resolve(pump, original.where((p) => p != valve).toList()), isNull);
    expect(PidPumpFlow.resolve(pump, [...original, valve]), isNull);
    final wrong = valve.withInfo(PidInfo.read({...valve.info.toJson(), 'source': 'candidate'}));
    expect(PidPumpFlow.resolve(pump, [for (final p in original) p == valve ? wrong : p]), isNull);
    final flow = PidPumpFlow.resolve(pump, original)!;
    final start = flow.suction.first.start, header = flow.steps.first.part;
    final matching = original
        .where((p) =>
            p.info.route == header.info.route &&
            (p.x1 == start.dx && p.y1 == start.dy || p.x2 == start.dx && p.y2 == start.dy))
        .toSet();
    expect(matching, hasLength(2));
    final joined = PipeTrace(matching.first.x1, matching.first.y1, matching.last.x2,
        matching.last.y2, header.ink, header.info);
    expect(PidPumpFlow.resolve(pump, [...original.where((p) => !matching.contains(p)), joined]),
        isNull);
  });
}
