/// Monter → wycena spawalnicza i dziennik spoin.
///
/// Trasa z Zeszytu ISO, Skanera ISO albo Listy cięć nie jest przepisywana
/// ręcznie: spoiny liczą te same serwisy co import w wycenie
/// ([importWeldsFromCutProject], [importWeldsFromScan]) i zapis skanu do
/// dziennika ([weldJournalEntries]). Ten plik składa z nich gotową wycenę
/// albo wstępne wpisy dziennika i pilnuje, żeby ponowny import nie
/// dublował spoin.
///
/// Wymiary nie są zgadywane: NaN, Infinity, pusta lista i spoina bez
/// skończonego OD / ścianki nie trafiają ani do wyceny, ani do dziennika.
library;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:uuid/uuid.dart';

import '../data/pipe_schedules.dart';
import '../database/iso_scan_dao.dart';
import '../database/local_record_owner.dart';
import '../database/weld_journal_dao.dart';
import '../database/weld_quote_dao.dart';
import '../domain/quotes/quote_calculator.dart';
import '../domain/quotes/quote_import.dart';
import '../domain/quotes/weld_quote.dart';
import '../domain/weld_journal/weld_entry.dart';
import '../domain/weld_journal/weld_numbering.dart';
import '../models/project.dart';
import '../models/segment.dart';
import 'cut_quote_import.dart';
import 'iso_scanner_ai.dart';
import 'quote_settings.dart';
import 'scan_outputs.dart';
import 'scan_quote_import.dart';

/// Wynik przygotowania wyceny z trasy montera.
class FitterQuoteHandover {
  const FitterQuoteHandover({
    required this.quote,
    required this.weldCount,
    required this.skippedCount,
    required this.jointCount,
    this.reused = false,
  });

  final WeldQuote quote;
  final int weldCount;
  final int skippedCount;
  final int jointCount;

  /// Ta sama rewizja źródła była już w zapisanej wycenie — otwieramy ją.
  final bool reused;

  bool get isEmpty => weldCount <= 0;
}

class CutJournalChanged implements Exception {
  const CutJournalChanged();
}

/// Plan wstępnych wpisów dziennika z projektu CUT.
class FitterJournalPlan {
  const FitterJournalPlan._({
    required this.candidates,
    required this.skippedDuplicates,
    required this.skippedIncomplete,
    this.unknownOrigins = const [],
    this.english = false,
    this.sourceStamp,
    List<WeldEntry>? selected,
  }) : _selected = selected;

  final List<WeldEntry> candidates;
  final List<WeldEntry> unknownOrigins;
  final List<WeldEntry>? _selected;
  final int skippedDuplicates;
  final int skippedIncomplete;
  final bool english;
  final String? sourceStamp;

  bool get requiresReview =>
      candidates.isNotEmpty && unknownOrigins.isNotEmpty && _selected == null;

  List<WeldEntry> get toInsert =>
      _selected ?? (requiresReview ? const [] : candidates);

  int get added => toInsert.length;
  int get skipped =>
      skippedDuplicates + skippedIncomplete + candidates.length - added;

  /// Only explicitly selected, previously displayed ends may be added.
  /// No historical weld is relinked, overwritten or renumbered.
  FitterJournalPlan selectMissing(Set<String> ids) {
    final selected = candidates.where((e) => ids.contains(e.id)).toList();
    if (!requiresReview || ids.isEmpty || selected.length != ids.length) {
      throw ArgumentError('Select missing welds from the current review');
    }
    return FitterJournalPlan._(
      candidates: candidates,
      unknownOrigins: unknownOrigins,
      skippedDuplicates: skippedDuplicates,
      skippedIncomplete: skippedIncomplete,
      english: english,
      sourceStamp: sourceStamp,
      selected: List.unmodifiable(selected),
    );
  }
}

/// DN z katalogu rur, gdy OD zgadza się z wierszem (±0,05 mm). Inaczej null
/// — sąsiedniego DN nie podstawiamy.
int? dnFromOdMm(double odMm) {
  if (!odMm.isFinite) return null;
  for (final row in kPipeWalls) {
    if ((row.od - odMm).abs() <= 0.05) return row.dn;
  }
  return null;
}

String formatJournalMm(double? value) {
  if (value == null || !value.isFinite) return '';
  var text = value.toStringAsFixed(2);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  return text;
}

