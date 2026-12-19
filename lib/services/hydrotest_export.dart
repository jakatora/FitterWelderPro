/// Paper for a hydrostatic pressure test — the one-page protocol.
///
/// A pressure test is an acceptance step: ASME B31.3 § 345.2.7 asks the owner
/// to retain records of the piping tested, the test fluid, the test pressure
/// and the date. Until the register in `hydrotest_dao.dart` existed there was
/// nothing to print; now that a test is stored, it has to be able to leave the
/// phone as a document somebody can sign.
///
/// Built on the same mechanics as `weld_journal_export.dart`, deliberately:
/// the bundled Roboto face from `assets/fonts/`, print-safe ink instead of the
/// dark screen palette, a temp file written with an explicit length check and
/// handed to the OS share sheet. Two files that produce audit paper should
/// fail — and be fixed — the same way.
///
/// Split in two halves, again matching the weld journal:
///   * PURE half — file name, labels, formatting, the audit notes. No I/O,
///     no plugins, no locale globals; covered by
///     `test/services/hydrotest_export_test.dart`.
///   * PLATFORM half ([HydrotestExport]) — render, write, share. Verified by
///     reading, not by unit tests.
///
/// Protocol metadata (company, project, test package, P&ID/ISO, medium, code
/// preset, ST/S, metal temperature, gauge range and calibration due date,
/// relief-valve set pressure, protocol no. and revision) lives in
/// `HydrotestRecord.meta` — schema v19 columns, see
/// `lib/domain/pressure_test/hydrotest_protocol_meta.dart`. Tests filed
/// before v19 have none of it; [hydrotestMeta] returns `null` for them.
///
/// Nothing here converts units. Pressures are printed in bar (with MPa and psi
/// shown alongside, because a foreign inspector reads one of those), lengths
/// come out of the record in millimetres and are shown in metres only where
/// the crew measured in metres — every conversion is labelled on the page.
library;

import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'save_or_share_pdf.dart';
import '../database/hydrotest_dao.dart';
import '../domain/pressure_test/hydrotest_protocol_meta.dart';
import '../domain/pressure_test/test_pressure.dart';

// ═══════════════════════════════════════════════════════════════════════════
// PURE HALF — naming, formatting, audit notes. Keep free of I/O.
// ═══════════════════════════════════════════════════════════════════════════

/// bar → MPa. 1 MPa = 10 bar exactly.
const double kBarPerMpa = 10.0;

/// bar → psi. Same constant the calculator screen uses, kept identical so the
/// paper never disagrees with what was on the display.
const double kPsiPerBar = 14.5038;

/// Minimum hold assumed for records filed before the code preset was stored
/// (the calculator was B31.3-only then): ASME B31.3 § 345.2.2(a), 10 min.
const PressureTestPreset kHydrotestLegacyPreset = PressureTestPreset.b313Hydro;

/// Formats one measured value for the protocol, or an em dash when it was
/// never recorded.
///
/// An empty cell is the honest rendering of "not measured". Printing `0.00`
/// there would read as a measurement of zero — which, for a pressure or a
/// hold time, is the difference between an incomplete record and a failed
/// test.
String formatHydrotestValue(double? v, {int decimals = 2, String unit = ''}) {
  if (v == null || !v.isFinite) return '—';
  final n = v.toStringAsFixed(decimals);
  return unit.isEmpty ? n : '$n $unit';
}

/// Keep a small positive capacity or duration visible at workshop precision.
String formatHydrotestMagnitude(double value, {int decimals = 1}) {
  if (!value.isFinite) return '—';
  final display = value.toStringAsFixed(decimals);
  if (value > 0 && double.tryParse(display) == 0) {
    return value.toStringAsPrecision(2);
  }
  return display;
}

/// Pressure with its two conversions, e.g. `15.00 bar  (1.500 MPa · 218 psi)`.
///
/// All three go on the page because the crew works in bar, the drawing is
/// usually in MPa and the client's inspector may only have a psi gauge — and
/// an inspector who has to convert by hand is an inspector who finds a
/// discrepancy that is not there.
String formatHydrotestPressure(double? bar) {
  if (bar == null || !bar.isFinite) return '—';
  return '${bar.toStringAsFixed(2)} bar  '
      '(${(bar / kBarPerMpa).toStringAsFixed(3)} MPa · '
      '${(bar * kPsiPerBar).toStringAsFixed(0)} psi)';
}

