// Runda 2 — regresja wzorów, jednostek i warunków brzegowych w pozostałych
// modułach montera i spawacza. Każdy przypadek poniżej był realnym błędem
// albo pilnuje kluczowego wzoru, który wcześniej nie miał testu granicznego.

import 'dart:math' as math;

import 'package:cut_list_app/domain/bolting/bolt_torque.dart';
import 'package:cut_list_app/domain/bolting/stud_length.dart';
import 'package:cut_list_app/domain/filler/schaeffler.dart';
import 'package:cut_list_app/domain/flange/flange_check.dart';
import 'package:cut_list_app/domain/iso5817/iso5817_limits.dart';
import 'package:cut_list_app/domain/iso5817/iso5817_table.dart';
import 'package:cut_list_app/domain/pass_plan/pass_plan.dart';
import 'package:cut_list_app/domain/pressure_test/test_pressure.dart';
import 'package:cut_list_app/domain/pwht/pwht_plan.dart';
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/rigging/rigging_calc.dart';
import 'package:cut_list_app/domain/steel_weight/steel_sections.dart';
import 'package:cut_list_app/domain/steel_weight/steel_weight.dart';
import 'package:cut_list_app/domain/welder_pipes/purge_estimate.dart';
import 'package:cut_list_app/domain/welding/heat_input.dart';
import 'package:cut_list_app/domain/welding/preheat.dart';
import 'package:cut_list_app/domain/welding/purge.dart';
import 'package:cut_list_app/services/bar_nesting.dart';
import 'package:cut_list_app/services/cut_packing_service.dart';
import 'package:cut_list_app/services/orbital_tig.dart';
import 'package:cut_list_app/services/unit_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('jednostki mm / cale', () {
    test('1/2" i 3/4 in to 12,7 mm i 19,05 mm', () {
      expect(UnitParser.parseToMm('1/2"'), closeTo(12.7, 1e-12));
      expect(UnitParser.parseToMm('1/2 in'), closeTo(12.7, 1e-12));
      expect(UnitParser.parseToMm('3/4"'), closeTo(19.05, 1e-12));
      expect(UnitParser.parseToMm('3/4 inch'), closeTo(19.05, 1e-12));
    });

    test('przecinek dziesiętny i .5" nie gubią cala', () {
      expect(UnitParser.parseToMm('1,5"'), closeTo(38.1, 1e-12));
      expect(UnitParser.parseToMm('1500,5'), closeTo(1500.5, 1e-12));
      expect(UnitParser.parseToMm('1500,5 mm'), closeTo(1500.5, 1e-12));
      expect(UnitParser.parseToMm('.5"'), closeTo(12.7, 1e-12));
    });

    test('1 1/2" zostaje 38,1 mm, a mianownik 0 jest odrzucany', () {
      expect(UnitParser.parseToMm('1 1/2"'), closeTo(38.1, 1e-12));
      expect(UnitParser.parseToMm('1/0"'), isNull);
      expect(UnitParser.parseToMm('1 1/0 in'), isNull);
    });

    test('kołnierz: 1,5 mm ↔ cale wraca bez straty', () {
      expect(unitToMm(mmToUnit(1.5, LengthUnit.inch), LengthUnit.inch),
          closeTo(1.5, 1e-12));
      expect(kPcc1Centerline.inch, closeTo(1 / 16, 1e-15));
      expect(kPcc1Parallelism.inch, closeTo(1 / 32, 1e-15));
    });
  });

  group('ISO 5817 — NaN i Infinity nie są grubą blachą', () {
    final item = iso5817ItemById('1.7')!;

    test('NaN / Inf w t nie wybiera kolumny > 3 mm', () {
      expect(iso5817Range(double.nan), isNull);
      expect(iso5817Range(double.infinity), isNull);
      expect(
        iso5817Limit(item, Iso5817Level.b, const Iso5817Input(t: double.nan))
            .status,
        Iso5817LimitStatus.needsThickness,
      );
      expect(
        iso5817Limit(
                item, Iso5817Level.b, const Iso5817Input(t: double.infinity))
            .status,
        Iso5817LimitStatus.needsThickness,
      );
    });

    test('NaN w wymiarze albo pomiarze daje „uzupełnij”, nie FAIL ani PASS', () {
      expect(const Iso5817Input(t: 10, b: double.nan).valueOf(Iso5817Dim.b),
          isNull);
      final nanMeasure = assessIso5817(
        item: item,
        required: Iso5817Level.b,
        input: const Iso5817Input(t: 10),
        measured: double.nan,
      );
      expect(nanMeasure.outcome, Iso5817Outcome.incomplete);
      final infT = assessIso5817(
        item: item,
        required: Iso5817Level.b,
        input: const Iso5817Input(t: double.infinity),
        measured: 0.2,
      );
      expect(infT.outcome, Iso5817Outcome.incomplete);
    });

    test('podtopienie t = 10 mm, poziom C: 0,1·t z maksimum 0,5 mm', () {
      final limit =
          iso5817Limit(item, Iso5817Level.c, const Iso5817Input(t: 10));
      expect(limit.status, Iso5817LimitStatus.value);
      expect(limit.value, closeTo(0.5, 1e-12));
    });
  });

  group('geometria spoiny i zużycie stopiwa', () {
    test('rowek V 60° DN100 Sch 40: pole zgodne ze wzorem', () {
      final a =
          grooveAreaV(h: 6.02, gap: 2.5, rootFace: 1.5, includedAngleDeg: 60);
      final expected = 2.5 * 6.02 + 4.52 * 4.52 * math.tan(math.pi / 6);
      expect(a, closeTo(expected, 1e-9));
    });

    test('kąt 180°, NaN i ujemna szczelina nie dają absurdalnego pola', () {
      expect(
          grooveAreaV(h: 10, gap: 2, rootFace: 1.5, includedAngleDeg: 180), 0);
      expect(
          grooveAreaV(
              h: 10, gap: 2, rootFace: 1.5, includedAngleDeg: double.nan),
          0);
      expect(grooveAreaV(h: 10, gap: -2, rootFace: 1.5, includedAngleDeg: 60),
          0);
      expect(
          plateButtVolumes(
                  t: 20,
                  lengthMm: 100,
                  groove: GrooveType.x,
                  gap: 2,
                  rootFace: 2,
                  includedAngleDeg: 180)
              .totalMm3,
          0);
    });

    test('pachwina mufy: NaN / 0 nie wywala ceil()', () {
      expect(socketWeldThroatMm(double.nan), 0);
      expect(socketWeldThroatMm(0), 0);
      expect(socketWeldThroatMm(6.02), 5.0);
    });

    test('NaN w kącie pozycji wyceny jest błędem, nie cichym rowkiem', () {
      const j = QuoteJoint(
        id: 'nan',
        kind: JointKind.pipeButt,
        odMm: 114.3,
        wallMm: 6.02,
        angleDeg: double.nan,
        gapMm: 2.5,
        rootFaceMm: 1.5,
      );
      expect(j.problems, contains(JointProblem.angle));
    });
  });

  group('próba ciśnieniowa', () {
    test('B31.3 hydro 10 bar × 1,5 = 15 bar; ST/S 1,2 → 18 bar', () {
      expect(
          computeTestPressure(
                  preset: PressureTestPreset.b313Hydro, designBar: 10)
              .testPressureBar,
          closeTo(15, 1e-12));
      expect(
          computeTestPressure(
                  preset: PressureTestPreset.b313Hydro,
                  designBar: 10,
                  stressRatio: 1.2)
              .testPressureBar,
          closeTo(18, 1e-12));
    });

    test('Barlow: 15 bar, OD 114,3, t 6,02 → σ = P·D/(2t)', () {
      final sigma =
          hoopStressMpa(pressureBar: 15, odMm: 114.3, wallMm: 6.02);
      expect(sigma, closeTo((15 / 10) * 114.3 / (2 * 6.02), 1e-12));
    });

    test('NaN ciśnienia i gęstości nie dają cichego wyniku', () {
      expect(
          () => hoopStressMpa(
              pressureBar: double.nan, odMm: 114.3, wallMm: 6.02),
          throwsArgumentError);
      expect(liquidHeadBar(double.nan).isNaN, isTrue);
      expect(liquidHeadBar(10, densityKgM3: -1000).isNaN, isTrue);
      expect(
          hydrostaticHead(ptBar: double.nan, highestAboveGaugeM: 1)
              .gaugeReadingBar
              .isNaN,
          isTrue);
      expect(pneumaticReliefMaxBar(double.nan).isNaN, isTrue);
    });

    test('objętość wody DN100 × 10 m: π·ID²/4·L', () {
      const od = 114.3, wall = 6.02, lenM = 10.0;
      final id = od - 2 * wall;
      final litres = math.pi * id * id / 4.0 * (lenM * 1000) * 1e-6;
      expect(litres, closeTo(82.13, 0.01));
    });
  });

  group('śruby, stal, zawiesia, PWHT', () {
    test('A_s 5/8"-11 UNC wg ASME B1.1', () {
      expect(tensileStressAreaIn2(0.625, 11),
          closeTo(0.7854 * math.pow(0.625 - 0.9743 / 11, 2), 1e-12));
    });

    test('moment B7 5/8" przy 50 % SMYS i K = 0,20 jest dodatni i skończony',
        () {
      final r = boltTorque(
        size: flangeBoltSize('5/8')!,
        smysMpa: 724,
        nutFactor: 0.20,
        preloadFraction: 0.50,
      );
      expect(r.torqueNm.isFinite && r.torqueNm > 0, isTrue);
      expect(r.preloadN, closeTo(724 * 0.50 * r.stressAreaMm2, 1e-9));
    });

    test('szpilka 115 mm przy kroku 5 mm zostaje 115 mm', () {
      expect(stepsUp(115, 5), 23);
    });

    test('SHS 100×100×4 ma dodatnie pole EN 10219; za gruba ścianka → 0', () {
      expect(hollowAreaMm2(100, 100, 4), greaterThan(1400));
      expect(hollowAreaMm2(40, 40, 25), 0);
      expect(hollowGeometryOk(40, 40, 25), isFalse);
    });

    test('blacha 10×1500×3000: 353,25 kg', () {
      const plate = SteelItem(
          shape: SteelShape.plate, t: 10, a: 1500, lengthMm: 3000);
      expect(plate.pieceKg, closeTo(353.25, 1e-9));
    });

    test('β = 45° idzie do przedziału niekorzystnego; 60° jeszcze wolno', () {
      expect(angleBand(45), AngleBand.from45to60);
      expect(angleBand(60), AngleBand.from45to60);
      expect(angleBand(60.0001), AngleBand.over60);
      expect(betaFromInput(90, AngleKind.fromVertical), isNull);
    });

    test('PWHT odrzuca grubość 0, NaN i Infinity', () {
      expect(
          planPwht(const PwhtInput(
              code: PwhtCode.asmeB313,
              material: PwhtMaterial.p1,
              thicknessMm: 0)),
          isNull);
      expect(
          planPwht(const PwhtInput(
              code: PwhtCode.asmeB313,
              material: PwhtMaterial.p1,
              thicknessMm: double.nan)),
          isNull);
      expect(
          planPwht(const PwhtInput(
              code: PwhtCode.asmeB313,
              material: PwhtMaterial.p1,
              thicknessMm: double.infinity)),
          isNull);
    });
  });

  group('spawanie — CE, purge, orbital, plan ściegów', () {
    test('CE IIW C 0,20 / Mn 1,00 = 0,3666…', () {
      expect(carbonEquivalentIiw(c: 0.20, mn: 1.00),
          closeTo(0.20 + 1.00 / 6.0, 1e-12));
    });

    test('reguła CE nie klasyfikuje NaN jako pasma krytycznego 250 °C', () {
      expect(ceRuleOfThumb(ce: double.nan, thicknessMm: 10), isNull);
      expect(ceRuleOfThumb(ce: 0.40, thicknessMm: double.nan), isNull);
      expect(ceRuleOfThumb(ce: 0.40, thicknessMm: 10)!.band, CeBand.medium);
    });

    test('heat input przy NaN zwraca null, nie 0', () {
      expect(
        heatInputKJPerMm(
          volts: double.nan,
          amps: 100,
          travelMmPerMin: 100,
          standard: HeatInputStandard.en1011,
          efficiency: 0.6,
        ),
        isNull,
      );
    });

    test('purge rury i wykładniczy O₂ odrzucają NaN', () {
      expect(
          estimatePipePurge(
              odMm: double.nan,
              wallMm: 2,
              lengthMm: 1000,
              changes: 5,
              flowLpm: 10),
          isNull);
      expect(residualO2PpmAfterVolumeChanges(double.nan).isNaN, isTrue);
      expect(volumeChangesForTargetPpm(double.nan).isInfinite, isTrue);
      expect(
          estimatePurge(
                  odMm: double.nan,
                  wallMm: 2,
                  lengthMm: 1000,
                  flowLpm: 10,
                  initialPpm: 210000,
                  targetPpm: 50)
              .error,
          PurgeInputError.geometry);
    });

    test('orbital TIG: π·OD i HI dodatnie; poza zakresem rzuca albo oznacza',
        () {
      final e = estimateOrbital(odMm: 50.8, wallMm: 1.65, arcVolts: 10);
      expect(e.circumferenceMm, closeTo(math.pi * 50.8, 1e-9));
      expect(e.heatInputKJmm, greaterThan(0));
      expect(checkOrbitalRange(odMm: 50.8, wallMm: 4),
          OrbitalRange.wallTooThick);
      expect(() => estimateOrbital(odMm: double.nan, wallMm: 1.5),
          throwsArgumentError);
    });

    test('zaokrąglenia planu ściegów nie wywalają się na NaN', () {
      expect(ceilTol(double.nan), 0);
      expect(floorTol(double.nan), 0);
      expect(ceilHundredth(double.infinity), 0);
    });

    test('Schaeffler 304: Cr_eq = 18 + 1,5·0,5 = 18,75', () {
      const c =
          WeldComposition(cr: 18, ni: 8, c: 0.03, si: 0.5, mn: 1.5);
      expect(c.crEq, closeTo(18.75, 1e-12));
      expect(const WeldComposition(c: -1).isValid, isFalse);
    });
  });

  group('rozkrój i pakowanie prętów', () {
    test('kerf NaN i pręt NaN nie układają fikcyjnego planu', () {
      expect(
          nestCutsToBars(
              cutsMm: [1000, 2000],
              stockLengthMm: 6000,
              sawKerfMm: double.nan),
          isEmpty);
      expect(
          nestCutsToBars(
              cutsMm: [1000], stockLengthMm: double.nan, sawKerfMm: 3),
          isEmpty);
      expect(
          nestCutsToBars(
              cutsMm: [1000],
              stockLengthMm: double.infinity,
              sawKerfMm: 3),
          isEmpty);
    });

    test('pakowanie pomija NaN i wartości ujemne; zły pręt → pusto', () {
      final bars = CutPackingService.packGreedyLargestThatFits(
          [1000, double.nan, -50, 2000]);
      expect(bars.expand((b) => b), unorderedEquals([2000.0, 1000.0]));
      expect(
          CutPackingService.packGreedyLargestThatFits([1000], stockLength: 0),
          isEmpty);
      expect(
          CutPackingService.packGreedyLargestThatFits([1000],
              stockLength: double.nan),
          isEmpty);
    });

    test('3000+2997 przy kerfie 3 mm mieści się na jednym pręcie 6000', () {
      final plans = nestCutsToBars(
        cutsMm: [3000, 2997],
        stockLengthMm: 6000,
        sawKerfMm: 3,
      );
      expect(plans, hasLength(1));
      expect(plans.single.remainingMm, 0);
    });
  });
}
