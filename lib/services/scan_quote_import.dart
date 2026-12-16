/// Spoiny zapisanego odczytu skanera izometryku jako [ImportWeld] dla
/// importu do wyceny (`domain/quotes/quote_import.dart`).
///
/// Mapa spoin powstaje TĄ SAMĄ ścieżką co na ekranie przeglądu skanu
/// ([weldMapOfScan]: id odcinków → [planFromScan] → [buildWeldMap]) — numer,
/// rodzaj, rozmiar i warsztat/obiekt spoiny znaczą tu to samo co w mapie
/// spoin i w dzienniku. Rozmiar spoiny to rozmiar jej odcinka z planu;
/// gdy rysunek go nie podaje (brak DN, brak schedule) — zostaje pusty
/// i spoina trafia do pominiętych, nic nie jest zgadywane.
///
/// Ról króćca i rury głównej nie ustalamy po wielkości. Wynik ręcznego
/// wyboru na skanie jest dostępny w dzienniku powiązanego projektu.
library;

import 'dart:convert';
import 'package:crypto/crypto.dart';

import '../database/iso_scan_dao.dart';
import '../domain/quotes/quote_import.dart';
import 'scan_weld_numbers.dart';
import 'iso_scanner_ai.dart';
import 'scan_outputs.dart';
import 'scan_to_project.dart' show scanScheduleLabels;

/// Spoiny mapy spoin odczytu [scan], w kolejności mapy.
List<ImportWeld> importWeldsFromScan(AiScanResult scan) {
  final map = weldMapOfScan(scan);
  return _pricedWelds(scan, map.welds);
}

/// A correction changes weld marks only. In particular it never resolves
/// a missing size, an ambiguous branch or a manual size choice in a CUT.
ScanWeldNumbers reviewedScanMarks(AiScanResult scan, ScanNumberDraft draft) {
  final raw = weldMapOfScan(scan).welds;
  final choices = draft.choices;
  final numbers = ScanWeldNumbers(raw, choices);
  if (numbers.choices.isEmpty || numbers.choices.length != choices.length) {
    throw const FormatException('Mismatched scan numbers');
  }
  return numbers;
}

List<ImportWeld> importReviewedWelds(
        AiScanResult scan, ScanWeldNumbers reviewed) =>
    _pricedWelds(scan, reviewed.active);

List<ImportWeld> _pricedWelds(AiScanResult scan, List<PlannedWeld> welds) {
  final labels = scanScheduleLabels(scanWithSegmentIds(scan));
  return uniqueScanWelds(welds.map((w) {
    final ids = w.sizeSegmentId == null ? w.segmentIds : [w.sizeSegmentId!];
    final schedules = ids.map((id) => labels[id] ?? '').toSet();
    return _importWeld(w, schedules.singleOrNull ?? '');
  }));
}

/// Hash only the values relevant to this source. Backup restoration can
/// change local project and entry ids and the order of the rows.
String scanPricingRevision(ScanNumberDraft draft,
    {ScanJournalSource? journal, bool reviewed = false}) {
  if (journal == null) return reviewed ? 'marks-${draft.revision}' : 'raw';
  final rows = [
    for (final w in journal.entries)
      jsonEncode([
        w.weldNo,
        w.jointType,
        w.od,
        w.t,
        w.headerOd,
        w.position,
        w.shopField,
        w.isoDrawing,
        w.isoRev,
        w.spool
      ])
  ]..sort();
  final data = jsonEncode([journal.createdAt, journal.name, rows]);
  return 'journal-${sha256.convert(utf8.encode(data))}';
}

Future<Set<(String, String)>> readScanPricingRevisions(
    Set<String> sheets) async {
  if (sheets.isEmpty) return {};
  final sources = await IsoScanDao().quoteSources();
  final revisions = <(String, String)>{};
  for (final source in sources) {
    final draft = source.numbers;
    final id = draft.sheet;
    if (!sheets.contains(id)) continue;
    revisions.add((id, scanPricingRevision(draft)));
    if (draft.hasEdits) {
      revisions.add((id, scanPricingRevision(draft, reviewed: true)));
    }
    for (final journal in source.journals) {
      revisions.add((id, scanPricingRevision(draft, journal: journal)));
    }
  }
  return revisions;
}

/// On a single drawing, don't bill any occurrence of a repeated mark until
/// the fitter resolves it. Keep all occurrences visible in the preview.
/// General journal imports can span multiple drawings and have other rules.
List<ImportWeld> uniqueScanWelds(Iterable<ImportWeld> source) {
  final items = source.toList();
  final seen = <String>{};
  final repeated = <String>{};
  String key(ImportWeld w) => w.ref.trim().toLowerCase();
  for (final w in items) {
    final mark = key(w);
    if (mark.isNotEmpty && !seen.add(mark)) repeated.add(mark);
  }
  return [
    for (final w in items)
      if (repeated.contains(key(w)))
        ImportWeld(ref: w.ref, skip: ImportSkipReason.repeatedNumber)
      else
        w
  ];
}

ImportLocation _location(String? l) => switch (l) {
      'shop' => ImportLocation.shop,
      'field' => ImportLocation.field,
      _ => ImportLocation.unknown,
    };

ImportWeld _importWeld(PlannedWeld w, String schedule) {
  if (w.isBranch && w.needsSizeCheck) {
    return ImportWeld(ref: w.number, skip: ImportSkipReason.ambiguousBranch);
  }
  return ImportWeld(
    ref: w.number,
    sourceSchedule: schedule,
    jointType: w.jointType.trim().toUpperCase(),
    odMm: w.odMm,
    wallMm: w.wallMm,
    headerOdMm: w.headerOdMm,
    position: w.position ?? '',
    location: _location(w.location),
  );
}

/// Etykieta pozycji wyceny dla odczytu: „ISO 12-345 rev B" (numer rysunku
/// i rewizja z tabelki), inaczej numer linii, inaczej [fallbackName].
String scanImportLabel(AiScanResult scan, {String? fallbackName}) {
  final tb = scan.titleBlock;
  final dwg = tb.drawingNumber?.trim() ?? '';
  final rev = tb.revision?.trim() ?? '';
  if (dwg.isNotEmpty) {
    final base = dwg.toUpperCase().startsWith('ISO') ? dwg : 'ISO $dwg';
    return rev.isEmpty ? base : '$base rev $rev';
  }
  final line = tb.lineNumber?.trim() ?? '';
  if (line.isNotEmpty) return line;
  return fallbackName?.trim() ?? '';
}