/// Hold time as `12 min` (or `12.5 min`), or an em dash when not recorded.
///
/// Trailing `.0` is dropped: nobody writes "10.0 minutes" on a protocol, and
/// the fractional form only appears when somebody actually held for half a
/// minute more.
String formatHydrotestHold(double? minutes) {
  if (minutes == null || !minutes.isFinite) return '—';
  final whole = minutes.roundToDouble() == minutes;
  return whole ? '${minutes.toStringAsFixed(0)} min' : '$minutes min';
}

/// The line length back in metres, the unit the crew measured in. Stored in
/// millimetres like every other length in the app (see `hydrotest_dao.dart`).
String formatHydrotestLength(double? lengthMm) {
  if (lengthMm == null || !lengthMm.isFinite) return '—';
  return '${(lengthMm / 1000.0).toStringAsFixed(1)} m';
}

/// Protocol metadata stored with the record, or `null` for records filed
/// before those fields existed (schema < v19, all columns NULL).
HydrotestProtocolMeta? hydrotestMeta(HydrotestRecord r) =>
    r.meta.isEmpty ? null : r.meta;

/// Code preset the test was calculated to. Records without a stored preset
/// predate the preset picker, when the calculator was ASME B31.3 only.
PressureTestPreset hydrotestPreset(HydrotestRecord r) =>
    hydrotestMeta(r)?.preset ?? kHydrotestLegacyPreset;

/// Minimum hold in minutes for the record's code preset, or `null` when the
/// app has no verified minimum for that code (the procedure governs).
double? hydrotestMinHoldMinutes(HydrotestRecord r) =>
    hydrotestPreset(r).minHoldMinutes;

/// True when the hold reached the minimum of the record's code preset.
/// `false` when the hold was not recorded — an unknown hold cannot be claimed
/// to satisfy the code. `true` when the preset has no minimum in the app.
bool hydrotestMeetsMinimumHold(HydrotestRecord r) {
  final min = hydrotestMinHoldMinutes(r);
  if (min == null) return true;
  final h = r.holdMinutes;
  return h != null && h >= min;
}

/// Bilingual test type + code, e.g.
/// `Hydrostatyczna / Hydrostatic — ASME B31.3 §345.4.2`.
String hydrotestTestTypeLabel(PressureTestPreset p) {
  final type = p.isPneumatic
      ? 'Pneumatyczna / Pneumatic'
      : 'Hydrostatyczna / Hydrostatic';
  return '$type — ${p.reference}';
}

/// Stress ratio as entered and as applied, e.g. `ST/S = 1.20` or
/// `ST/S = 8.00 → 6.50 (limit)`; em dash when the preset uses none.
String formatHydrotestStressRatio(PressureTestPreset p, double? ratio) {
  final symbol = p.ratioSymbol;
  if (symbol == null) return '— (nie dotyczy / n/a)';
  final r = ratio ?? 1.0;
  if (!r.isFinite) return '—';
  final cap = p.ratioCap;
  if (cap != null && r > cap) {
    return '$symbol = ${r.toStringAsFixed(2)} → ${cap.toStringAsFixed(2)} '
        '(limit)';
  }
  return '$symbol = ${r.toStringAsFixed(2)}';
}

/// Bilingual warning when the hold was shorter than the code minimum, or
/// `null` when it was long enough (or was not recorded — [hydrotestMissingNote]
/// covers that case, or the preset has no minimum in the app).
///
/// This is printed on the paper, not just shown in the app: a protocol with a
/// 4-minute hold that says nothing about the code minimum invites the reader
/// to assume the app checked. It did — and it disagreed.
String? hydrotestHoldNote(HydrotestRecord r) {
  final h = r.holdMinutes;
  final preset = hydrotestPreset(r);
  final min = preset.minHoldMinutes;
  if (h == null || min == null || h >= min) return null;
  final minText = formatHydrotestHold(min);
  final ref = preset.holdClause ?? preset.reference;
  return 'UWAGA: czas wytrzymania ${formatHydrotestHold(h)} jest krótszy niż '
      'minimum $minText ($ref). / WARNING: hold time is shorter '
      'than the $minText minimum ($ref).';
}

