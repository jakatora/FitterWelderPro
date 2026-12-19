import 'dart:math' as math;

import 'package:cut_list_app/domain/fitter/fitter_calcs.dart';
import 'package:cut_list_app/domain/fitter/pipe_route.dart';
import 'package:cut_list_app/domain/fitter/rolling_offset.dart';
import 'package:cut_list_app/domain/fitter/unit_conversion.dart';
import 'package:cut_list_app/domain/welding/heat_input.dart';
import 'package:cut_list_app/domain/welding/preheat.dart';
import 'package:cut_list_app/services/iso_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wstawka 90° ma run dokładnie 0, nie resztkę z tan(π/2)', () {
    final r = insertBetweenElbows(
        offsetMm: 300, angleDeg: 90, takeoutMm: 152, weldGapMm: 3);
    expect(r.runMm, 0);
    expect(r.travelMm, closeTo(300, 1e-12));
    expect(r.cutMm, closeTo(300 - 304 - 6, 1e-12));
  });

  test('wstawka odrzuca kąt powyżej 90° zamiast liczyć ujemny run', () {
    final r = insertBetweenElbows(
        offsetMm: 300, angleDeg: 120, takeoutMm: 35);
    expect(r.travelMm.isNaN, isTrue);
    expect(r.runMm.isNaN, isTrue);
  });

  test('trasa rury nie chowa ujemnego odcinka w sumie', () {
    final r = computePipeRoute(
        h1: 200, h2: 100, x: 100, y: 100, r: 152, gapMm: 3);
    expect(r.seg1, lessThan(0));
    expect(r.total, r.seg1 + r.seg2 + r.seg3);
    expect(r.total, lessThan(0));
  });

  test('rolling offset 300/400/45° zostaje 500 / 707.1 / 500', () {
    final r = rollingOffset(riseMm: 300, spreadMm: 400, angleDeg: 45)!;
    expect(r.trueOffsetMm, closeTo(500, 1e-9));
    expect(r.travelMm, closeTo(500 * math.sqrt2, 1e-9));
    expect(r.runMm, closeTo(500, 1e-9));
  });

  test('1 cal = 25,4 mm, a 76" w ISO to 1930,4 mm', () {
    expect(convertLength(1, LengthUnit.inch, LengthUnit.mm), closeTo(25.4, 1e-12));
    expect(parseIsoExpression('76"'), closeTo(1930.4, 1e-9));
    expect(parseIsoExpression('10 in'), closeTo(254, 1e-9));
  });

  test('heat input TIG 12 V / 100 A / 100 mm/min: EN 0,432 i ASME 0,720', () {
    final en = heatInputKJPerMm(
      volts: 12,
      amps: 100,
      travelMmPerMin: 100,
      standard: HeatInputStandard.en1011,
      efficiency: 0.6,
    );
    final asme = heatInputKJPerMm(
      volts: 12,
      amps: 100,
      travelMmPerMin: 100,
      standard: HeatInputStandard.asmeIx,
      efficiency: 0.6,
    );
    expect(en, closeTo(0.432, 1e-12));
    expect(asme, closeTo(0.720, 1e-12));
    expect(
      heatInputKJPerMm(
        volts: 12,
        amps: 100,
        travelMmPerMin: 0,
        standard: HeatInputStandard.en1011,
        efficiency: 0.6,
      ),
      isNull,
    );
  });

  test('CE IIW dla C 0,20 / Mn 1,00 wynosi 0,3666…', () {
    expect(
      carbonEquivalentIiw(c: 0.20, mn: 1.00),
      closeTo(0.20 + 1.00 / 6.0, 1e-12),
    );
  });

  test('masa rury DN100 Sch 40: OD 114,3 t 6,02', () {
    final kgm = pipeMassKgPerM(114.3, 6.02, kPipeDensityKgM3[PipeMaterial.cs]!);
    final expected = 7850 * math.pi * (114.3 - 6.02) * 6.02 / 1e6;
    expect(kgm, closeTo(expected, 1e-9));
  });
}
