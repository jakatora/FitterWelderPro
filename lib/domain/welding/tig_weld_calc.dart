// Kalkulator warsztatowy: przedmuch TIG, energia liniowa i preheat/interpass.
// Czyste funkcje, bez Fluttera. Wyniki są orientacyjne — wiąże WPS.
//
// Przedmuch:
//   V = π/4 · ID² · L, ID = OD − 2·t
//   kolano 90° LR: długość osi ≈ (π/2) · 1,5 · OD
//   kolano 45° LR: połowa kolana 90°
//   zawór: długość zastępcza 4 · OD (przybliżenie warsztatowe)
//   N = max(5; ln(C₀ / C_cel)), C₀ = 210 000 ppm (powietrze)
//   czas = N · V / Q, zużycie = N · V
//   HFT WP-269: ok. 5 wymian i 15–20 L/min na przedmuch.
//
// Energia liniowa — EN 1011-1 (z k): lib/domain/welding/heat_input.dart.
// Preheat — ASME B31.3 ≥ 2014 Tab. 330.1.1 (preheat.dart) + typowe max
// międzyściegowe; EN 1011-2 / EN 1011-3 jako kontekst, nie zamiennik WPS.

import 'dart:math' as math;

import '../welder_pipes/purge_estimate.dart';
import 'heat_input.dart';
import 'preheat.dart';

bool _finite(double x) => x.isFinite;
bool _positive(double x) => x.isFinite && x > 0;
bool _nonNeg(double x) => x.isFinite && x >= 0;

/// Promień kolana LR jako wielokrotność OD (przybliżenie; norma wiąże NPS).
const double kLrElbowRadiusFactor = 1.5;

/// Długość zastępcza zaworu w średnicach zewnętrznych — heurystyka objętości.
const double kValveEquivalentOd = 4.0;

/// Minimalna liczba wymian objętości z praktyki HFT WP-269.
const double kMinRecommendedVolumeChanges = 5.0;

/// Typowy max energii liniowej dla stali austenitycznej, gdy WPS milczy.
/// Orientacja warsztatowa / EN 1011-3 — nie limit normy.
const double kAusteniticTypicalHiMaxKjMm = 1.5;

enum TigPurgeProblem {
  geometry,
  flow,
  fittings,
  extraVolume,
  targetPpm,
  volumeChanges,
  measuredPpm,
  outOfRange,
}

class TigPurgeInput {
  const TigPurgeInput({
    required this.odMm,
    required this.wallMm,
    required this.lengthMm,
    required this.flowLpm,
    this.elbows90 = 0,
    this.elbows45 = 0,
    this.valves = 0,
    this.extraVolumeL = 0,
    this.targetPpm = 50,
    this.volumeChanges,
    this.measuredPpm,
  });

  final double odMm;
  final double wallMm;
  final double lengthMm;
  final double flowLpm;
  final int elbows90;
  final int elbows45;
  final int valves;
  final double extraVolumeL;
  final double targetPpm;

  /// Nadpisanie N; `null` = zalecane N z celu ppm.
  final double? volumeChanges;
  final double? measuredPpm;
}

class TigPurgeResult {
  const TigPurgeResult({
    required this.idMm,
    required this.pipeVolumeL,
    required this.fittingsVolumeL,
    required this.totalVolumeL,
    required this.recommendedChanges,
    required this.usedChanges,
    required this.timeSec,
    required this.gasL,
    required this.estimatedResidualPpm,
    required this.targetPpm,
    required this.measuredPpm,
    required this.oxygenOk,
  });

  final double idMm;
  final double pipeVolumeL;
  final double fittingsVolumeL;
  final double totalVolumeL;
  final double recommendedChanges;
  final double usedChanges;
  final double timeSec;
  final double gasL;
  final double estimatedResidualPpm;
  final double targetPpm;
  final double? measuredPpm;

  /// `null` — brak pomiaru; `true` — pomiar ≤ cel; `false` — powyżej celu.
  final bool? oxygenOk;
}

class TigPurgeOutcome {
  const TigPurgeOutcome.ok(this.result) : problems = const [];
  const TigPurgeOutcome.invalid(this.problems) : result = null;

  final TigPurgeResult? result;
  final List<TigPurgeProblem> problems;
}

double _pipeVolumeL(double idMm, double lengthMm) =>
    math.pi * idMm * idMm * lengthMm / 4e6;

