// Przykłady liczone ręcznie:
//  • rura 60,3 × 2,0 mm, L = 1000 mm:
//      ID = 56,3 mm
//      V = π · 56,3² · 1000 / 4e6 = 2,489448… L
//  • cel 50 ppm, C₀ = 210 000:
//      N_ppm = ln(210000/50) = 8,34284…
//      N_zalecane = max(5; N_ppm) = 8,34284…
//      gaz = 2,489448 · 8,34284 ≈ 20,769 L
//      czas przy 15 L/min = 20,769 / 15 · 60 ≈ 83,08 s
//  • 2 kolana 90° LR: R = 1,5 · 60,3 = 90,45 mm, łuk = π/2 · 90,45
//  • TIG 12 V · 100 A · 100 mm/min · k 0,6 = 0,432 kJ/mm
//  • MIG 24 · 180 · 60 / (1000 · 300) · 0,8 = 0,6912 kJ/mm
//  • MMA 22 · 110 · 60 / (1000 · 200) · 0,8 = 0,5808 kJ/mm
//  • SAW 32 · 500 · 60 / (1000 · 600) · 1,0 = 1,6 kJ/mm

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/domain/welding/heat_input.dart';
import 'package:cut_list_app/domain/welding/tig_weld_calc.dart';
import 'package:cut_list_app/domain/welder_pipes/purge_estimate.dart';