/// Bilingual warning when a test was signed off as passed even though the
/// gauge lost pressure, or `null` otherwise.
///
/// A PASS with a measured drop is the single most common way a pressure test
/// record falls apart under review. It can be legitimate — a 10 K temperature
/// swing moves the needle on its own — but then the reason belongs in the
/// notes, and the note below is what makes somebody write it down.
String? hydrotestDropNote(HydrotestRecord r) {
  if (!r.passed || !r.hasPressureDrop) return null;
  final drop = r.pressureDropBar!;
  return 'UWAGA: zanotowano spadek ciśnienia ${drop.toStringAsFixed(2)} bar '
      'przy wyniku PASS — uzasadnij w uwagach (np. zmiana temperatury). / '
      'WARNING: a pressure drop of ${drop.toStringAsFixed(2)} bar was recorded '
      'on a PASS result — justify it in the notes (e.g. temperature change).';
}

// Before schema v35 the application wrote its gauge target only in the
// bilingual water-column note. Read that exact generated line for reprints.
final _legacyWaterHead = RegExp(
  r'^Słup wody / water column: najwyższy punkt [0-9]+\.[0-9] m nad manometrem — '
  r'wymagany odczyt ≥ ([0-9]+\.[0-9]{2}) bar; najniższy punkt [0-9]+\.[0-9]{2} bar\. / '
  r'highest point [0-9]+\.[0-9] m above the gauge — required reading ≥ \1 bar\.$',
);

double? hydrotestRequiredGaugeBar(HydrotestRecord r) {
  final pt = r.testPressureBar;
  if (hydrotestPreset(r).isPneumatic) return pt;
  var target = r.gaugeTargetBar;
  if (target == null && r.notes.startsWith('Słup wody / water column:')) {
    final match = _legacyWaterHead.firstMatch(r.notes.split('\n').first);
    target = double.tryParse(match?.group(1) ?? '');
  }
  if (target == null || !target.isFinite || target <= 0) return pt;
  return pt != null && pt > target ? pt : target;
}

/// Start pressure vs the calculated test pressure (and, for a pneumatic
/// test, vs its upper limit 1.33·P).
List<RecordedPressureIssue> hydrotestPressureIssues(HydrotestRecord r) =>
    checkRecordedStartPressure(
      preset: hydrotestPreset(r),
      startBar: r.pressureStartBar,
      requiredBar: hydrotestRequiredGaugeBar(r),
      designBar: r.designBar,
    );

/// True when the record says PASS although the gauge never reached Pt (or a
/// pneumatic test went above its limit) — the protocol marks the verdict as
/// not meeting the code.
bool hydrotestPassNotCompliant(HydrotestRecord r) =>
    r.passed && hydrotestPressureIssues(r).isNotEmpty;

/// Bilingual warning for [hydrotestPressureIssues], or `null` when none.
String? hydrotestStartPressureNote(HydrotestRecord r) {
  final issues = hydrotestPressureIssues(r);
  if (issues.isEmpty) return null;
  final start = r.pressureStartBar!.toStringAsFixed(2);
  final parts = <String>[];
  if (issues.contains(RecordedPressureIssue.startBelowRequired)) {
    final target = hydrotestRequiredGaugeBar(r)!;
    final pt = target.toStringAsFixed(2);
    final corrected = target != r.testPressureBar;
    final pl = corrected ? 'wymagany odczyt manometru' : 'ciśnienie próby Pt';
    final en = corrected ? 'required gauge reading' : 'test pressure Pt';
    parts.add('UWAGA: ciśnienie początkowe $start bar < $pl '
        '$pt bar — próba wykonana poniżej wymaganego ciśnienia'
        '${r.passed ? '; wynik PASS NIE SPEŁNIA wymagania normy' : ''}. / '
        'WARNING: start pressure $start bar < $en $pt bar — the '
        'test was run below the required pressure'
        '${r.passed ? '; the PASS result DOES NOT MEET the code' : ''}.');
  }
  if (issues.contains(RecordedPressureIssue.startAboveMax)) {
    final p = hydrotestPreset(r);
    final max = (p.maxFactor! * r.designBar!).toStringAsFixed(2);
    parts.add('UWAGA: ciśnienie początkowe $start bar > maks. ${p.maxFactor}·P '
        '= $max bar (${p.reference}). / WARNING: start pressure $start bar > '
        'max ${p.maxFactor}·P = $max bar (${p.reference}).');
  }
  return parts.join('\n');
}