bool _finiteSize(double? od, double? wall) =>
    od != null && wall != null && od.isFinite && wall.isFinite && od > 0 && wall > 0 && wall < od / 2;

String? cutJournalSlotOf(WeldEntry entry) {
  final slot = entry.cutSlot;
  final project = entry.projectId;
  if (project == null || slot == null || slot == 'scan') return null;
  return '$project:$slot';
}

QuoteMaterial quoteMaterialForProject(Project project, QuoteSettings settings) {
  if (cutProjectIsStainless(project)) return QuoteMaterial.stainless;
  return settings.material == QuoteMaterial.stainless
      ? QuoteMaterial.carbon
      : settings.material;
}

WeldQuote newQuoteFromSettings({
  required QuoteSettings settings,
  required String title,
  required QuoteMaterial material,
  required List<QuoteJoint> joints,
  String? id,
  String number = '',
  int? nowMs,
}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  return WeldQuote(
    id: id ?? const Uuid().v4(),
    number: number,
    title: title,
    material: material,
    scheme: settings.scheme,
    site: settings.site,
    purge: material.purgeByDefault,
    validityDays: settings.validityDays,
    rates: settings.ratesFor(material),
    joints: joints,
    createdAt: now,
    updatedAt: now,
  );
}

/// Istniejąca wycena, która już trzyma tę rewizję projektu CUT.
WeldQuote? existingQuoteForCut(Iterable<WeldQuote> quotes, String projectId,
    String revision) {
  for (final quote in quotes) {
    if (quote.isDeleted) continue;
    final match = quote.joints.any((joint) =>
        joint.cutOrigin?.projectId == projectId &&
        joint.cutOrigin?.revision == revision);
    if (match) return quote;
  }
  return null;
}

WeldQuote? existingQuoteForScan(
    Iterable<WeldQuote> quotes, String sheet, String revision) {
  for (final quote in quotes) {
    if (quote.isDeleted) continue;
    final match = quote.joints.any((joint) =>
        joint.scanOrigin?.sheet == sheet &&
        joint.scanOrigin?.revision == revision);
    if (match) return quote;
  }
  return null;
}

/// Wycena z projektu CUT: spoiny z [importWeldsFromCutProject], grupy z
/// [planQuoteImport], pozycje z [quoteJointsFromImport].
FitterQuoteHandover? quoteHandoverFromCut(
  CutImportProject data, {
  required QuoteSettings settings,
  required bool english,
  Iterable<WeldQuote> existingQuotes = const [],
  String Function()? newId,
  int? nowMs,
  String number = '',
}) {
  if (data.readError || data.segments.isEmpty) return null;
  if (!data.project.gapMm.isFinite ||
      data.project.gapMm < 0 ||
      data.project.gapMm > 50) {
    return null;
  }
  for (final segment in data.segments) {
    if (!segment.diameterMm.isFinite || !segment.wallThicknessMm.isFinite) {
      return null;
    }
  }
  final revision = cutQuoteRevision(data);
  final reused = existingQuoteForCut(existingQuotes, data.project.id, revision);
  if (reused != null) {
    final welds = reused.joints.fold<int>(0, (sum, joint) => sum + joint.count);
    return FitterQuoteHandover(
      quote: reused,
      weldCount: welds,
      skippedCount: 0,
      jointCount: reused.joints.length,
      reused: true,
    );
  }
  final imported = importWeldsFromCutProject(data);
  final material = quoteMaterialForProject(data.project, settings);
  final plan = planQuoteImport(
    imported.welds,
    defaultPosition: defaultImportPosition(settings.site),
    stainless: material == QuoteMaterial.stainless,
  );
  if (plan.weldCount <= 0) {
    return FitterQuoteHandover(
      quote: newQuoteFromSettings(
        settings: settings,
        title: '',
        material: material,
        joints: const [],
        nowMs: nowMs,
        number: number,
      ),
      weldCount: 0,
      skippedCount: plan.skippedCount,
      jointCount: 0,
    );
  }
  final label = cutImportLabel(data.project, english: english);
  final joints = quoteJointsFromImport(
    plan,
    selected: {for (final group in plan.groups) group.key},
    label: label,
    newId: newId ?? () => const Uuid().v4(),
    cut: (
      project: data.project.id,
      revision: revision,
      gap: data.project.gapMm,
    ),
  );
  final quote = newQuoteFromSettings(
    settings: settings,
    title: label,
    material: material,
    joints: joints,
    nowMs: nowMs,
    number: number,
  );
  if (tryComputeQuote(quote) == null) return null;
  return FitterQuoteHandover(
    quote: quote,
    weldCount: plan.weldCount,
    skippedCount: plan.skippedCount,
    jointCount: joints.length,
  );
}

