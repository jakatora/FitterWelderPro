import 'package:cut_list_app/domain/iso_notebook/iso_bom.dart';
import 'package:cut_list_app/domain/iso_notebook/iso_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const a = Offset(0, 0);
  const b = Offset(128, 0);
  const c = Offset(256, 0);

  final pipes = [
    const IsoRoutePipe(
      id: 'p1',
      label: 'R1',
      a: a,
      b: b,
      iso: '2000',
      cutMm: 1690,
      dn: 100,
    ),
    const IsoRoutePipe(
      id: 'p2',
      label: 'R2',
      a: b,
      b: c,
      iso: '800',
      cutMm: 640,
      dn: 100,
    ),
  ];

  test('BOM sumuje CUT rur wg DN i liczy kształtki oraz spoiny', () {
    final bom = buildIsoBom(
      pipes: pipes,
      fittings: const [
        IsoRouteFitting(id: 'e', pos: b, toolName: 'elbow90', dn: 100),
        IsoRouteFitting(id: 'f1', pos: a, toolName: 'flange', dn: 100),
        IsoRouteFitting(id: 'v', pos: c, toolName: 'gateValve', dn: 100),
      ],
    );
    expect(bom.pipes, hasLength(1));
    expect(bom.pipes.single.dn, 100);
    expect(bom.pipes.single.pieceCount, 2);
    expect(bom.pipes.single.cutMm, closeTo(2330, 1e-9));
    expect(bom.pipes.single.cutM, closeTo(2.330, 1e-9));
    expect(
      bom.fittings.map((f) => f.toolName),
      containsAll(['elbow90', 'flange', 'gateValve']),
    );
    expect(bom.welds.shopCount + bom.welds.fieldCount, greaterThan(0));
    final text = isoBomTextLines(bom, polish: true).join('\n');
    expect(text, contains('DN100'));
    expect(text, contains('Kolano 90°'));
    expect(text, contains('BW'));
  });

  test('para kołnierzy DN100 dostaje uszczelkę i komplet śrub Class 150', () {
    final bom = buildIsoBom(
      pipes: pipes,
      fittings: const [
        IsoRouteFitting(id: 'f1', pos: b, toolName: 'flange', dn: 100),
        IsoRouteFitting(id: 'f2', pos: b, toolName: 'flange', dn: 100),
      ],
    );
    expect(bom.fasteners, hasLength(1));
    expect(bom.fasteners.single.dn, 100);
    expect(bom.fasteners.single.gasketCount, 1);
    expect(bom.fasteners.single.boltKitCount, 1);
    expect(bom.fasteners.single.boltsPerKit, 8);
    expect(bom.fasteners.single.boltSize, '5/8');
  });

  test('kołnierz bez DN nie dostaje zmyślonej liczby śrub', () {
    final bom = buildIsoBom(
      pipes: [
        const IsoRoutePipe(
          id: 'p1',
          label: 'R1',
          a: a,
          b: b,
          iso: '1000',
          cutMm: 900,
        ),
      ],
      fittings: const [
        IsoRouteFitting(id: 'f1', pos: a, toolName: 'flange'),
      ],
    );
    expect(bom.fasteners.single.dn, isNull);
    expect(bom.fasteners.single.gasketCount, 0);
    expect(bom.fasteners.single.boltsPerKit, isNull);
    expect(
      isoBomTextLines(bom, polish: true).join('\n'),
      contains('nie szacuję'),
    );
  });

  test('podział spoola rozdziela BW i FW w BOM', () {
    final bom = buildIsoBom(
      pipes: pipes,
      fittings: const [
        IsoRouteFitting(id: 'e', pos: b, toolName: 'elbow90', dn: 100),
        IsoRouteFitting(id: 'brk', pos: b, toolName: 'spoolBreak'),
      ],
    );
    expect(bom.spools.spools.map((s) => s.id), ['SP-01', 'SP-02']);
    expect(bom.welds.fieldCount, greaterThan(0));
  });
}