/// Bilingual warning when the gauge calibration had expired on the test date,
/// or `null` when it had not (or either date is missing / not ISO).
///
/// Invalid dates are flagged separately without a verdict about expiry.
String? hydrotestCalibrationNote(HydrotestRecord r) {
  final due = hydrotestMeta(r)?.gaugeCalibrationDue.trim() ?? '';
  final date = r.date.trim();
  if (GaugeDateCheck.compare(date, due) != GaugeDateCheck.expired) {
    return null;
  }
  return 'UWAGA: kalibracja manometru ważna do $due — przed datą próby $date. / '
      'WARNING: gauge calibration expired on $due, before the test date $date.';
}

/// Bilingual note listing the witnessed fields nobody filled in, or `null`
/// when the record is complete.
///
/// The record is deliberately permissive — a crew without a thermometer can
/// still file a test — but the resulting document must say what is missing
/// instead of leaving the reader to notice the blanks. Fields that only exist
/// since the protocol metadata was added (medium, metal temperature, relief
/// valve on a pneumatic test) are only demanded from records that carry it.
String? hydrotestMissingNote(HydrotestRecord r) {
  final meta = hydrotestMeta(r);
  final missing = <String>[];
  if (r.gauge.trim().isEmpty) missing.add('manometr / gauge');
  if (r.pressureStartBar == null) {
    missing.add('ciśnienie początkowe / start pressure');
  }
  if (r.pressureEndBar == null) {
    missing.add('ciśnienie końcowe / end pressure');
  }
  if (r.temperatureC == null) missing.add('temperatura / temperature');
  if (r.holdMinutes == null) missing.add('czas wytrzymania / hold time');
  if (r.witness.trim().isEmpty) missing.add('świadek / witness');
  if (meta != null) {
    if (meta.testMedium.trim().isEmpty) missing.add('medium / test fluid');
    if (meta.metalTempC == null) {
      missing.add('temperatura metalu / metal temperature');
    }
    if ((meta.preset?.isPneumatic ?? false) && meta.reliefSetBar == null) {
      missing.add('nastawa zaworu bezpieczeństwa / relief valve set pressure');
    }
  }
  if (missing.isEmpty) return null;
  return 'Protokół niekompletny — brak: ${missing.join(', ')}. / '
      'Incomplete protocol — missing: ${missing.join(', ')}.';
}

/// Human-readable, collision-safe file name, e.g.
/// `Protokol_proby_WFI_101_2026-08-30.pdf`.
///
/// Named after the system and the date (not an epoch stamp) because this
/// string is what the recipient sees in the mail attachment list, and a
/// protocol is filed per system. Non-alphanumerics in the tag are folded to
/// `_` so no platform's file system rejects it, and the tag is capped at 32
/// characters — welders paste whole line descriptions into that field.
String hydrotestProtocolFileName({
  required String extension,
  required DateTime generatedAt,
  String? systemName,
}) {
  final y = generatedAt.year.toString().padLeft(4, '0');
  final m = generatedAt.month.toString().padLeft(2, '0');
  final d = generatedAt.day.toString().padLeft(2, '0');
  var tag = (systemName ?? '').trim().replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
  // Strip the separators a fold can leave dangling at either end.
  tag = tag.replaceAll(RegExp(r'^_+|_+$'), '');
  if (tag.length > 32) tag = tag.substring(0, 32);
  final part = tag.isEmpty ? '' : '_$tag';
  return 'Protokol_proby${part}_$y-$m-$d.$extension';
}

/// Mail subject for the share sheet.
String hydrotestProtocolSubject(HydrotestRecord r) {
  final system = r.systemName.trim();
  final where = system.isEmpty ? '' : ' — $system';
  final when = r.date.trim().isEmpty ? '' : ' — ${r.date.trim()}';
  final no = hydrotestMeta(r)?.protocolNo.trim() ?? '';
  final number = no.isEmpty ? '' : ' $no';
  return 'Protokół próby ciśnieniowej / Pressure test protocol$number'
      '$where$when — ${r.result}';
}