/// Wycena z odczytu skanera — ta sama mapa spoin co [importWeldsFromScan].
FitterQuoteHandover? quoteHandoverFromScan(
  AiScanResult scan, {
  required QuoteSettings settings,
  String? fallbackName,
  String? scanRef,
  Iterable<WeldQuote> existingQuotes = const [],
  String Function()? newId,
  int? nowMs,
  String number = '',
}) {
  final sheet = ScanNumberDraft.sheetFor(scanRef);
  const revision = 'raw';
  if (sheet != null) {
    final reused = existingQuoteForScan(existingQuotes, sheet, revision);
    if (reused != null) {
      final welds =
          reused.joints.fold<int>(0, (sum, joint) => sum + joint.count);
      return FitterQuoteHandover(
        quote: reused,
        weldCount: welds,
        skippedCount: 0,
        jointCount: reused.joints.length,
        reused: true,
      );
    }
  }
  final imported = importWeldsFromScan(scan);
  if (imported.isEmpty) {
    return FitterQuoteHandover(
      quote: newQuoteFromSettings(
        settings: settings,
        title: '',
        material: settings.material,
        joints: const [],
        nowMs: nowMs,
        number: number,
      ),
      weldCount: 0,
      skippedCount: 0,
      jointCount: 0,
    );
  }
  final stainless = (scan.titleBlock.material ?? '')
      .toUpperCase()
      .contains(RegExp(r'SS|304|316|321|DUPLEX|1\.4'));
  final material =
      stainless ? QuoteMaterial.stainless : settings.material;
  final plan = planQuoteImport(
    imported,
    defaultPosition: defaultImportPosition(settings.site),
    stainless: stainless,
  );
  if (plan.weldCount <= 0) {
    return FitterQuoteHandover(
      quote: newQuoteFromSettings(
        settings: settings,
        title: '',
        material: material,
        joints: const [],
        nowMs: nowMs,
        number: number,
      ),
      weldCount: 0,
      skippedCount: plan.skippedCount,
      jointCount: 0,
    );
  }
  final label = scanImportLabel(scan, fallbackName: fallbackName);
  final joints = quoteJointsFromImport(
    plan,
    selected: {for (final group in plan.groups) group.key},
    label: label,
    newId: newId ?? () => const Uuid().v4(),
    scan: sheet == null ? null : (sheet: sheet, revision: revision),
  );
  final quote = newQuoteFromSettings(
    settings: settings,
    title: label,
    material: material,
    joints: joints,
    nowMs: nowMs,
    number: number,
  );
  if (tryComputeQuote(quote) == null) return null;
  return FitterQuoteHandover(
    quote: quote,
    weldCount: plan.weldCount,
    skippedCount: plan.skippedCount,
    jointCount: joints.length,
  );
}

// An unknown valve or flange connection may have no weld at all.
// Only transfer confirmed connection points, including bar joins.
bool _journalable(ImportWeld weld) =>
    weld.skip == null && _finiteSize(weld.odMm, weld.wallMm);

String _slotOf(ImportWeld weld) {
  final slot = weld.cutSlot?.trim() ?? '';
  if (slot.isNotEmpty) return slot;
  return 'ref:${weld.ref.trim()}';
}

// Imported strokes can have no photo pin at all. For a legacy partial
// save, the scanner wrote all original rows in the same transaction with
// the project's creation time. Undo may move one to a later number, so
// neither the number nor an edited timestamp is sufficient on its own.
bool _manualAddition(Project project, Segment piece) {
  if (piece.isoOrigin != null) {
    return piece.isoOrigin == Segment.manualCutOrigin;
  }
  final total = project.scanOmissions?.total ?? 0;
  return total > 0 &&
      piece.seqNo > total &&
      project.createdAt > 0 &&
      piece.createdAt > project.createdAt &&
      piece.isoFittings.isEmpty;
}

