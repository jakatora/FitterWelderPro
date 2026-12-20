import 'package:cut_list_app/domain/iso_notebook/iso_route.dart';
import 'package:cut_list_app/domain/iso_notebook/iso_route_check.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const a = Offset(0, 0);
  const b = Offset(128, 0);
  const c = Offset(256, 0);

  test('czysta trasa nie zgłasza uwag', () {
    final issues = checkIsoRoute(
      pipes: const [
        IsoRoutePipe(
          id: 'p1',
          label: 'R1',
          a: a,
          b: b,
          iso: '2000',
          cutMm: 1690,
          dn: 100,
        ),
      ],
      fittings: const [
        IsoRouteFitting(id: 'e1', pos: a, toolName: 'elbow90', dn: 100),
        IsoRouteFitting(id: 'e2', pos: b, toolName: 'elbow90', dn: 100),
      ],
    );
    expect(issues, isEmpty);
  });

  test('brak długości i nieprawidłowy wymiar są błędami odcinka', () {
    final missing = checkIsoRoute(pipes: const [
      IsoRoutePipe(id: 'p1', label: 'R1', a: a, b: b),
    ]);
    expect(missing.single.code, 'missing_length');
    expect(missing.single.pipeLabel, 'R1');

    final invalid = checkIsoRoute(pipes: const [
      IsoRoutePipe(id: 'p1', label: 'R1', a: a, b: b, iso: 'abc', cutMm: 10),
    ]);
    expect(invalid.single.code, 'invalid_length');
  });

  test('CUT ≤ 0 jest błędem, krótki odcinek między kształtkami też', () {
    final zero = checkIsoRoute(pipes: const [
      IsoRoutePipe(
        id: 'p1',
        label: 'R1',
        a: a,
        b: b,
        iso: '100',
        cutMm: 0,
      ),
    ]);
    expect(zero.single.code, 'cut_not_positive');

    final pup = checkIsoRoute(
      pipes: const [
        IsoRoutePipe(
          id: 'p1',
          label: 'R1',
          a: a,
          b: b,
          iso: '80',
          cutMm: 32,
          dn: 50,
        ),
      ],
      fittings: const [
        IsoRouteFitting(id: 'e1', pos: a, toolName: 'elbow90', dn: 50),
        IsoRouteFitting(id: 'e2', pos: b, toolName: 'elbow90', dn: 50),
      ],
    );
    expect(pup.single.code, 'short_pup');
  });

  test('krótki odcinek z wolnym końcem nie jest fałszywym alarmem', () {
    final issues = checkIsoRoute(
      pipes: const [
        IsoRoutePipe(
          id: 'p1',
          label: 'R1',
          a: a,
          b: b,
          iso: '80',
          cutMm: 40,
        ),
      ],
      fittings: const [
        IsoRouteFitting(id: 'e1', pos: a, toolName: 'elbow90', dn: 50),
      ],
    );
    expect(issues.where((i) => i.code == 'short_pup'), isEmpty);
  });

  test('prawie domknięta pętla < 50 mm na osiach jest ostrzeżeniem', () {
    // Square 1000 × 1000 × 1000, last leg 960 so the end misses the start
    // by 40 mm on one axis — typical tape error, not a designed opening.
    final issues = checkIsoRoute(pipes: const [
      IsoRoutePipe(
        id: 'p1',
        label: 'R1',
        a: Offset(0, 0),
        b: Offset(64, 0),
        iso: '1000',
        cutMm: 1000,
      ),
      IsoRoutePipe(
        id: 'p2',
        label: 'R2',
        a: Offset(64, 0),
        b: Offset(96, 55.42562584220407),
        iso: '1000',
        cutMm: 1000,
      ),
      IsoRoutePipe(
        id: 'p3',
        label: 'R3',
        a: Offset(96, 55.42562584220407),
        b: Offset(32, 55.42562584220407),
        iso: '1000',
        cutMm: 1000,
      ),
      IsoRoutePipe(
        id: 'p4',
        label: 'R4',
        a: Offset(32, 55.42562584220407),
        b: Offset(1.28, 2.217025033688163),
        iso: '960',
        cutMm: 960,
      ),
    ]);
    expect(issues.where((i) => i.code == 'near_loop'), isNotEmpty);
    expect(
      issues.where((i) => i.code == 'near_loop').single.level,
      IsoRouteIssueLevel.warning,
    );
  });

  test('otwarta trasa z końcami daleko od startu nie alarmuje o pętli', () {
    final issues = checkIsoRoute(pipes: [
      const IsoRoutePipe(
        id: 'p1',
        label: 'R1',
        a: a,
        b: b,
        iso: '2000',
        cutMm: 2000,
      ),
      const IsoRoutePipe(
        id: 'p2',
        label: 'R2',
        a: b,
        b: c,
        iso: '1500',
        cutMm: 1500,
      ),
    ]);
    expect(issues.where((i) => i.code == 'near_loop'), isEmpty);
  });
}
