import 'package:cut_list_app/domain/iso_notebook/iso_route.dart';
import 'package:cut_list_app/domain/iso_notebook/iso_spool_plan.dart';
import 'package:flutter_test/flutter_test.dart';

IsoRoutePipe _pipe(
  String id,
  String label,
  Offset a,
  Offset b, {
  String iso = '1000',
  double cut = 900,
  int dn = 100,
}) =>
    IsoRoutePipe(
      id: id,
      label: label,
      a: a,
      b: b,
      iso: iso,
      cutMm: cut,
      dn: dn,
    );

void main() {
  const a = Offset(0, 0);
  const b = Offset(128, 0);
  const c = Offset(256, 0);
  const d = Offset(256, 128);

  test('bez podziału cała trasa to jeden spool SP-01', () {
    final plan = planIsoSpools(pipes: [
      _pipe('p1', 'R1', a, b),
      _pipe('p2', 'R2', b, c),
    ]);
    expect(plan.spools.map((s) => s.id), ['SP-01']);
    expect(plan.pipeSpool, {'p1': 'SP-01', 'p2': 'SP-01'});
    expect(plan.hasSplit, isFalse);
  });

  test('podział na złączu numeruje SP-01 i SP-02 w kolejności czytania', () {
    final plan = planIsoSpools(
      pipes: [
        _pipe('p1', 'R1', a, b),
        _pipe('p2', 'R2', b, c),
      ],
      fittings: const [
        IsoRouteFitting(
          id: 'brk',
          pos: b,
          toolName: 'spoolBreak',
        ),
        IsoRouteFitting(id: 'e1', pos: b, toolName: 'elbow90', dn: 100),
      ],
    );
    expect(plan.spools.map((s) => s.id), ['SP-01', 'SP-02']);
    expect(plan.pipeSpool['p1'], 'SP-01');
    expect(plan.pipeSpool['p2'], 'SP-02');
    expect(plan.spools[0].pipeLabels, ['R1']);
    expect(plan.spools[1].pipeLabels, ['R2']);
    expect(plan.fieldWeldCount, greaterThan(0));
  });

  test('spoina na styku spooli jest FW, spoina wewnątrz spoola jest BW', () {
    final plan = planIsoSpools(
      pipes: [
        _pipe('p1', 'R1', a, b),
        _pipe('p2', 'R2', b, c),
        _pipe('p3', 'R3', c, d),
      ],
      fittings: const [
        IsoRouteFitting(id: 'w1', pos: b, toolName: 'elbow90', dn: 100),
        IsoRouteFitting(id: 'brk', pos: c, toolName: 'spoolBreak'),
        IsoRouteFitting(id: 'w2', pos: c, toolName: 'elbow90', dn: 100),
      ],
    );
    expect(plan.pipeSpool['p1'], 'SP-01');
    expect(plan.pipeSpool['p2'], 'SP-01');
    expect(plan.pipeSpool['p3'], 'SP-02');
    final atB = plan.welds.where((w) => (w.at - b).distance < 1);
    final atC = plan.welds.where((w) => (w.at - c).distance < 1);
    expect(atB, isNotEmpty);
    expect(atB.every((w) => w.kind == IsoWeldKind.shop), isTrue);
    expect(atC, isNotEmpty);
    expect(atC.every((w) => w.kind == IsoWeldKind.field), isTrue);
    expect(plan.shopWeldCount, greaterThan(0));
    expect(plan.fieldWeldCount, greaterThan(0));
  });

  test('jawna spoina montażowa zostaje FW także bez podziału spoola', () {
    final plan = planIsoSpools(
      pipes: [_pipe('p1', 'R1', a, b)],
      fittings: const [
        IsoRouteFitting(id: 'fw', pos: b, toolName: 'fieldWeld'),
      ],
    );
    expect(plan.spools.single.id, 'SP-01');
    expect(plan.fieldWeldCount, greaterThan(0));
  });

  test('dwa podziały dają SP-01, SP-02, SP-03', () {
    const e = Offset(384, 128);
    final plan = planIsoSpools(
      pipes: [
        _pipe('p1', 'R1', a, b),
        _pipe('p2', 'R2', b, c),
        _pipe('p3', 'R3', c, d),
        _pipe('p4', 'R4', d, e),
      ],
      fittings: const [
        IsoRouteFitting(id: 'b1', pos: b, toolName: 'spoolBreak'),
        IsoRouteFitting(id: 'b2', pos: d, toolName: 'spoolBreak'),
      ],
    );
    expect(plan.spools.map((s) => s.id), ['SP-01', 'SP-02', 'SP-03']);
    expect(plan.pipeSpool['p1'], 'SP-01');
    expect(plan.pipeSpool['p2'], 'SP-02');
    expect(plan.pipeSpool['p4'], 'SP-03');
  });

  test('etykieta spoola ma dwa znaki do SP-99', () {
    expect(isoSpoolLabel(1), 'SP-01');
    expect(isoSpoolLabel(2), 'SP-02');
    expect(isoSpoolLabel(12), 'SP-12');
  });
}
