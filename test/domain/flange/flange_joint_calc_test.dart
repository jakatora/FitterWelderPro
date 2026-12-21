// Katalog EN 1092-1 / ASME B16.5, długość, moment, krzyż i walidacja.

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/domain/flange/flange_joint_calc.dart';
import 'package:cut_list_app/domain/flange/flange_joint_tables.dart';

FlangeJointInput _en({
  int dn = 100,
  int pn = 16,
  double gasket = 2,
  double? thickness,
  double k = 0.16,
  double preload = 0.70,
  String grade = '8.8',
  bool studs = true,
}) =>
    FlangeJointInput(
      standard: FlangeStandard.en1092,
      dn: dn,
      rating: pn,
      gasketMm: gasket,
      thicknessOverrideMm: thickness,
      studs: studs,
      nutFactor: k,
      preloadFraction: preload,
      grade: grade,
    );

void main() {
  group('katalog', () {
    test('DN100 PN16 — 8 × M16, K 180, otwór 18', () {
      final s = lookupFlangeJoint(FlangeStandard.en1092, 100, 16)!;
      expect(s.boltCount, 8);
      expect(s.boltLabel, 'M16');
      expect(s.pcdMm, 180);
      expect(s.holeMm, 18);
      expect(s.odMm, 220);
      expect(s.flangeThicknessMm, 20);
    });

    test('DN50 PN16 — 4 × M16, K 125', () {
      final s = lookupFlangeJoint(FlangeStandard.en1092, 50, 16)!;
      expect(s.boltCount, 4);
      expect(s.boltLabel, 'M16');
      expect(s.pcdMm, 125);
    });

    test('DN150 PN40 — 8 × M24, K 250, otwór 26', () {
      final s = lookupFlangeJoint(FlangeStandard.en1092, 150, 40)!;
      expect(s.boltCount, 8);
      expect(s.boltLabel, 'M24');
      expect(s.pcdMm, 250);
      expect(s.holeMm, 26);
    });

    test('PN10 DN100 = PN16; PN25 DN100 = PN40', () {
      final a = lookupFlangeJoint(FlangeStandard.en1092, 100, 10)!;
      final b = lookupFlangeJoint(FlangeStandard.en1092, 100, 16)!;
      expect(a.pcdMm, b.pcdMm);
      expect(a.boltCount, b.boltCount);
      final c = lookupFlangeJoint(FlangeStandard.en1092, 100, 25)!;
      final d = lookupFlangeJoint(FlangeStandard.en1092, 100, 40)!;
      expect(c.pcdMm, d.pcdMm);
      expect(c.boltLabel, 'M20');
    });

    test('DN150 Class 300 — 12 × 3/4"', () {
      final s = lookupFlangeJoint(FlangeStandard.asmeB165, 150, 300)!;
      expect(s.boltCount, 12);
      expect(s.boltLabel, '3/4');
      expect(s.pcdMm, closeTo(10.625 * 25.4, 0.01));
      expect(s.holeMm, closeTo(0.88 * 25.4, 0.01));
    });

    test('DN100 Class 150 — 8 × 5/8", K 7-1/2"', () {
      final s = lookupFlangeJoint(FlangeStandard.asmeB165, 100, 150)!;
      expect(s.boltCount, 8);
      expect(s.boltLabel, '5/8');
      expect(s.pcdMm, closeTo(7.5 * 25.4, 0.01));
    });

    test('każda pozycja EN i ASME ma nakrętkę i dodatnie wymiary', () {
      for (final s in [...kEn1092Flanges, ...kAsmeB165Flanges]) {
        expect(s.boltCount % 4, 0, reason: s.key);
        expect(s.pcdMm, greaterThan(0), reason: s.key);
        expect(s.holeMm, greaterThan(0), reason: s.key);
        expect(lookupNut(s), isNotNull, reason: s.key);
      }
    });
  });

  group('krzyż', () {
    test('4 śruby: 1-3-2-4', () {
      expect(crossTightenOrder(4), [1, 3, 2, 4]);
    });
    test('8 śrub: 1-5-3-7-2-6-4-8', () {
      expect(crossTightenOrder(8), [1, 5, 3, 7, 2, 6, 4, 8]);
    });
    test('każda śruba dokładnie raz', () {
      for (final n in [4, 8, 12, 16, 20, 24]) {
        final o = crossTightenOrder(n);
        expect(o.toSet(), {for (var i = 1; i <= n; i++) i});
        expect(o.length, n);
      }
    });
  });

  group('obliczenie', () {
    test('DN100 PN16 daje długość, klucz 24 mm i moment dodatni', () {
      final out = computeFlangeJoint(_en());
      expect(out, isA<FlangeJointOk>());
      final r = (out as FlangeJointOk).result;
      expect(r.wrenchLabel, '24 mm');
      expect(r.orderLengthMm % 5, 0);
      expect(r.orderLengthMm, greaterThanOrEqualTo(r.requiredLengthMm));
      expect(r.torqueNm, greaterThan(0));
      expect(r.passes.map((p) => p.percent), [30, 60, 100]);
      expect(r.passes.last.torqueNm, r.torqueNm);
      expect(r.crossOrder, [1, 5, 3, 7, 2, 6, 4, 8]);
    });

    test('grubsza uszczelka wydłuża śrubę', () {
      final a = (computeFlangeJoint(_en(gasket: 2)) as FlangeJointOk).result;
      final b = (computeFlangeJoint(_en(gasket: 4.5)) as FlangeJointOk).result;
      expect(b.requiredLengthMm, greaterThan(a.requiredLengthMm));
    });

    test('śruba z jedną nakrętką jest krótsza od szpilki', () {
      final stud = (computeFlangeJoint(_en(studs: true)) as FlangeJointOk).result;
      final bolt =
          (computeFlangeJoint(_en(studs: false)) as FlangeJointOk).result;
      expect(bolt.requiredLengthMm, lessThan(stud.requiredLengthMm));
    });

    test('większe K podnosi moment', () {
      final a = (computeFlangeJoint(_en(k: 0.13)) as FlangeJointOk).result;
      final b = (computeFlangeJoint(_en(k: 0.20)) as FlangeJointOk).result;
      expect(b.torqueNm, greaterThan(a.torqueNm));
    });

    test('ASME DN100 Class 150 pokazuje długość z tabeli B16.5', () {
      final out = computeFlangeJoint(const FlangeJointInput(
        standard: FlangeStandard.asmeB165,
        dn: 100,
        rating: 150,
        gasketMm: 1.6,
        nutFactor: 0.16,
        preloadFraction: 0.50,
        grade: 'B7',
      ));
      final r = (out as FlangeJointOk).result;
      expect(r.catalogStudLabel, '3-1/2"');
      expect(r.wrenchLabel, '1-1/16"');
    });
  });

  group('walidacja', () {
    test('NaN / Infinity / ujemne — brak wyniku', () {
      for (final g in [double.nan, double.infinity, -1.0, 41.0]) {
        final out = computeFlangeJoint(_en(gasket: g));
        expect(out, isA<FlangeJointInvalid>(), reason: '$g');
        expect((out as FlangeJointInvalid).problems,
            contains(FlangeJointProblem.gasketInvalid));
      }
    });

    test('K poza zakresem i nie-skończone', () {
      for (final k in [double.nan, 0.0, 0.07, 0.31, double.infinity]) {
        final out = computeFlangeJoint(_en(k: k));
        expect(out, isA<FlangeJointInvalid>(), reason: '$k');
      }
    });

    test('nieznany DN', () {
      final out = computeFlangeJoint(_en(dn: 90, pn: 16));
      expect(out, isA<FlangeJointInvalid>());
      expect((out as FlangeJointInvalid).problems,
          contains(FlangeJointProblem.unknownFlange));
    });

    test('ujemna grubość nadpisana', () {
      final out = computeFlangeJoint(_en(thickness: -5));
      expect(out, isA<FlangeJointInvalid>());
    });
  });
}