double _elbowCenterlineMm(double odMm, double angleDeg) =>
    kLrElbowRadiusFactor * odMm * angleDeg * math.pi / 180.0;

/// Zalecane N: większe z 5 wymian (HFT) i N = ln(C₀ / cel).
double recommendedPurgeVolumeChanges(double targetPpm,
    {double c0Ppm = kPurgeAirO2Ppm}) {
  final fromTarget = volumeChangesForTargetPpm(targetPpm, c0Ppm: c0Ppm);
  if (!fromTarget.isFinite) return double.nan;
  return math.max(kMinRecommendedVolumeChanges, fromTarget);
}

TigPurgeOutcome computeTigPurge(TigPurgeInput input) {
  final problems = <TigPurgeProblem>[];
  if (!_positive(input.odMm) ||
      !_positive(input.wallMm) ||
      !_positive(input.lengthMm) ||
      input.odMm <= 2 * input.wallMm) {
    problems.add(TigPurgeProblem.geometry);
  }
  if (!_positive(input.flowLpm)) problems.add(TigPurgeProblem.flow);
  if (input.elbows90 < 0 ||
      input.elbows45 < 0 ||
      input.valves < 0 ||
      input.elbows90 > 40 ||
      input.elbows45 > 40 ||
      input.valves > 40) {
    problems.add(TigPurgeProblem.fittings);
  }
  if (!_nonNeg(input.extraVolumeL) || input.extraVolumeL > 1e6) {
    problems.add(TigPurgeProblem.extraVolume);
  }
  if (!_positive(input.targetPpm) || input.targetPpm >= kPurgeAirO2Ppm) {
    problems.add(TigPurgeProblem.targetPpm);
  }
  if (input.volumeChanges != null && !_positive(input.volumeChanges!)) {
    problems.add(TigPurgeProblem.volumeChanges);
  }
  if (input.measuredPpm != null &&
      (!_nonNeg(input.measuredPpm!) || input.measuredPpm! > 1e6)) {
    problems.add(TigPurgeProblem.measuredPpm);
  }
  if (problems.isNotEmpty) return TigPurgeOutcome.invalid(problems);

  final idMm = input.odMm - 2 * input.wallMm;
  final pipeVolumeL = _pipeVolumeL(idMm, input.lengthMm);
  final elbow90L =
      input.elbows90 * _pipeVolumeL(idMm, _elbowCenterlineMm(input.odMm, 90));
  final elbow45L =
      input.elbows45 * _pipeVolumeL(idMm, _elbowCenterlineMm(input.odMm, 45));
  final valveL =
      input.valves * _pipeVolumeL(idMm, kValveEquivalentOd * input.odMm);
  final fittingsVolumeL = elbow90L + elbow45L + valveL + input.extraVolumeL;
  final totalVolumeL = pipeVolumeL + fittingsVolumeL;
  final recommended = recommendedPurgeVolumeChanges(input.targetPpm);
  final used = input.volumeChanges ?? recommended;
  final gasL = totalVolumeL * used;
  final timeSec = gasL / input.flowLpm * 60.0;
  final residual = residualO2PpmAfterVolumeChanges(used);
  if (!_positive(pipeVolumeL) ||
      !_nonNeg(fittingsVolumeL) ||
      !_positive(totalVolumeL) ||
      !_positive(recommended) ||
      !_positive(used) ||
      !_positive(gasL) ||
      !_positive(timeSec) ||
      !_finite(residual)) {
    return const TigPurgeOutcome.invalid([TigPurgeProblem.outOfRange]);
  }
  final measured = input.measuredPpm;
  return TigPurgeOutcome.ok(TigPurgeResult(
    idMm: idMm,
    pipeVolumeL: pipeVolumeL,
    fittingsVolumeL: fittingsVolumeL,
    totalVolumeL: totalVolumeL,
    recommendedChanges: recommended,
    usedChanges: used,
    timeSec: timeSec,
    gasL: gasL,
    estimatedResidualPpm: residual,
    targetPpm: input.targetPpm,
    measuredPpm: measured,
    oxygenOk: measured == null ? null : measured <= input.targetPpm,
  ));
}

enum HeatInputGuideProblem {
  voltage,
  current,
  travel,
  efficiency,
  wpsRange,
  uncomputable,
}