// ═══════════════════════════════════════════════════════════════════════════
// PLATFORM HALF — PDF rendering + share sheet.
// ═══════════════════════════════════════════════════════════════════════════

// Print-safe ink, same palette as weld_journal_export.dart. The screen colours
// (#E8ECF0 on a dark card) vanish on white paper, and this document exists to
// be printed and signed.
final PdfColor _kAccent = PdfColor.fromHex('#F5A623');
final PdfColor _kInk = PdfColor.fromHex('#1A1D26');
final PdfColor _kInkMuted = PdfColor.fromHex('#5A6478');
final PdfColor _kRule = PdfColor.fromHex('#B9C0CC');
final PdfColor _kHeadFill = PdfColor.fromHex('#EDEFF3');
final PdfColor _kPassInk = PdfColor.fromHex('#1E7A3C');
final PdfColor _kFailInk = PdfColor.fromHex('#B3261E');
final PdfColor _kWarnInk = PdfColor.fromHex('#8A4A00');

class HydrotestExport {
  const HydrotestExport._();

  /// Renders one test as an A4 protocol and opens the share sheet.
  ///
  /// Portrait, unlike the weld journal's landscape table: this is a form with
  /// a few dozen labelled values and three signature lines, not a wide grid.
  static Future<void> sharePdf({
    required HydrotestRecord record,
    DateTime? generatedAt,
    bool Function()? canDeliver,
  }) async {
    if (canDeliver != null && !canDeliver()) return;
    final now = generatedAt ?? DateTime.now();
    final fontBytes = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
    final boldBytes = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');
    final bytes = await buildPdf(
      record: record,
      font: pw.Font.ttf(fontBytes),
      boldFont: pw.Font.ttf(boldBytes),
      generatedAt: now,
    );
    final name = hydrotestProtocolFileName(
      extension: 'pdf',
      generatedAt: now,
      systemName: record.systemName,
    );
    await sharePdfAttachment(
      bytes,
      fileName: name,
      canDeliver: canDeliver,
      subject: hydrotestProtocolSubject(record),
    );
  }

  /// Renders the protocol to PDF bytes. No platform calls — the font is
  /// passed in — so a test can lay the page out and catch overflows.
  static Future<Uint8List> buildPdf({
    required HydrotestRecord record,
    required pw.Font font,
    pw.Font? boldFont,
    required DateTime generatedAt,
  }) async {
    final now = generatedAt;

    // Bundled Roboto covers Latin-2, so Polish text (ą/ć/ę/ł/ń/ó/ś/ź/ż) in a
    // system tag, a witness name or the notes renders. The `pdf` package's
    // built-in Helvetica is Latin-1 only and silently drops those glyphs —
    // the same fix iso_pdf_export.dart and weld_journal_export.dart carry.
    // Roboto-Bold.ttf ships next to the regular face; without [boldFont]
    // (tests) bold falls back to the regular file.
    final baseFont = font;
    final bold = boldFont ?? font;
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(
        base: baseFont,
        bold: bold,
        italic: baseFont,
        boldItalic: bold,
      ),
    );