/// Numeracja kontynuuje konwencję dziennika w tym projekcie. Jeśli istnieją
/// wpisy ze skanera, uwzględnij wyłącznie ręcznie dodane odcinki CUT.
FitterJournalPlan planJournalFromCut(
  CutImportProject data, {
  required Iterable<WeldEntry> existing,
  required String Function() newId,
  bool english = false,
}) {
  if (data.readError || data.segments.isEmpty) {
    return const FitterJournalPlan._(
        candidates: [], skippedDuplicates: 0, skippedIncomplete: 0);
  }
  final project = data.project;
  final name = (project.name?.trim().isNotEmpty ?? false)
      ? project.name!.trim()
      : (project.identity.lineNo ?? project.identity.isoNo ?? 'CUT');
  final nameKey = name.toLowerCase();
  // Deletion frees the physical slot, never the number in the audit trail.
  // Entries linked before a rename still belong to this project's series.
  final numbering = <WeldEntry>[];
  final live = <WeldEntry>[];
  for (final entry in existing) {
    if (entry.projectName.trim().toLowerCase() == nameKey) {
      numbering.add(entry);
    } else if (entry.projectId == project.id) {
      numbering.add(entry.copyWith(projectName: name));
    }
    if (entry.projectId == project.id && !entry.isDeleted) live.add(entry);
  }
  final fromScan = live.any((entry) => entry.cutSlot == 'scan');

  // A manually added replacement may reuse an old segment number.
  // New entries use the real segment ID. Pre-v46 rows have only a slot.
  final segments = {for (final s in data.segments) s.seqNo.toString(): s};
  final takenSlots = <(String?, String)>{};
  for (final entry in live) {
    if (entry.cutSlot != null) {
      takenSlots.add((entry.cutSegmentId, entry.cutSlot!));
    }
  }
  final imported = importWeldsFromCutProject(
    data,
    options: english
        ? const CutImportOptions()
        : const CutImportOptions(startTag: 'początek', endTag: 'koniec'),
  );
  final line = project.identity.lineNo ?? '';
  final drawing = project.identity.isoNo ?? '';
  final rev = project.identity.isoRev ?? '';
  final material = project.materialGroup.trim();
  var nextNo = suggestNextWeldNo(numbering, projectName: name);
  final usedNos = {
    for (final entry in numbering) entry.weldNo.trim().toUpperCase(),
  };

  final toInsert = <WeldEntry>[];
  var duplicates = 0;
  var incomplete = 0;
  for (final weld in imported.welds) {
    if (!_journalable(weld)) {
      incomplete++;
      continue;
    }
    final slot = _slotOf(weld);
    final piece = segments[slot.split(':').first];
    if (fromScan && (piece == null || !_manualAddition(project, piece))) {
      duplicates++;
      continue;
    }
    final segmentId = piece?.id;
    if (takenSlots.contains((null, slot)) ||
        !takenSlots.add((segmentId, slot))) {
      duplicates++;
      continue;
    }
    while (usedNos.contains(nextNo.toUpperCase())) {
      final bumped = incrementWeldNo(nextNo);
      if (bumped == null) break;
      nextNo = bumped;
    }
    usedNos.add(nextNo.toUpperCase());
    final dn = dnFromOdMm(weld.odMm!);
    final joint = WeldJointType.values.contains(weld.jointType.trim().toUpperCase())
        ? weld.jointType.trim().toUpperCase()
        : '';
    toInsert.add(WeldEntry(
      id: newId(),
      weldNo: nextNo,
      projectName: name,
      projectId: project.id,
      cutSlot: slot,
      cutSegmentId: segmentId,
      pipeName: line,
      isoDrawing: drawing,
      isoRev: rev,
      jointType: joint,
      material: material,
      od: formatJournalMm(weld.odMm),
      headerOd: formatJournalMm(weld.headerOdMm),
      t: formatJournalMm(weld.wallMm),
      method: '',
      welder: '',
      date: '',
      notes: [
        weld.ref.trim(),
        if (dn != null) 'DN$dn',
        english ? 'From CUT route' : 'Z trasy CUT',
        if (project.scanOmissions case final skipped?)
          skipped.description(english: english, compact: true),
      ].where((part) => part.trim().isNotEmpty).join(' · '),
      status: WeldStatus.pending,
      weldType: '',
    ));
    nextNo = incrementWeldNo(nextNo) ?? nextNo;
  }
  return FitterJournalPlan._(
    candidates: List.unmodifiable(toInsert),
    unknownOrigins: List.unmodifiable(live.where((e) => e.unknownCutOrigin)),
    skippedDuplicates: duplicates,
    skippedIncomplete: incomplete,
    english: english,
    sourceStamp: toInsert.isEmpty ? null : cutPreviewStamp(data),
  );
}