class HeatInputGuideInput {
  const HeatInputGuideInput({
    required this.volts,
    required this.amps,
    required this.travelMmPerMin,
    required this.process,
    this.efficiencyOverride,
    this.wpsMinKjMm,
    this.wpsMaxKjMm,
    this.austeniticStainless = false,
  });

  final double volts;
  final double amps;
  final double travelMmPerMin;
  final WeldingProcess process;
  final double? efficiencyOverride;
  final double? wpsMinKjMm;
  final double? wpsMaxKjMm;
  final bool austeniticStainless;
}

class HeatInputGuideResult {
  const HeatInputGuideResult({
    required this.heatInputKjMm,
    required this.arcEnergyKjMm,
    required this.efficiency,
    required this.process,
    required this.wpsVerdict,
    required this.typicalWindowWarning,
    required this.austeniticWarning,
  });

  final double heatInputKjMm;
  final double arcEnergyKjMm;
  final double efficiency;
  final WeldingProcess process;
  final WpsRangeVerdict wpsVerdict;
  final bool typicalWindowWarning;
  final bool austeniticWarning;
}

class HeatInputGuideOutcome {
  const HeatInputGuideOutcome.ok(this.result) : problems = const [];
  const HeatInputGuideOutcome.invalid(this.problems) : result = null;

  final HeatInputGuideResult? result;
  final List<HeatInputGuideProblem> problems;
}

/// Typowe okno parametrów procesu — ostrzeżenie, nie blokada wyniku.
({double uMin, double uMax, double iMin, double iMax, double vMin, double vMax})
    typicalProcessWindow(WeldingProcess process) => switch (process) {
          WeldingProcess.gtaw => (
              uMin: 8,
              uMax: 18,
              iMin: 10,
              iMax: 350,
              vMin: 40,
              vMax: 250
            ),
          WeldingProcess.gmaw || WeldingProcess.fcawG || WeldingProcess.fcawS => (
              uMin: 15,
              uMax: 38,
              iMin: 60,
              iMax: 450,
              vMin: 150,
              vMax: 800
            ),
          WeldingProcess.smaw => (
              uMin: 18,
              uMax: 32,
              iMin: 40,
              iMax: 300,
              vMin: 80,
              vMax: 350
            ),
          WeldingProcess.saw => (
              uMin: 24,
              uMax: 45,
              iMin: 250,
              iMax: 1200,
              vMin: 250,
              vMax: 1200
            ),
        };

HeatInputGuideOutcome computeHeatInputGuide(HeatInputGuideInput input) {
  final problems = <HeatInputGuideProblem>[];
  if (!_positive(input.volts) || input.volts > 80) {
    problems.add(HeatInputGuideProblem.voltage);
  }
  if (!_positive(input.amps) || input.amps > 2000) {
    problems.add(HeatInputGuideProblem.current);
  }
  if (!_positive(input.travelMmPerMin) || input.travelMmPerMin > 5000) {
    problems.add(HeatInputGuideProblem.travel);
  }
  final eta = input.efficiencyOverride ?? input.process.thermalEfficiency;
  if (!_positive(eta) || eta > 1) {
    problems.add(HeatInputGuideProblem.efficiency);
  }
  if (problems.isNotEmpty) return HeatInputGuideOutcome.invalid(problems);

  final arc = arcEnergyKJPerMm(
    volts: input.volts,
    amps: input.amps,
    travelMmPerMin: input.travelMmPerMin,
  );
  final hi = heatInputKJPerMm(
    volts: input.volts,
    amps: input.amps,
    travelMmPerMin: input.travelMmPerMin,
    standard: HeatInputStandard.en1011,
    efficiency: eta,
  );
  if (arc == null || hi == null) {
    return const HeatInputGuideOutcome.invalid(
        [HeatInputGuideProblem.uncomputable]);
  }

  final verdict = checkWpsRange(hi, min: input.wpsMinKjMm, max: input.wpsMaxKjMm);
  if (verdict == WpsRangeVerdict.invalidRange) {
    return const HeatInputGuideOutcome.invalid(
        [HeatInputGuideProblem.wpsRange]);
  }

  final w = typicalProcessWindow(input.process);
  final outside = input.volts < w.uMin ||
      input.volts > w.uMax ||
      input.amps < w.iMin ||
      input.amps > w.iMax ||
      input.travelMmPerMin < w.vMin ||
      input.travelMmPerMin > w.vMax;
  final austenitic = input.austeniticStainless &&
      input.wpsMaxKjMm == null &&
      hi > kAusteniticTypicalHiMaxKjMm;

  return HeatInputGuideOutcome.ok(HeatInputGuideResult(
    heatInputKjMm: hi,
    arcEnergyKjMm: arc,
    efficiency: eta,
    process: input.process,
    wpsVerdict: verdict,
    typicalWindowWarning: outside,
    austeniticWarning: austenitic,
  ));
}