void main() {
  const od = 60.3;
  const wall = 2.0;
  const len = 1000.0;
  final id = od - 2 * wall;
  final volume = math.pi * id * id * len / 4e6;
  final n50 = math.log(kPurgeAirO2Ppm / 50);

  test('objętość rury 60,3 × 2,0 × 1000 mm', () {
    expect(volume, closeTo(2.48947, 1e-5));
    final r = computeTigPurge(const TigPurgeInput(
      odMm: od,
      wallMm: wall,
      lengthMm: len,
      flowLpm: 15,
      targetPpm: 50,
    )).result!;
    expect(r.idMm, closeTo(56.3, 1e-12));
    expect(r.pipeVolumeL, closeTo(volume, 1e-12));
    expect(r.totalVolumeL, closeTo(volume, 1e-12));
  });

  test('N, czas i argon dla celu 50 ppm przy 15 L/min', () {
    expect(n50, closeTo(8.34284, 1e-5));
    expect(recommendedPurgeVolumeChanges(50), closeTo(n50, 1e-12));
    final r = computeTigPurge(const TigPurgeInput(
      odMm: od,
      wallMm: wall,
      lengthMm: len,
      flowLpm: 15,
      targetPpm: 50,
    )).result!;
    expect(r.recommendedChanges, closeTo(n50, 1e-12));
    expect(r.gasL, closeTo(volume * n50, 1e-9));
    expect(r.timeSec, closeTo(volume * n50 / 15 * 60, 1e-9));
    expect(r.timeSec, closeTo(83.08, 0.02));
    expect(r.estimatedResidualPpm, closeTo(50, 1e-6));
  });

  test('cel 5000 ppm i tak bierze minimum 5 wymian HFT', () {
    expect(volumeChangesForTargetPpm(5000), lessThan(5));
    expect(recommendedPurgeVolumeChanges(5000), 5);
  });

  test('dwa kolana 90° LR doliczają objętość łuku', () {
    final arc = kLrElbowRadiusFactor * od * math.pi / 2;
    final elbow = math.pi * id * id * arc / 4e6;
    final r = computeTigPurge(const TigPurgeInput(
      odMm: od,
      wallMm: wall,
      lengthMm: len,
      flowLpm: 15,
      elbows90: 2,
      targetPpm: 50,
    )).result!;
    expect(r.fittingsVolumeL, closeTo(2 * elbow, 1e-12));
    expect(r.totalVolumeL, closeTo(volume + 2 * elbow, 1e-12));
  });

  test('pomiar O₂ jest kryterium kontrolnym', () {
    final ok = computeTigPurge(const TigPurgeInput(
      odMm: od,
      wallMm: wall,
      lengthMm: len,
      flowLpm: 15,
      targetPpm: 50,
      measuredPpm: 40,
    )).result!;
    expect(ok.oxygenOk, isTrue);
    final high = computeTigPurge(const TigPurgeInput(
      odMm: od,
      wallMm: wall,
      lengthMm: len,
      flowLpm: 15,
      targetPpm: 50,
      measuredPpm: 80,
    )).result!;
    expect(high.oxygenOk, isFalse);
  });

  test('NaN, zero i OD ≤ 2t nie dają wyniku przedmuchu', () {
    for (final bad in [
      const TigPurgeInput(
          odMm: 0, wallMm: 2, lengthMm: 1000, flowLpm: 15, targetPpm: 50),
      const TigPurgeInput(
          odMm: 60.3,
          wallMm: 2,
          lengthMm: 1000,
          flowLpm: 0,
          targetPpm: 50),
      TigPurgeInput(
          odMm: double.nan,
          wallMm: 2,
          lengthMm: 1000,
          flowLpm: 15,
          targetPpm: 50),
      TigPurgeInput(
          odMm: 60.3,
          wallMm: 2,
          lengthMm: double.infinity,
          flowLpm: 15,
          targetPpm: 50),
      const TigPurgeInput(
          odMm: 4, wallMm: 2, lengthMm: 1000, flowLpm: 15, targetPpm: 50),
    ]) {
      expect(computeTigPurge(bad).result, isNull, reason: '$bad');
    }
  });

  test('HI EN 1011-1: TIG 0,432; MIG 0,691; MMA 0,581; SAW 1,6', () {
    HeatInputGuideResult hi(WeldingProcess p, double u, double i, double v) =>
        computeHeatInputGuide(HeatInputGuideInput(
          volts: u,
          amps: i,
          travelMmPerMin: v,
          process: p,
        )).result!;

    expect(hi(WeldingProcess.gtaw, 12, 100, 100).heatInputKjMm,
        closeTo(0.432, 1e-12));
    expect(hi(WeldingProcess.gmaw, 24, 180, 300).heatInputKjMm,
        closeTo(0.6912, 1e-12));
    expect(hi(WeldingProcess.smaw, 22, 110, 200).heatInputKjMm,
        closeTo(0.5808, 1e-12));
    expect(hi(WeldingProcess.saw, 32, 500, 600).heatInputKjMm,
        closeTo(1.6, 1e-12));
    expect(WeldingProcess.gtaw.thermalEfficiency, 0.6);
    expect(WeldingProcess.gmaw.thermalEfficiency, 0.8);
    expect(WeldingProcess.smaw.thermalEfficiency, 0.8);
    expect(WeldingProcess.saw.thermalEfficiency, 1.0);
  });

  test('HI: zakres WPS i ostrzeżenie austenityczne', () {
    final inside = computeHeatInputGuide(const HeatInputGuideInput(
      volts: 12,
      amps: 100,
      travelMmPerMin: 100,
      process: WeldingProcess.gtaw,
      wpsMinKjMm: 0.3,
      wpsMaxKjMm: 1.2,
    )).result!;
    expect(inside.wpsVerdict, WpsRangeVerdict.inRange);

    final above = computeHeatInputGuide(const HeatInputGuideInput(
      volts: 12,
      amps: 180,
      travelMmPerMin: 50,
      process: WeldingProcess.gtaw,
      austeniticStainless: true,
    )).result!;
    // 12·180·60/(1000·50)·0,6 = 1,5552 > 1,5
    expect(above.heatInputKjMm, closeTo(1.5552, 1e-12));
    expect(above.austeniticWarning, isTrue);

    expect(
        computeHeatInputGuide(HeatInputGuideInput(
          volts: double.nan,
          amps: 100,
          travelMmPerMin: 100,
          process: WeldingProcess.gtaw,
        )).result,
        isNull);
    expect(
        computeHeatInputGuide(const HeatInputGuideInput(
          volts: 12,
          amps: 100,
          travelMmPerMin: 0,
          process: WeldingProcess.gtaw,
        )).result,
        isNull);
  });

  test('preheat: austenit 10/150, P-No 1 t=20 → 10 °C, t=30 bez C → 95 °C, P91 200/300',
      () {
    final ss = computePreheatGuide(
        group: PreheatMaterialGroup.austenitic, thicknessMm: 3)!;
    expect(ss.minPreheatC, 10);
    expect(ss.maxInterpassC, 150);

    final thin = computePreheatGuide(
        group: PreheatMaterialGroup.carbon, thicknessMm: 20)!;
    expect(thin.minPreheatC, 10);

    final thick = computePreheatGuide(
        group: PreheatMaterialGroup.carbon, thicknessMm: 30)!;
    expect(thick.minPreheatC, 95);

    final thickLowC = computePreheatGuide(
        group: PreheatMaterialGroup.carbon, thicknessMm: 30, carbonPct: 0.18)!;
    expect(thickLowC.minPreheatC, 10);

    final p91 = computePreheatGuide(
        group: PreheatMaterialGroup.p91, thicknessMm: 15)!;
    expect(p91.minPreheatC, 200);
    expect(p91.minInterpassC, 200);
    expect(p91.maxInterpassC, 300);

    expect(
        computePreheatGuide(
            group: PreheatMaterialGroup.carbon, thicknessMm: 0),
        isNull);
    expect(
        computePreheatGuide(
            group: PreheatMaterialGroup.carbon, thicknessMm: double.nan),
        isNull);
  });
}