/// Plan dziennika ze skanu — ta sama funkcja co zapis „ze spoinami”.
WeldJournalImport planJournalFromScan({
  required AiScanResult scan,
  required List<PlannedWeld> welds,
  required String projectId,
  required String projectName,
  required Set<String> savedSegmentIds,
  required Iterable<WeldEntry> existing,
  required String Function() newId,
  ProjectIdentity? identity,
  Map<String, String> spoolLabels = const {},
  List<String> excluded = const [],
}) =>
    weldJournalEntries(
      welds: welds,
      excluded: excluded,
      scan: scan,
      projectId: projectId,
      projectName: projectName,
      savedSegmentIds: savedSegmentIds,
      existing: existing,
      newId: newId,
      spoolLabels: spoolLabels,
      identity: identity,
    );

Future<CutImportProject?> loadCutProjectForHandover(String projectId) async {
  for (final project in await loadCutProjectsForImport()) {
    if (project.project.id == projectId) return project;
  }
  return null;
}

Future<FitterQuoteHandover?> persistQuoteHandover(
  FitterQuoteHandover draft, {
  WeldQuoteDao? dao,
}) async {
  if (draft.reused || draft.isEmpty) return draft;
  final quotes = dao ?? WeldQuoteDao();
  final number = draft.quote.number.trim().isEmpty
      ? await quotes.nextNumber(DateTime.now())
      : draft.quote.number;
  final saved = await quotes.save(draft.quote.copyWith(number: number));
  return FitterQuoteHandover(
    quote: saved,
    weldCount: draft.weldCount,
    skippedCount: draft.skippedCount,
    jointCount: draft.jointCount,
  );
}

Future<FitterJournalPlan> persistJournalPlan(
  FitterJournalPlan plan, {
  WeldJournalDao? dao,
  LocalRecordOwner? expectedOwner,
}) async {
  if (plan.requiresReview) throw StateError('Review older welds first');
  if (plan.toInsert.isEmpty) return plan;
  final journal = dao ?? WeldJournalDao();
  final projectId = plan.toInsert.first.projectId;
  if (projectId == null) throw const CutJournalChanged();
  await journal.insertCutBatch(
    plan.toInsert,
    expectedOwner: expectedOwner,
    validate: (txn, owner, existing) async {
      final source = await readCutProjectInTransaction(txn, owner, projectId);
      if (source == null) throw const CutJournalChanged();
      // Reuse the planner's rules for scanner imports, old slots, replacement
      // pipes and numbering. A different outcome requires a fresh review.
      var index = 0;
      final live = planJournalFromCut(
        source,
        existing: existing,
        english: plan.english,
        newId: () {
          if (index >= plan.candidates.length) throw const CutJournalChanged();
          return plan.candidates[index++].id;
        },
      );
      if (live.sourceStamp != plan.sourceStamp ||
          live.candidates.length != plan.candidates.length ||
          live.unknownOrigins.length != plan.unknownOrigins.length ||
          live.skippedDuplicates != plan.skippedDuplicates ||
          live.skippedIncomplete != plan.skippedIncomplete) {
        throw const CutJournalChanged();
      }
      final reviewed = {for (final e in plan.unknownOrigins) e.id: e};
      for (final entry in live.unknownOrigins) {
        if (!mapEquals(entry.toRow(), reviewed[entry.id]?.toRow())) {
          throw const CutJournalChanged();
        }
      }
      for (var i = 0; i < live.candidates.length; i++) {
        if (!mapEquals(
            live.candidates[i].toRow(), plan.candidates[i].toRow())) {
          throw const CutJournalChanged();
        }
      }
    },
  );
  return plan;
}
