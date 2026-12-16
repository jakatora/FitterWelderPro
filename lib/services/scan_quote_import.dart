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
import '../database/weld_journal_dao.dart';
import '../domain/quotes/weld_quote.dart';
import '../domain/quotes/journal_ref.dart';
import '../domain/weld_journal/weld_entry.dart';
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
  return _journalRevision(journal.createdAt, journal.name, journal.entries);
}

String _pricingRow(WeldEntry w) => jsonEncode([
      w.weldNo,
      w.jointType,
      w.od,
      w.t,
      w.headerOd,
      w.position,
      w.shopField,
      w.isoDrawing,
      w.isoRev,
      w.spool,
    ]);

String _journalRevision(int? createdAt, String name, List<WeldEntry> entries) {
  final rows = entries.map(_pricingRow).toList()..sort();
  final data = jsonEncode([createdAt, name.trim(), rows]);
  return 'journal-${sha256.convert(utf8.encode(data))}';
}

/// Both pickers must exclude the same welds, including when a package or
/// the unfinished-work filter narrows the direct journal selection.
class ScanQuoteUsage {
  final String sheet;
  final String revision;
  final used = <String>{};
  bool conflict = false;

  ScanQuoteUsage(this.sheet, this.revision, WeldQuote quote) {
    for (final joint in quote.joints) {
      final origin = joint.scanOrigin;
      if (origin == null || origin.sheet != sheet) continue;
      if (origin.revision != revision) conflict = true;
      used.addAll(origin.marks.map((n) => n.trim().toLowerCase()));
    }
  }

  Iterable<ImportWeld> remaining(List<ImportWeld> welds) => conflict
      ? const []
      : welds.where((w) => !used.contains(w.ref.trim().toLowerCase()));

  static ScanQuoteUsage? forJournal(
      JournalPricingSource source, WeldQuote quote) {
    final sheet = ScanNumberDraft.sheetFor(source.scanRef);
    if (sheet == null) return null;
    return ScanQuoteUsage(sheet,
        _journalRevision(source.createdAt, source.name, source.entries), quote);
  }
}

/// Compare pricing inputs and filter membership, never just the row count.
/// The persisted revision stays independent of local ids after ZIP restore.
String journalPreviewStamp(JournalPricingSource source) => jsonEncode([
      source.projectId,
      source.scanRef,
      source.page?.label, source.page?.edited,
      source.createdAt,
      source.name,
      for (final e in source.entries)
        [e.id, JournalRef.fromEntry(e).revision, isJournalWeldOpen(e)],
    ]);

List<ImportWeld> journalPricingWelds(
    JournalPricingSource source, JournalImportFilter filter) {
  final linked = ScanNumberDraft.sheetFor(source.scanRef) != null;
  // A standalone journal can span drawings. Check the entire source before
  // selecting a test package so a repeated weld cannot hide in another one.
  final duplicateIds = _repeatedJournalRows(source.entries, linked: linked);
  final selected =
      journalEntriesForImport(source.entries, filter).map((e) => e.id).toSet();
  return [
    for (final row in source.entries)
      if (selected.contains(row.id))
        importWeldFromJournal(row,
            linkedScan: linked, repeated: duplicateIds.contains(row.id)),
  ];
}

Set<String> _repeatedJournalRows(List<WeldEntry> entries, {required bool linked}) {
  final seen = <(String, String), String>{};
  final repeated = <String>{};
  for (final e in entries) {
    final mark = e.weldNo.trim().toLowerCase();
    if (mark.isEmpty) continue;
    final drawing = linked ? '' : e.isoDrawing.trim().toLowerCase();
    final first = seen.putIfAbsent((drawing, mark), () => e.id);
    if (first != e.id) repeated.addAll([first, e.id]);
  }
  return repeated;
}

class JournalReview {
  final remaining = <ImportWeld>[];
  int excluded = 0;

  JournalReview(Iterable<ImportWeld> rows, WeldQuote quote) {
    final used = {for (final j in quote.joints) for (final r in j.journalRows) r.key};
    for (final row in rows) {
      if (used.contains(row.journalRow?.key)) {
        excluded++;
      } else {
        remaining.add(row);
      }
    }
  }
}

Future<Map<String, String>> readJournalRevisions(Set<String> keys) async {
  if (keys.isEmpty) return {};
  final result = <String, String>{};
  for (final source in await WeldJournalDao().pricingSources()) {
    final collisions = _repeatedJournalRows(source.entries,
        linked: ScanNumberDraft.sheetFor(source.scanRef) != null);
    for (final row in source.entries) {
      final key = JournalRef.keyFor(row.id);
      if (!keys.contains(key)) continue;
      final revision = JournalRef.fromEntry(row).revision;
      result[key] = collisions.contains(row.id) ? 'duplicate-$revision' : revision;
    }
  }
  return result;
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
  // The journal remains a valid source even if the original photo was
  // removed. This never validates a missing raw scan or number draft.
  final missing = sheets.difference(revisions.map((r) => r.$1).toSet());
  if (missing.isNotEmpty) {
    for (final project
        in await WeldJournalDao().pricingSources(scansOnly: true)) {
      final sheet = ScanNumberDraft.sheetFor(project.scanRef);
      if (sheet != null && missing.contains(sheet)) {
        revisions.add((
          sheet,
          _journalRevision(project.createdAt, project.name, project.entries)
        ));
      }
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