enum PreheatMaterialGroup {
  carbon,
  lowAlloy,
  crMo125,
  crMo225,
  highCrMo,
  martensitic,
  austenitic,
  duplex,
  p91,
  aluminium,
  nickel,
}

extension PreheatMaterialGroupX on PreheatMaterialGroup {
  String? get pNo => switch (this) {
        PreheatMaterialGroup.carbon => '1',
        PreheatMaterialGroup.lowAlloy => '3',
        PreheatMaterialGroup.crMo125 => '4',
        PreheatMaterialGroup.crMo225 => '5A',
        PreheatMaterialGroup.highCrMo => '5B',
        PreheatMaterialGroup.martensitic => '6',
        PreheatMaterialGroup.austenitic => '8',
        PreheatMaterialGroup.duplex => null,
        PreheatMaterialGroup.p91 => '15E',
        PreheatMaterialGroup.aluminium => null,
        PreheatMaterialGroup.nickel => null,
      };
}

class PreheatGuideResult {
  const PreheatGuideResult({
    required this.group,
    required this.thicknessMm,
    required this.minPreheatC,
    required this.minInterpassC,
    required this.maxInterpassC,
    required this.sourcePl,
    required this.sourceEn,
  });

  final PreheatMaterialGroup group;
  final double thicknessMm;
  final int minPreheatC;
  final int? minInterpassC;
  final int maxInterpassC;
  final String sourcePl;
  final String sourceEn;
}