    final stamp = '${_isoDate(now)} '
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}';

    final meta = hydrotestMeta(record);
    final preset = hydrotestPreset(record);
    final minHold = preset.minHoldMinutes;
    final notesText = record.notes.trim();
    final notes = <String>[
      for (final n in [
        hydrotestStartPressureNote(record),
        hydrotestHoldNote(record),
        hydrotestDropNote(record),
        if (GaugeDateCheck.compare(
                record.date, meta?.gaugeCalibrationDue ?? '') ==
            GaugeDateCheck.invalid)
          'Sprawdź datę próby i termin kalibracji. Nie można ocenić ważności. / '
              'Check test and calibration dates. Validity could not be assessed.',
        hydrotestCalibrationNote(record),
        hydrotestMissingNote(record),
      ])
        if (n != null) n,
    ];

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      header: (ctx) => _pageHeader(
        record: record,
        meta: meta,
        stamp: stamp,
        page: ctx.pageNumber,
        pages: ctx.pagesCount,
      ),
      footer: (_) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6),
        child: pw.Text(
          'Fitter Welder Pro  ·  $stamp',
          style: pw.TextStyle(fontSize: 7, color: _kInkMuted),
        ),
      ),
      build: (_) => [
        _resultBanner(record, hasNotes: notes.isNotEmpty),
        ..._notes(notes),
        pw.SizedBox(height: 12),
        _section('PROJEKT / PROJECT', [
          _row('Firma — Company', meta?.company ?? ''),
          _row('Projekt / klient — Project / client', meta?.project ?? ''),
          _row('Nr pakietu testowego — Test package no.',
              meta?.testPackage ?? ''),
          _row('Rysunki P&ID / ISO — P&ID / ISO references',
              meta?.drawingRefs ?? ''),
          _row('Nr protokołu / rewizja — Protocol no. / revision',
              _protocolNumber(meta)),
        ]),
        pw.SizedBox(height: 10),
        _section('IDENTYFIKACJA / IDENTIFICATION', [
          _row('System / linia — System / line', record.systemName),
          _row('Data próby — Test date', record.date),
          _row('Rodzaj próby i norma — Test type and code',
              hydrotestTestTypeLabel(preset)),
          _row('Medium próby — Test fluid', meta?.testMedium ?? ''),
          _row('Manometr (nr / kalibracja) — Gauge (no. / calibration)',
              record.gauge),
          _row('Zakres manometru — Gauge range', meta?.gaugeRange ?? ''),
          _row('Kalibracja ważna do — Calibration due',
              meta?.gaugeCalibrationDue ?? ''),
          _row('Nastawa zaworu bezpieczeństwa — Relief valve set pressure',
              formatHydrotestPressure(meta?.reliefSetBar)),
          _row('Świadek / inspektor — Witness / inspector', record.witness),
        ]),
        pw.SizedBox(height: 10),
        _section('PRZEBIEG PRÓBY (POMIARY) / TEST RECORD (MEASURED)', [
          _row('Ciśnienie początkowe — Start pressure',
              formatHydrotestPressure(record.pressureStartBar)),
          _row('Ciśnienie końcowe — End pressure',
              formatHydrotestPressure(record.pressureEndBar)),
          _row('Spadek ciśnienia — Pressure drop',
              formatHydrotestValue(record.pressureDropBar, unit: 'bar')),
          _row(
              'Temperatura wody / otoczenia — Fluid / ambient temperature',
              formatHydrotestValue(record.temperatureC,
                  decimals: 1, unit: '°C')),
          _row('Temperatura metalu — Metal temperature',
              formatHydrotestValue(meta?.metalTempC, decimals: 1, unit: '°C')),
          _row('Czas wytrzymania — Hold time',
              formatHydrotestHold(record.holdMinutes)),
          _row(
              'Minimum wg ${preset.holdClause ?? preset.reference} — '
              'Code minimum',
              minHold == null
                  ? 'wg procedury / per procedure'
                  : formatHydrotestHold(minHold)),
        ]),
        pw.SizedBox(height: 10),
        // The calculator snapshot, kept verbatim from the moment of saving —
        // see HydrotestRecord's doc for why it is copied and not recomputed.
        // Keep the fixed calculation table together on the same page.
        pw.NewPage(freeSpace: 265),
        _section('OBLICZENIA / CALCULATION', [
          _row('Średnica zewnętrzna — Outside diameter',
              formatHydrotestValue(record.odMm, unit: 'mm')),
          _row('Ścianka — Wall thickness',
              formatHydrotestValue(record.wallMm, unit: 'mm')),
          _row('Długość linii — Line length',
              formatHydrotestLength(record.lineLengthMm)),
          _row(
              'Pojemność rurociągu — Line capacity',
              record.volumeL == null
                  ? '—'
                  : '${formatHydrotestMagnitude(record.volumeL!)} L'),
          _row(
              'Ciśnienie obliczeniowe (${preset.pressureSymbol}) — '
              'Design pressure',
              formatHydrotestPressure(record.designBar)),
          _row('Wzór — Formula', preset.formula(decimalSeparator: '.')),
          _row('Korekta temperaturowa — Stress ratio',
              formatHydrotestStressRatio(preset, meta?.stressRatio)),
          _row(
              'Współczynnik próby Pt/P — Test factor',
              record.factor == null
                  ? '—'
                  : '${record.factor!.toStringAsFixed(3)} ×'),
          _row('Ciśnienie próbne (obliczone) — Test pressure (calculated)',
              formatHydrotestPressure(record.testPressureBar)),
          if (hydrotestRequiredGaugeBar(record) != record.testPressureBar)
            _row('Wymagany odczyt manometru — Required gauge reading',
                formatHydrotestPressure(hydrotestRequiredGaugeBar(record))),
        ]),
        if (notesText.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          _section('UWAGI / NOTES', [_freeText(notesText)]),
        ],
        pw.SizedBox(height: 18),
        _signatures(),
        pw.SizedBox(height: 12),
        // Same disclaimer the screen shows above the inputs: the app does the
        // arithmetic, a person owns the procedure and the acceptance.
        pw.Text(
          'Procedurę próby i jej odbiór prowadzi inżynier QC. Aplikacja wykonuje '
          'wyłącznie obliczenia i zapis. Pola „—” nie zostały zmierzone ani '
          'wpisane. / The QC engineer owns the test procedure and its '
          'acceptance. This app only calculates and records. Fields shown as '
          '"—" were not measured or entered.',
          style: pw.TextStyle(fontSize: 7.5, color: _kInkMuted),
        ),
      ],
    ));

    return doc.save();
  }

  static String _isoDate(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _protocolNumber(HydrotestProtocolMeta? meta) {
    final no = meta?.protocolNo.trim() ?? '';
    final rev = meta?.revision.trim() ?? '';
    if (no.isEmpty && rev.isEmpty) return '';
    return '${no.isEmpty ? '—' : no}  /  rev. ${rev.isEmpty ? '—' : rev}';
  }

  // ── Running page header ───────────────────────────────────────────────────
  static pw.Widget _pageHeader({
    required HydrotestRecord record,
    required HydrotestProtocolMeta? meta,
    required String stamp,
    required int page,
    required int pages,
  }) {
    final system = record.systemName.trim();
    final number = _protocolNumber(meta);
    return pw.Container(
      padding: const pw.EdgeInsets.only(bottom: 8),
      margin: const pw.EdgeInsets.only(bottom: 12),
      decoration: pw.BoxDecoration(
        border: pw.Border(bottom: pw.BorderSide(color: _kAccent, width: 1.5)),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'PROTOKÓŁ PRÓBY CIŚNIENIOWEJ / PRESSURE TEST PROTOCOL',
                    style: pw.TextStyle(
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
                      color: _kInk,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'System / line: ${system.isEmpty ? '—' : system}',
                    style: pw.TextStyle(fontSize: 9, color: _kInk),
                  ),
                  pw.Text(
                    'Data / Date: ${record.date.trim().isEmpty ? '—' : record.date.trim()}',
                    style: pw.TextStyle(fontSize: 9, color: _kInk),
                  ),
                ]),
          ),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('$page / $pages',
                style: pw.TextStyle(fontSize: 9, color: _kInkMuted)),
            if (number.isNotEmpty) ...[
              pw.SizedBox(height: 2),
              pw.Text('Nr / No.: $number',
                  style: pw.TextStyle(fontSize: 9, color: _kInk)),
            ],
            pw.SizedBox(height: 2),
            pw.Text('Wygenerowano / Generated: $stamp',
                style: pw.TextStyle(fontSize: 8, color: _kInkMuted)),
          ]),
        ],
      ),
    );
  }

  // ── PASS / FAIL banner ────────────────────────────────────────────────────
  //
  // Loudest element on the page on purpose: this is the one line a foreman
  // looks for, and a protocol whose verdict has to be hunted for gets read
  // wrong.
  static pw.Widget _resultBanner(HydrotestRecord r, {required bool hasNotes}) {
    // PASS at a pressure below Pt (or a pneumatic test above 1.33·P) is not a
    // pass of the code test: the banner says so in the verdict colour of a
    // FAIL, next to the recorded verdict — the recorded PASS stays visible,
    // it is the engineer's, but nobody can read it as compliant.
    final notCompliant = hydrotestPassNotCompliant(r);
    final ink = !r.passed || notCompliant
        ? _kFailInk
        : (hasNotes ? _kWarnInk : _kPassInk);
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: ink, width: 1.5),
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Text('WPISANY WYNIK / RECORDED RESULT',
                  style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                      color: _kInk)),
              pw.Text(
                notCompliant
                    ? 'PASS'
                    : (r.passed ? 'PASS — POZYTYWNY' : 'FAIL — NEGATYWNY'),
                style: pw.TextStyle(
                    fontSize: notCompliant ? 11 : 16,
                    fontWeight: pw.FontWeight.bold,
                    color: ink),
              ),
            ],
          ),
          if (notCompliant)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                'Ciśnienie poza zakresem / Pressure outside required range',
                style: pw.TextStyle(
                    fontSize: 15, fontWeight: pw.FontWeight.bold, color: ink),
              ),
            ),
        ],
      ),
    );
  }

  // ── Labelled section ──────────────────────────────────────────────────────
  static pw.Widget _section(String title, List<pw.Widget> rows) {
    final heading = pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      color: _kHeadFill,
      child: pw.Text(title,
          style: pw.TextStyle(
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
              color: _kInk,
              letterSpacing: 0.6)),
    );
    if (rows.isEmpty) return heading;
    pw.Widget outlined(pw.Widget row) => pw.Container(
          width: double.infinity,
          decoration: pw.BoxDecoration(
              border: pw.Border(
            left: pw.BorderSide(color: _kRule, width: 0.5),
            right: pw.BorderSide(color: _kRule, width: 0.5),
            bottom: pw.BorderSide(color: _kRule, width: 0.25),
          )),
          child: row,
        );
    // Keep the heading with its first row, allowing later rows to paginate.
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
            child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [heading, outlined(rows.first)],
        )),
        for (final row in rows.skip(1)) outlined(row),
      ],
    );
  }

  /// One label/value line. The label column is fixed so every value in the
  /// document starts at the same x — a form that jitters is a form that gets
  /// misread on a photocopy.
  static pw.Widget _row(String label, String value) {
    final shown = value.trim().isEmpty ? '—' : value.trim();
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 210,
            child: pw.Text(label,
                style: pw.TextStyle(fontSize: 8, color: _kInkMuted)),
          ),
          pw.Expanded(
            child: pw.Text(shown,
                style: pw.TextStyle(
                    fontSize: 9, fontWeight: pw.FontWeight.bold, color: _kInk)),
          ),
        ],
      ),
    );
  }

  static pw.Widget _freeText(String text) => pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: pw.Text(text,
            style: pw.TextStyle(fontSize: 9, color: _kInk, lineSpacing: 1.5)),
      );

  /// The audit notes, printed only when they apply.
  static List<pw.Widget> _notes(List<String> notes) {
    if (notes.isEmpty) return const [];
    return [
      pw.SizedBox(height: 10),
      pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: _kWarnInk, width: 0.8),
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 4),
              child: pw.Text(
                  'Do sprawdzenia / Items to review: ${notes.length}',
                  style: pw.TextStyle(
                      fontSize: 9,
                      color: _kWarnInk,
                      fontWeight: pw.FontWeight.bold)),
            ),
            for (final n in notes)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Text(n,
                    style: pw.TextStyle(
                        fontSize: 8, color: _kWarnInk, lineSpacing: 1.3)),
              ),
          ],
        ),
      ),
    ];
  }

  // ── Signature block ───────────────────────────────────────────────────────
  //
  // Three ruled lines, no pre-printed names: the protocol is signed on paper
  // by whoever was actually standing at the manifold.
  static pw.Widget _signatures() {
    pw.Widget line(String label) => pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.SizedBox(height: 26),
              pw.Container(
                decoration: pw.BoxDecoration(
                  border:
                      pw.Border(top: pw.BorderSide(color: _kInk, width: 0.6)),
                ),
                padding: const pw.EdgeInsets.only(top: 3),
                child: pw.Text(label,
                    style: pw.TextStyle(fontSize: 7.5, color: _kInkMuted)),
              ),
            ],
          ),
        );
    return pw.Row(children: [
      line('Wykonawca / Contractor'),
      pw.SizedBox(width: 16),
      line('Świadek / Witness'),
      pw.SizedBox(width: 16),
      line('QC / Inspector'),
    ]);
  }
}
