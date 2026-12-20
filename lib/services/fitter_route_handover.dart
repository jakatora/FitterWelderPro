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

import 'package:uuid/uuid.dart';

import '../data/pipe_schedules.dart';
import '../database/iso_scan_dao.dart';
import '../database/weld_journal_dao.dart';
import '../database/weld_quote_dao.dart';
import '../domain/quotes/quote_calculator.dart';
import '../domain/quotes/quote_import.dart';
import '../domain/quotes/weld_quote.dart';
import '../domain/weld_journal/weld_entry.dart';
import '../domain/weld_journal/weld_numbering.dart';
import '../models/project.dart';
import 'cut_quote_import.dart';
import 'iso_scanner_ai.dart';
import 'quote_settings.dart';
import 'scan_outputs.dart';
import 'scan_quote_import.dart';

/// Znacznik w uwagach wpisu dziennika — ponowny import tej samej trasy
/// pomija slot, który już jest w dzienniku tego projektu.
const String kCutJournalSlotPrefix = 'CUT-SLOT:';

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

/// Plan wstępnych wpisów dziennika z projektu CUT.
class FitterJournalPlan {
  const FitterJournalPlan({
    required this.toInsert,
    required this.skippedDuplicates,
    required this.skippedIncomplete,
  });

  final List<WeldEntry> toInsert;
  final int skippedDuplicates;
  final int skippedIncomplete;

  int get added => toInsert.length;
  int get skipped => skippedDuplicates + skippedIncomplete;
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

String cutJournalSlotNote(String projectId, String slot) =>
    '$kCutJournalSlotPrefix$projectId:$slot';

String? cutJournalSlotOf(WeldEntry entry) {
  for (final part in entry.notes.split('·')) {
    final text = part.trim();
    if (text.startsWith(kCutJournalSlotPrefix)) {
      return text.substring(kCutJournalSlotPrefix.length);
    }
  }
  return null;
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

bool _journalable(ImportWeld weld) {
  if (weld.skip == ImportSkipReason.openPort ||
      weld.skip == ImportSkipReason.repeatedNumber ||
      weld.skip == ImportSkipReason.noSize ||
      weld.skip == ImportSkipReason.badSize) {
    return false;
  }
  return _finiteSize(weld.odMm, weld.wallMm);
}

String _slotOf(ImportWeld weld) {
  final slot = weld.cutSlot?.trim() ?? '';
  if (slot.isNotEmpty) return slot;
  return 'ref:${weld.ref.trim()}';
}

/// Wstępne wpisy dziennika z projektu CUT. Numeracja kontynuuje konwencję
/// dziennika (`W-001`…) w tym projekcie. Ponowny import pomija sloty już
/// zapisane oraz projekt, który ma już spoiny ze skanu ISO.
FitterJournalPlan planJournalFromCut(
  CutImportProject data, {
  required Iterable<WeldEntry> existing,
  required String Function() newId,
}) {
  if (data.readError || data.segments.isEmpty) {
    return const FitterJournalPlan(
        toInsert: [], skippedDuplicates: 0, skippedIncomplete: 0);
  }
  final project = data.project;
  final live = [
    for (final entry in existing)
      if (!entry.isDeleted) entry,
  ];
  final fromScan = live.any((entry) =>
      entry.projectId == project.id &&
      entry.notes.toLowerCase().contains('ze skanu iso'));
  if (fromScan) {
    final imported = importWeldsFromCutProject(data);
    final countable = imported.welds.where(_journalable).length;
    return FitterJournalPlan(
      toInsert: const [],
      skippedDuplicates: countable,
      skippedIncomplete: imported.welds.length - countable,
    );
  }

  final takenSlots = <String>{
    for (final entry in live)
      if (entry.projectId == project.id)
        if (cutJournalSlotOf(entry) case final slot?) slot,
  };
  final imported = importWeldsFromCutProject(data);
  final name = (project.name?.trim().isNotEmpty ?? false)
      ? project.name!.trim()
      : (project.identity.lineNo ?? project.identity.isoNo ?? 'CUT');
  final line = project.identity.lineNo ?? '';
  final drawing = project.identity.isoNo ?? '';
  final rev = project.identity.isoRev ?? '';
  final material = project.materialGroup.trim();
  var nextNo = suggestNextWeldNo(live, projectName: name);
  final usedNos = {
    for (final entry in live)
      if (entry.projectName.trim().toLowerCase() == name.toLowerCase())
        entry.weldNo.trim().toUpperCase(),
  };

  final toInsert = <WeldEntry>[];
  var duplicates = 0;
  var incomplete = 0;
  for (final weld in imported.welds) {
    if (!_journalable(weld)) {
      incomplete++;
      continue;
    }
    final slot = '${project.id}:${_slotOf(weld)}';
    if (!takenSlots.add(slot)) {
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
        'Z trasy CUT',
        if (dn != null) 'DN$dn',
        weld.ref.trim(),
        cutJournalSlotNote(project.id, _slotOf(weld)),
      ].where((part) => part.trim().isNotEmpty).join(' · '),
      status: WeldStatus.pending,
      weldType: '',
    ));
    nextNo = incrementWeldNo(nextNo) ?? nextNo;
  }
  return FitterJournalPlan(
    toInsert: List.unmodifiable(toInsert),
    skippedDuplicates: duplicates,
    skippedIncomplete: incomplete,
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
}) async {
  if (plan.toInsert.isEmpty) return plan;
  final journal = dao ?? WeldJournalDao();
  for (final entry in plan.toInsert) {
    await journal.insert(entry);
  }
  return plan;
}