PreheatGuideResult? computePreheatGuide({
  required PreheatMaterialGroup group,
  required double thicknessMm,
  double? carbonPct,
  double? chromiumPct,
  double? smtsMpa,
}) {
  if (!_positive(thicknessMm) || thicknessMm > 200) return null;

  int maxInterpass;
  int? minInterpass;
  String sourcePl;
  String sourceEn;
  int? minPreheat;

  switch (group) {
    case PreheatMaterialGroup.carbon:
      minPreheat = b313CurrentMinPreheatC(
        pNo: '1',
        thicknessMm: thicknessMm,
        carbonPct: carbonPct,
        smtsMpa: smtsMpa,
      );
      maxInterpass = 250;
      sourcePl =
          'ASME B31.3 ≥ 2014 Tab. 330.1.1 (P-No 1); max międzyściegowa 250 °C — typowa, nie z tabeli kodu.';
      sourceEn =
          'ASME B31.3 ≥ 2014 Tab. 330.1.1 (P-No 1); 250 °C max interpass is typical, not a code table value.';
    case PreheatMaterialGroup.lowAlloy:
      minPreheat = b313CurrentMinPreheatC(
        pNo: '3',
        thicknessMm: thicknessMm,
        carbonPct: carbonPct,
        smtsMpa: smtsMpa,
      );
      maxInterpass = 250;
      sourcePl =
          'ASME B31.3 ≥ 2014 Tab. 330.1.1 (P-No 3); max międzyściegowa 250 °C — typowa.';
      sourceEn =
          'ASME B31.3 ≥ 2014 Tab. 330.1.1 (P-No 3); 250 °C max interpass is typical.';
    case PreheatMaterialGroup.crMo125:
      minPreheat = b313CurrentMinPreheatC(
          pNo: '4', thicknessMm: thicknessMm, smtsMpa: smtsMpa);
      minInterpass = minPreheat;
      maxInterpass = 300;
      sourcePl =
          'ASME B31.3 ≥ 2014 (P-No 4) 120 °C; trzymaj międzyściegową nie poniżej preheat. Max 300 °C — typowe.';
      sourceEn =
          'ASME B31.3 ≥ 2014 (P-No 4) 120 °C; keep interpass at or above preheat. 300 °C max is typical.';
    case PreheatMaterialGroup.crMo225:
      minPreheat = b313CurrentMinPreheatC(
          pNo: '5A', thicknessMm: thicknessMm, smtsMpa: smtsMpa);
      minInterpass = minPreheat;
      maxInterpass = 315;
      sourcePl =
          'ASME B31.3 ≥ 2014 (P-No 5A); max międzyściegowa 315 °C — typowa dla 2,25Cr-1Mo.';
      sourceEn =
          'ASME B31.3 ≥ 2014 (P-No 5A); 315 °C max interpass is typical for 2.25Cr-1Mo.';
    case PreheatMaterialGroup.highCrMo:
      minPreheat = b313CurrentMinPreheatC(
        pNo: '5B',
        thicknessMm: thicknessMm,
        smtsMpa: smtsMpa,
        chromiumPct: chromiumPct,
      );
      minInterpass = minPreheat;
      maxInterpass = 315;
      sourcePl =
          'ASME B31.3 ≥ 2014 (P-No 5B); max międzyściegowa 315 °C — typowa.';
      sourceEn =
          'ASME B31.3 ≥ 2014 (P-No 5B); 315 °C max interpass is typical.';
    case PreheatMaterialGroup.martensitic:
      minPreheat = b313CurrentMinPreheatC(
          pNo: '6', thicknessMm: thicknessMm, smtsMpa: smtsMpa);
      minInterpass = minPreheat;
      maxInterpass = 315;
      sourcePl =
          'ASME B31.3 ≥ 2014 (P-No 6) 200 °C; max międzyściegowa 315 °C — typowa.';
      sourceEn =
          'ASME B31.3 ≥ 2014 (P-No 6) 200 °C; 315 °C max interpass is typical.';
    case PreheatMaterialGroup.austenitic:
      minPreheat = 10;
      maxInterpass = 150;
      sourcePl =
          'ASME B31.3: P-No 8 zwykle 10 °C. Max międzyściegowa 150 °C — typowa praktyka EN 1011-3, nie uniwersalny limit.';
      sourceEn =
          'ASME B31.3: P-No 8 usually 10 °C. 150 °C max interpass is typical EN 1011-3 practice, not a universal limit.';
    case PreheatMaterialGroup.duplex:
      minPreheat = 10;
      maxInterpass = 150;
      sourcePl =
          'Duplex: zwykle bez podgrzewania (10 °C). Max międzyściegowa 150 °C; superduplex często 100 °C — sprawdź WPS.';
      sourceEn =
          'Duplex: usually no preheat (10 °C). 150 °C max interpass; superduplex often 100 °C — check the WPS.';
    case PreheatMaterialGroup.p91:
      minPreheat = b313CurrentMinPreheatC(
          pNo: '15E', thicknessMm: thicknessMm, smtsMpa: smtsMpa);
      minInterpass = 200;
      maxInterpass = 300;
      sourcePl =
          'ASME B31.3 ≥ 2014 (P-No 15E) 200 °C. Międzyściegowa typowo 200–300 °C; PWHT wg WPS.';
      sourceEn =
          'ASME B31.3 ≥ 2014 (P-No 15E) 200 °C. Interpass typically 200–300 °C; PWHT per WPS.';
    case PreheatMaterialGroup.aluminium:
      minPreheat = thicknessMm >= 20 ? 50 : 10;
      maxInterpass = 120;
      sourcePl =
          'Aluminium: zwykle bez podgrzewania; grube złącza czasem ~50 °C. Max międzyściegowa 120 °C — typowa.';
      sourceEn =
          'Aluminium: usually no preheat; thick joints sometimes ~50 °C. 120 °C max interpass is typical.';
    case PreheatMaterialGroup.nickel:
      minPreheat = 10;
      maxInterpass = 150;
      sourcePl =
          'Stopy niklu: zwykle 10 °C. Max międzyściegowa 150 °C — typowa; wiąże WPS / karta producenta.';
      sourceEn =
          'Nickel alloys: usually 10 °C. 150 °C max interpass is typical; the WPS / producer data sheet is binding.';
  }

  if (minPreheat == null) return null;
  return PreheatGuideResult(
    group: group,
    thicknessMm: thicknessMm,
    minPreheatC: minPreheat,
    minInterpassC: minInterpass,
    maxInterpassC: maxInterpass,
    sourcePl: sourcePl,
    sourceEn: sourceEn,
  );
}
