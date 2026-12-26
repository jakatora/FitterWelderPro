// „Importuj spoiny" — pełnoekranowe okno z zakładki „Spoiny" wyceny: źródło
// (zapisany skan izometryku, dziennik spoin albo projekt CUT) → wybór
// skanu, projektu / pakietu albo projektu CUT → PODGLĄD zgrupowanych pozycji
// → „Dodaj do wyceny". Okno tylko zwraca pozycje; dodaje je zakładka
// (onUpdate, od aktualnej wyceny). Grupowanie i mapowanie:
// domain/quotes/quote_import.dart; spoiny projektu CUT (reguły liczenia):
// services/cut_quote_import.dart.

import 'dart:convert';

import '../../widgets/account_session_popup.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/scan_import_notice.dart';
import '../../widgets/workspace_body.dart';
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import 'package:uuid/uuid.dart';

import '../../database/iso_scan_dao.dart';
import '../../database/weld_journal_dao.dart';
import '../../domain/quotes/quote_import.dart';
import '../../domain/quotes/iso_issue.dart';
import '../../domain/weld_journal/weld_numbering.dart' show compareWeldNos;
import '../../domain/quotes/quote_calculator.dart' show formatQuoteInput;
import '../../domain/quotes/quote_labels.dart';
import '../../domain/quotes/weld_geometry.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../models/scan_sheet.dart';
import '../../screens/iso_scan_archive.dart' show StoredIsoReading;
import '../../services/cut_quote_import.dart';
import '../../services/iso_scanner_ai.dart';
import '../../services/scan_quote_import.dart';
import '../../services/scan_weld_numbers.dart';
import '../../services/scan_to_project.dart' show scanMaterialForReview;
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import 'quote_widgets.dart';

/// Otwiera import dla [quote]; zwraca pozycje do dodania albo null.
Future<List<QuoteJoint>?> showQuoteImport(
  BuildContext context, {
  required WeldQuote quote,
  IsoScanDao? scanDao,
  WeldJournalDao? journalDao,
  Future<List<CutImportProject>> Function()? loadCutProjects,
}) =>
    Navigator.of(context).push<List<QuoteJoint>>(ownerBoundPageRoute(
      fullscreenDialog: true,
      builder: (_) => QuoteImportSheet(
        quote: quote,
        scanDao: scanDao,
        journalDao: journalDao,
        loadCutProjects: loadCutProjects,
      ),
    ));

enum _Stage { source, scans, journal, cut, preview }

class _ScanItem {
  final IsoScanRecord record;
  final AiScanResult? scan;
  final String label;
  final List<ScanJournalSource> journals;
  final ScanNumberDraft numbers;
  final ScanWeldNumbers? edits;
  final ScanCutDraft review;
  final StoredIsoReading? archived;
  const _ScanItem(this.record, this.scan, this.label, this.journals,
      this.numbers, this.edits, this.review, this.archived);
}

String _journalRevision(ScanJournalSource source) => jsonEncode([
      source.projectId, source.name, source.createdAt,
      source.page?.label, source.page?.edited,
      for (final w in source.entries)
        [w.id, w.weldNo, w.jointType, w.od, w.t, w.headerOd, w.position, w.shopField,
          w.isoDrawing, w.isoRev, w.spool, w.material, w.method, w.pipeName,
          w.projectName, w.testPackage]
    ]);

class _ScanChoice {
  final _ScanItem item;
  final ScanJournalSource? journal;
  final bool reviewed;
  final ScanQuoteUsage usage;

  _ScanChoice(this.item, this.journal, this.reviewed, WeldQuote quote)
      : usage = ScanQuoteUsage(item.numbers.sheet,
            scanPricingRevision(item.numbers, journal: journal, reviewed: reviewed), quote);

  bool matches(ScanQuoteSource fresh) {
    if (!item.review.sameVersion(fresh.review) ||
        item.record.projectRef != fresh.record.projectRef ||
        item.record.name != fresh.record.name) {
      return false;
    }
    final chosen = journal;
    if (chosen == null) {
      if (item.numbers.revision != fresh.numbers.revision) return false;
      // If corrections appeared in the meantime, offer the choice again.
      return jsonEncode(item.journals.map(_journalRevision).toList()) ==
          jsonEncode(fresh.journals.map(_journalRevision).toList());
    }
    final current = fresh.journals
        .where((j) => j.projectId == chosen.projectId).singleOrNull;
    return current != null && _journalRevision(chosen) == _journalRevision(current);
  }
}

/// Projekt CUT na liście: spoiny do wyceny i do sprawdzenia przy typach
/// kołnierzy / zaworów jeszcze niewybranych. [broken] — uszkodzone dane
/// (odcinki nie do odczytu albo nie do policzenia): na liście, nieaktywny.
class _CutItem {
  final CutImportProject data;
  final int weldCount;
  final int checkCount;
  final bool broken;
  final CutQuoteReview? review;
  const _CutItem(this.data, this.weldCount, this.checkCount,
      {this.broken = false, this.review});
}

/// Wartość listy pakietów „wszystkie" (null w liście rozwijanej bywa
/// mylony z „nic nie wybrano").
const String _kAllPackages = '\u0000all';

class QuoteImportSheet extends StatefulWidget {
  /// Wycena, do której idą pozycje — warunki pracy (domyślna pozycja) i
  /// materiał (schedule w etykiecie rozmiaru).
  final WeldQuote quote;

  /// Do testów; domyślnie zwykłe DAO.
  final IsoScanDao? scanDao;
  final WeldJournalDao? journalDao;

  /// Do testów; domyślnie [loadCutProjectsForImport].
  final Future<List<CutImportProject>> Function()? loadCutProjects;

  const QuoteImportSheet({
    super.key,
    required this.quote,
    this.scanDao,
    this.journalDao,
    this.loadCutProjects,
  });

  @override
  State<QuoteImportSheet> createState() => _QuoteImportSheetState();
}

class _QuoteImportSheetState extends State<QuoteImportSheet> {
  late final IsoScanDao _scanDao = widget.scanDao ?? IsoScanDao();
  late final WeldJournalDao _journalDao = widget.journalDao ?? WeldJournalDao();

  _Stage _stage = _Stage.source;
  int _loadGeneration = 0;
  bool _loading = false;
  String? _error;

  List<_ScanItem> _scans = const [];
  _ScanChoice? _scan;

  List<JournalPricingSource> _journal = const [];
  JournalPricingSource? _journalSource;
  ScanQuoteUsage? _journalUsage;
  int _excludedJournalRows = 0;
  ScanQuoteUsage? get _usage =>
      _stage == _Stage.journal ? _journalUsage : _scan?.usage;

  List<String> get _journalNames {
    final names = _journal.map((p) => p.name).toSet().toList()
      ..sort((a, b) => a.isEmpty ? (b.isEmpty ? 0 : 1)
          : b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase()));
    return names;
  }

  List<JournalPricingSource> get _variants =>
      _journal.where((s) => s.name == _project).toList();

  void _selectJournalProject(String? name) {
    _project = name;
    _batch = null;
    _package = null;
    _journalSource = _variants.singleOrNull;
    _recomputeJournal();
  }
  String? _project;
  String? _package;
  bool _onlyOpen = false;
  JournalBatch? _batch;
  JournalImportBatches? _batches;

  List<_CutItem> _cutProjects = const [];
  _CutItem? _cut;
  CutProjectWelds? _cutWelds;
  bool _checkedRevision = false;
  CutEndJoint _flanges = CutEndJoint.unknown;
  CutEndJoint _valves = CutEndJoint.unknown;

  QuoteImportPlan? _plan;
  String _label = '';
  Set<String> _selected = {};
  final Map<String, WeldPosition> _positions = {};

  WeldPosition get _defaultPosition => defaultImportPosition(widget.quote.site);

  bool get _stainless =>
      widget.quote.material == QuoteMaterial.stainless ||
      widget.quote.material == QuoteMaterial.duplex;

  bool get _en => context.language == AppLanguage.en;

  // ─── Źródła ───────────────────────────────────────────────────────────────

  Future<void> _openScans() async {
    final generation = ++_loadGeneration;
    setState(() {
      _stage = _Stage.scans;
      _loading = true;
      _error = null;
    });
    try {
      final rows = await _scanDao.quoteSources();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _scans = [for (final r in rows) _scanItem(r)];
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = context.tr(
            pl: 'Nie udało się odczytać zapisanych skanów.',
            en: 'Could not read the stored scans.');
      });
    }
  }

  _ScanItem _scanItem(ScanQuoteSource source) {
    final r = source.record;
    final env = r.envelope;
    AiScanResult? scan;
    if (env != null) {
      try {
        scan = AiScanResult.fromEnvelope(env);
      } catch (_) {
        // Uszkodzony odczyt — na liście, ale nie do otwarcia.
      }
    }
    final label = scan == null
        ? (r.name ?? '')
        : scanImportLabel(scan, fallbackName: r.name);
    ScanWeldNumbers? edits;
    if (scan != null && source.numbers.hasEdits) {
      try {
        edits = reviewedScanMarks(scan, source.numbers);
      } catch (_) {
        // Keep the original and independent project journals accessible.
      }
    }
    return _ScanItem(r, scan, label, source.journals, source.numbers, edits,
        source.review, scan == null ? null : StoredIsoReading.fromDraft(r, source.review));
  }

  void _pickScan(_ScanItem item, {ScanJournalSource? journal, bool reviewed = false}) {
    _batch = null;
    _batches = null;
    final choice = _ScanChoice(item, journal, reviewed, widget.quote);
    final scan = item.scan;
    QuoteImportPlan? plan;
    _excludedJournalRows = 0;
    if (journal != null) {
      final review = JournalReview(
          choice.usage.remaining(uniqueScanWelds(journal.entries.map((w) =>
              importWeldFromJournal(w, linkedScan: true)))), widget.quote);
      _excludedJournalRows = review.excluded;
      _batches = JournalImportBatches(review.remaining,
          defaultPosition: _defaultPosition, stainless: _stainless);
      plan = _batches!.all;
    } else if (scan != null) {
      try {
        final welds = reviewed ? importReviewedWelds(scan, item.edits!) : importWeldsFromScan(scan);
        plan = planQuoteImport(choice.usage.remaining(welds),
            defaultPosition: _defaultPosition, stainless: _stainless);
      } catch (_) {
        plan = null;
      }
    }
    if (plan == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Tego odczytu nie da się otworzyć.',
              en: 'This reading cannot be opened.')),
        ));
      return;
    }
    final label = item.label.isNotEmpty
        ? item.label
        : context.tr(
            pl: 'Skan ISO ${_date(item.record.createdAt)}',
            en: 'ISO scan ${_date(item.record.createdAt)}');
    setState(() {
      _scan = choice;
      _stage = _Stage.preview;
      _setPlan(plan!, journal == null || journal.name.trim().isEmpty
          ? label : journal.name.trim());
    });
  }

  Future<void> _openJournal() async {
    final retry = _stage == _Stage.journal && _error != null;
    final generation = ++_loadGeneration;
    setState(() {
      _stage = _Stage.journal;
      _loading = true;
      _error = null;
      _plan = null;
    });
    try {
      final sources = await _journalDao.pricingSources();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _journal = sources;
        _loading = false;
        // Never substitute an unrelated project after a stale preview.
        final name = _journalNames.singleOrNull;
        _selectJournalProject(retry && sources.length == 1 ? null : name);
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = context.tr(
            pl: 'Nie udało się odczytać dziennika spoin.',
            en: 'Could not read the weld journal.');
      });
    }
  }

  /// Bez setState — wołane z setState.
  void _recomputeJournal() {
    final source = _journalSource;
    _journalUsage = null;
    if (source == null) {
      _plan = null;
      return;
    }
    final filter = JournalImportFilter(testPackage: _package, onlyOpen: _onlyOpen);
    final welds = journalPricingWelds(source, filter);
    final usage = ScanQuoteUsage.forJournal(source, widget.quote);
    _journalUsage = usage;
    final review = JournalReview(usage?.remaining(welds) ?? welds, widget.quote);
    _excludedJournalRows = review.excluded;
    _batches = JournalImportBatches(review.remaining,
        defaultPosition: _defaultPosition, stainless: _stainless);
    final plan = _batches!.planFor(_batch);
    final label = journalImportLabel(JournalImportFilter(
        project: source.name, testPackage: _package));
    _setPlan(plan, label.isNotEmpty
        ? label : context.tr(pl: 'Dziennik spoin', en: 'Weld journal'));
  }

  Future<void> _openCut() async {
    final generation = ++_loadGeneration;
    setState(() {
      _stage = _Stage.cut;
      _loading = true;
      _error = null;
      _plan = null;
    });
    try {
      final list = await (widget.loadCutProjects ?? loadCutProjectsForImport)();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _cutProjects = [for (final p in list) _cutItem(p)];
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = context.tr(
            pl: 'Nie udało się odczytać projektów CUT.',
            en: 'Could not read the CUT projects.');
      });
    }
  }

  bool _cutStainless(CutImportProject p) =>
      _stainless || cutProjectIsStainless(p.project);

  _CutItem _cutItem(CutImportProject p) {
    if (p.readError) return _CutItem(p, 0, 0, broken: true);
    try {
      if (!p.project.gapMm.isFinite || p.project.gapMm < 0 || p.project.gapMm > 50) {
        return _CutItem(p, 0, 0, broken:true);
      }
      final review = CutQuoteReview(p,widget.quote);
      final plan = planQuoteImport(review.remaining(importWeldsFromCutProject(p)),
          defaultPosition: _defaultPosition, stainless: _cutStainless(p));
      return _CutItem(p, plan.weldCount, plan.skippedCount, review:review);
    } catch (_) {
      // Dane, których nie da się policzyć — na liście, ale nie do otwarcia.
      return _CutItem(p, 0, 0, broken: true);
    }
  }

  void _pickCut(_CutItem item) {
    if (item.broken) return;
    setState(() {
      _cut = item;
      _checkedRevision = false;
      _flanges = CutEndJoint.unknown;
      _valves = CutEndJoint.unknown;
      _stage = _Stage.preview;
      _recomputeCut(keepSelection: false);
    });
  }

  /// Bez setState — wołane z setState. Zmiana typu kołnierzy / zaworów
  /// zostawia odznaczone grupy i zmienione pozycje.
  void _recomputeCut({bool keepSelection = true}) {
    final item = _cut;
    if (item == null) return;
    final res = importWeldsFromCutProject(
      item.data,
      options: CutImportOptions(
        flanges: _flanges,
        valves: _valves,
        startTag: context.tr(pl: 'pocz.', en: 'start'),
        endTag: context.tr(pl: 'kon.', en: 'end'),
      ),
    );
    _cutWelds = res;
    final plan = planQuoteImport(item.review!.remaining(res),
        defaultPosition: _defaultPosition, stainless: _cutStainless(item.data));
    final label = cutImportLabel(item.data.project, english: _en);
    _setPlan(
      plan,
      label.isNotEmpty
          ? label
          : context.tr(
              pl: 'Projekt CUT ${_date(item.data.project.createdAt)}',
              en: 'CUT project ${_date(item.data.project.createdAt)}'),
      keepSelection: keepSelection,
    );
  }

  /// Bez setState — wołane z setState. Nowy podgląd: wszystko zaznaczone,
  /// pozycje jak z danych. [keepSelection] — ten sam podgląd przeliczony:
  /// odznaczone grupy zostają odznaczone, nowe grupy są zaznaczone.
  void _setPlan(QuoteImportPlan plan, String label,
      {bool keepSelection = false}) {
    final old = _plan;
    _plan = plan;
    _label = label;
    if (keepSelection && old != null) {
      final oldKeys = {for (final g in old.groups) g.key};
      _selected = {
        for (final g in plan.groups)
          if (_selected.contains(g.key) || !oldKeys.contains(g.key)) g.key,
      };
      final keys = {for (final g in plan.groups) g.key};
      _positions.removeWhere((k, _) => !keys.contains(k));
    } else {
      _selected = {for (final g in plan.groups) g.key};
      _positions.clear();
    }
  }

  void _back() {
    _loadGeneration++;
    setState(() {
      _loading = false;
      _batches = null;
      _batch = null;
      switch (_stage) {
        case _Stage.source:
          break;
        case _Stage.scans:
        case _Stage.journal:
        case _Stage.cut:
          _stage = _Stage.source;
          _plan = null;
          _error = null;
        case _Stage.preview:
          _stage = _cut != null ? _Stage.cut : _Stage.scans;
          _plan = null;
          _scan = null;
          _cut = null;
          _cutWelds = null;
      }
    });
  }

  IsoIssue? _drawingOf(_ScanItem? item) {
    final title = item?.scan?.titleBlock;
    return IsoIssue.from(title?.drawingNumber, title?.revision);
  }

  IsoIssue? get _issue {
    final cut = _cut?.data.project;
    return cut == null
        ? _drawingOf(_scan?.item)
        : IsoIssue.from(cut.isoNo, cut.isoRev);
  }

  String? get _cutSheet => ScanNumberDraft.sheetFor(_cut?.data.project.scanRef);

  ScanSheetSnapshot? get _selectedPage {
    if (_stage == _Stage.journal) return _journalSource?.page;
    if (_scan?.journal case final source?) return source.page;
    if (_cut?.data.project case final project?) {
      if (project.printedSheet == null && !project.sheetEdited) return null;
      return (label: project.printedSheet, edited: project.sheetEdited);
    }
    final archive = _scan?.item.archived;
    if (archive == null || archive.invalidReview) return null;
    final label = archive.titleBlock.sheet;
    final original = _scan?.item.scan?.titleBlock.sheet;
    if (label == null && original == null) return null;
    return (label: label, edited: label != original);
  }

  Map<IsoComparison, IsoReviewMarks> _overlaps(QuoteImportPlan plan) =>
      reviewIsoImports(
        widget.quote,
        plan.groups.where((group) => _selected.contains(group.key)),
        sheet: _usage?.sheet ?? _cutSheet,
        cutProject: _cut?.data.project.id,
        issue: _issue,
        page: _selectedPage,
        archived: {
          for (final item in _scans)
            if (_drawingOf(item) case final issue?) item.numbers.sheet: issue,
        },
      );

  bool _reviewing = false;
  Future<void> _confirm() async {
    final plan = _plan;
    if (plan == null || _loading || _reviewing) return;
    final overlaps = _overlaps(plan);
    if (overlaps.isNotEmpty) {
      final currentQuote = widget.quote;
      _reviewing = true;
      try {
        final count = plan.groups
            .where((g) => _selected.contains(g.key))
            .fold<int>(0, (n, g) => n + g.count);
        final approved = await showOwnerBoundBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            builder: (ctx) => _IsoReviewSheet(overlaps, _weldCount(count)));
        if (!mounted ||
            approved != true ||
            !identical(plan, _plan) ||
            !identical(currentQuote, widget.quote)) {
          return;
        }
      } finally {
        _reviewing = false;
      }
    }
    final choice = _scan;
    final usage = _usage;
    if (_stage == _Stage.journal) {
      final source = _journalSource;
      if (source == null) return;
      final generation = ++_loadGeneration;
      setState(() => _loading = true);
      try {
        final sources = await _journalDao.pricingSources();
        if (!mounted || generation != _loadGeneration) return;
        final fresh = sources.where((s) => s.projectId == source.projectId &&
            s.name == source.name).singleOrNull;
        if (fresh == null || journalPreviewStamp(fresh) != journalPreviewStamp(source)) {
          throw StateError('Journal changed');
        }
      } catch (_) {
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _loading = false;
          _plan = null;
          _error = context.tr(
            pl: 'Dziennik zmienił się lub jest niedostępny. Wczytaj ponownie i sprawdź zakres spoin.',
            en: 'The journal changed or is unavailable. Reload it and check which welds are included.',
          );
        });
        return;
      }
    }
    if (choice != null) {
      final generation = ++_loadGeneration;
      setState(() => _loading = true);
      try {
        final fresh = await _scanDao.quoteSources(scanId: choice.item.record.id);
        if (!mounted || generation != _loadGeneration) return;
        if (fresh.length != 1 || !choice.matches(fresh.single)) {
          throw StateError('ISO changed');
        }
      } catch (_) {
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _loading = false;
          _stage = _Stage.scans;
          _scan = null;
          _plan = null;
          _error = context.tr(
            pl: 'Skan lub spoiny zmieniły się albo są niedostępne. Wczytaj dane ponownie i sprawdź podgląd.',
            en: 'The scan or welds changed or are unavailable. Reload the data and check the preview.',
          );
        });
        return;
      }
    }
    final item = _cut;
    if (item != null) {
      if (item.review!.changed && !_checkedRevision) return;
      final generation = ++_loadGeneration;
      setState(() => _loading = true);
      try {
        final id = item.data.project.id;
        final loader = widget.loadCutProjects;
        String? revision;
        if (loader == null) {
          revision = await readCutPreviewStamp(id);
        } else {
          final fresh = (await loader()).where((p) => p.project.id == id).singleOrNull;
          if (fresh != null && !fresh.readError) revision = cutPreviewStamp(fresh);
        }
        if (!mounted || generation != _loadGeneration) return;
        if (revision != cutPreviewStamp(item.data)) {
          throw StateError('CUT changed');
        }
      } catch (_) {
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _loading = false;
          _stage = _Stage.cut;
          _cut = null;
          _cutWelds = null;
          _plan = null;
          _error = context.tr(
            pl: 'Projekt CUT zmienił się lub jest niedostępny. Wczytaj dane ponownie i sprawdź spoiny.',
            en: 'The CUT project changed or is unavailable. Reload it and review the welds.',
          );
        });
        return;
      }
    }
    final joints = quoteJointsFromImport(
      issue: _issue,
      page: _selectedPage,
      cutSheet: _cutSheet,
      scan: usage == null ? null : (sheet: usage.sheet, revision: usage.revision),
      cut: item == null ? null : (project:item.data.project.id,
          revision:item.review!.revision, gap:item.data.project.gapMm),
      plan,
      selected: _selected,
      positions: _positions,
      label: _label,
      newId: () => const Uuid().v4(),
    );
    if (joints.isEmpty) return;
    Haptic.saved();
    Navigator.of(context).pop(joints);
  }

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  // ─── Widoki ───────────────────────────────────────────────────────────────

  String get _title => switch (_stage) {
        _Stage.source => context.tr(pl: 'Importuj spoiny', en: 'Import welds'),
        _Stage.scans =>
          context.tr(pl: 'Zapisane skany ISO', en: 'Stored ISO scans'),
        _Stage.journal => context.tr(pl: 'Dziennik spoin', en: 'Weld journal'),
        _Stage.cut => context.tr(pl: 'Projekty CUT', en: 'CUT projects'),
        _Stage.preview =>
          context.tr(pl: 'Podgląd importu', en: 'Import preview'),
      };

  Widget _sourceTile({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: context.calcCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: context.calcBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: context.calcArc.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(icon, color: context.calcArc),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15.5)),
                          const SizedBox(height: 2),
                          Text(subtitle,
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color: context.calcTextSec,
                                  height: 1.35)),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: context.calcTextMut),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  List<Widget> _sourceStage() => [
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Text(
            context.tr(
                pl: 'Spoiny, które masz już w aplikacji, trafią do wyceny jako '
                    'pozycje — zgrupowane po rodzaju złącza, wymiarze i '
                    'pozycji. Przed dodaniem zobaczysz podgląd i odznaczysz '
                    'to, co nie wchodzi.',
                en: 'Welds you already have in the app go into the quote as '
                    'items — grouped by joint type, size and position. You see '
                    'a preview first and untick what is not part of the job.'),
            style: TextStyle(color: context.calcTextSec, height: 1.45),
          ),
        ),
        _sourceTile(
          key: const ValueKey('import-source-scan'),
          icon: Icons.document_scanner_outlined,
          title: context.tr(pl: 'Skan izometryku', en: 'Isometric scan'),
          subtitle: context.tr(
              pl: 'Odczyt rysunku lub spoiny zapisane z niego w dzienniku.',
              en: 'The original reading or welds saved to the journal from this scan.'),
          onTap: _openScans,
        ),
        _sourceTile(
          key: const ValueKey('import-source-journal'),
          icon: Icons.menu_book_outlined,
          title: context.tr(pl: 'Dziennik spoin', en: 'Weld journal'),
          subtitle: context.tr(
              pl: 'Spoiny projektu albo pakietu testowego — np. wycena '
                  'dokończenia pakietu.',
              en: 'Welds of a project or a test package — e.g. a quote to '
                  'finish a package.'),
          onTap: _openJournal,
        ),
        _sourceTile(
          key: const ValueKey('import-source-cut'),
          icon: Icons.content_cut,
          title: context.tr(pl: 'Projekt CUT', en: 'CUT project'),
          subtitle: context.tr(
              pl: 'Trasa z listy cięć — spoina na każdym połączeniu '
                  'rura–kształtka, z wymiarem odcinka.',
              en: 'A route from the cut list — a weld at every '
                  'pipe-to-fitting joint, in the size of the pipe piece.'),
          onTap: _openCut,
        ),
      ];

  List<Widget> _cutStage() {
    if (_cutProjects.isEmpty) {
      return [
        Text(
          context.tr(
              pl: 'Nie ma projektów CUT. Zbuduj trasę z odcinków i kształtek '
                  'w module Lista cięć — projekt pojawi się tutaj.',
              en: 'There are no CUT projects. Build a route of pipe pieces '
                  'and fittings in the Cut list module — the project shows '
                  'up here.'),
          style: TextStyle(color: context.calcTextSec, height: 1.45),
        ),
      ];
    }
    return [
      QuoteSection(
        adaptToDark: true,
        title: context.tr(
            pl: 'Wybierz projekt (ostatnio zmieniane na górze)',
            en: 'Pick a project (last changed first)'),
        children: [
          for (final item in _cutProjects) _cutTile(item),
        ],
      ),
    ];
  }

  String? _page(String? label, bool edited) {
    if (label == null) {
      return edited ? context.tr(pl: 'Usunięto numer arkusza', en: 'Sheet number cleared') : null;
    }
    return edited
        ? context.tr(pl: 'Arkusz po korekcie · $label', en: 'Corrected sheet · $label')
        : context.tr(pl: 'Arkusz wg skanu · $label', en: 'Scanned sheet · $label');
  }

  String? _savedPage(ScanSheetSnapshot? page) =>
      page == null ? null : _page(page.label, page.edited);

  // The raw import still uses the original dimensions. A later archive
  // correction must never be shown as the page saved in a project.
  String? _scanPage(_ScanItem item, {ScanJournalSource? compare}) {
    final reading = item.archived;
    if (reading == null) return null;
    final original = item.scan!.titleBlock;
    final current = reading.titleBlock;
    if (compare?.page case final saved?) {
      if (!reading.invalidReview && saved.label == current.sheet &&
          current.sheet == original.sheet) {
        return null;
      }
    }
    final rows = [
      if (_page(original.sheet, false) case final value?) value,
      if (reading.invalidReview)
        context.tr(pl: 'Nie udało się odczytać korekt skanu.',
            en: 'Could not read corrections to the scan.')
      else if (current.sheet != original.sheet)
        _page(current.sheet, true)!,
    ];
    return rows.isEmpty ? null : rows.join('\n');
  }

  Widget _cutTile(_CutItem item) {
    final p = item.data.project;
    final name = p.name?.trim() ?? '';
    final title = name.isNotEmpty
        ? name
        : cutImportLabel(p, english: _en).isNotEmpty
            ? cutImportLabel(p, english: _en)
            : context.tr(pl: 'Projekt bez nazwy', en: 'Unnamed project');
    final empty = item.data.segments.isEmpty;
    return ListTile(
      key: ValueKey('import-cut-${p.id}'),
      contentPadding: EdgeInsets.zero,
      minVerticalPadding: 10,
      enabled: !empty && !item.broken,
      leading: Icon(Icons.content_cut, color: context.calcArc),
      title: Text(title),
      subtitle: Text(
        [
          if (_page(p.printedSheet, p.sheetEdited) case final value?) value,
          if (p.scanOmissions case final skipped?)
            skipped.description(english: _en, compact: true),
          _date(p.updatedAt),
          if(item.review?.changed == true)
            context.tr(pl:'zmiana w CUT', en:'CUT changed')
          else if(item.review?.used.isNotEmpty == true)
            context.tr(pl:'część lub całość w wycenie', en:'already in quote in part or in full'),
          if (item.broken)
            context.tr(
                pl: 'uszkodzone dane odcinków — nie do importu',
                en: 'damaged pipe-piece data — cannot be imported')
          else if (empty)
            context.tr(pl: 'brak odcinków', en: 'no pipe pieces')
          else ...[
            context.tr(
                pl: 'spoiny: ${item.weldCount}',
                en: 'welds: ${item.weldCount}'),
            if (item.checkCount > 0)
              context.tr(
                  pl: 'do sprawdzenia: ${item.checkCount}',
                  en: 'to check: ${item.checkCount}'),
          ],
        ].join('  ·  '),
        style: TextStyle(fontSize: 12, color: context.calcTextMut),
      ),
      trailing: Icon(Icons.chevron_right, color: context.calcTextMut),
      onTap: () => _pickCut(item),
    );
  }

  /// Nad podglądem projektu CUT: nazwa i data, zgodność materiału, wybór
  /// typu kołnierzy / zaworów (CUT go nie zapisuje).
  List<Widget> _cutPreviewHead() {
    final item = _cut;
    final res = _cutWelds;
    if (item == null || res == null) return const [];
    final p = item.data.project;
    final projectSs = cutProjectIsStainless(p);
    final material = widget.quote.material;
    final quoteSs = _stainless;
    final mismatch =
        projectSs != quoteSs || material == QuoteMaterial.aluminium;
    InputDecoration dec(String l) => InputDecoration(
        labelText: l, isDense: true, border: const OutlineInputBorder());
    return [
      if (p.scanOmissions case final skipped?) ...[
        ScanImportNotice(omissions: skipped),
        const SizedBox(height: 8),
      ],
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(
          [
            '$_label  ·  ${_date(p.updatedAt)}',
            if (_page(p.printedSheet, p.sheetEdited) case final value?) value,
          ].join('\n'),
          style: TextStyle(
              fontWeight: FontWeight.w700,
              color: context.calcTextSec,
              fontSize: 13),
        ),
      ),
      if (item.review!.changed)
        QuoteNotice(
          adaptToDark: true,
          key: const ValueKey('cut-revision-warning'),
          icon: Icons.warning_amber,
          text: context.tr(
            pl: 'Projekt CUT zmienił się. Sprawdź wcześniejsze pozycje, wymiary i liczbę spoin. Zachowano Twoje zmiany.',
            en: 'The CUT project changed. Check existing items, dimensions and weld counts. Your edits were kept.',
          ),
        ),
      if (item.review!.used.isNotEmpty)
        QuoteNotice(
          adaptToDark: true,
          key: const ValueKey('cut-already-in-quote'),
          icon: Icons.playlist_add_check,
          text: context.tr(
            pl: 'W wycenie są już spoiny z tego projektu (${item.review!.used.length}). Możesz dodać tylko pozostałe.',
            en: 'Welds already linked to this quote: ${item.review!.used.length}. Only remaining welds can be added.',
          ),
        ),
      if (item.review!.changed && (_plan?.groups.isNotEmpty ?? false))
        CheckboxListTile(
          key: const ValueKey('cut-reviewed'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.tr(pl:'Sprawdzono poprzednie pozycje', en:'I checked the existing items')),
          value: _checkedRevision,
          onChanged: (v) => setState(() => _checkedRevision = v == true),
        ),
      if (_plan?.groups.any((g) => g.kind == JointKind.pipeButt) ?? false)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(context.tr(
            pl: 'Szczelina spoin doczołowych z CUT: ${formatQuoteInput(p.gapMm, en: false)} mm',
            en: 'Butt weld root gap from CUT: ${formatQuoteInput(p.gapMm, en: true)} mm',
          )),
        ),
      if (mismatch)
        QuoteNotice(
          adaptToDark: true,
          key: const ValueKey('import-cut-material'),
          icon: Icons.science_outlined,
          text: context.tr(
              pl: 'Projekt CUT: ${projectSs ? 'stal nierdzewna (SS)' : 'stal '
                      'węglowa (CS)'}, a wycena: ${material.labelPl}. Stopiwo i '
                  'czas liczą się z materiału wyceny — sprawdź go.',
              en: 'CUT project: ${projectSs ? 'stainless steel (SS)' : 'carbon '
                      'steel (CS)'}, but the quote: ${material.labelEn}. Filler '
                  'metal and time follow the quote material — check it.'),
        ),
      if (res.flangeEnds > 0 || res.valveEnds > 0)
        QuoteSection(
          adaptToDark: true,
          key: const ValueKey('import-cut-joints'),
          title: context.tr(pl: 'Kołnierze i zawory', en: 'Flanges and valves'),
          subtitle: context.tr(
              pl: 'Projekt CUT nie zapisuje, jak są połączone z rurą. Wybierz '
                  '— bez wyboru ich spoiny trafią do sprawdzenia.',
              en: 'The CUT project does not store how they join the pipe. '
                  'Pick it — otherwise their welds go to the check list.'),
          children: [
            if (res.flangeEnds > 0)
              _jointChoice(
                key: const ValueKey('import-cut-flanges'),
                decoration: dec(context.tr(
                    pl: 'Kołnierze · złącza: ${res.flangeEnds}',
                    en: 'Flanges · joints: ${res.flangeEnds}')),
                value: _flanges,
                labels: {
                  CutEndJoint.unknown: context.tr(
                      pl: 'Nie wiem — do sprawdzenia',
                      en: 'Not sure — to check'),
                  CutEndJoint.butt: context.tr(
                      pl: 'Szyjkowe (WN) — doczołowa',
                      en: 'Weld neck (WN) — butt weld'),
                  CutEndJoint.fillet: context.tr(
                      pl: 'Płaskie (SO) / mufowe (SW) — pachwinowa',
                      en: 'Slip-on (SO) / socket (SW) — fillet weld'),
                  CutEndJoint.none: context.tr(
                      pl: 'Luźne / gwintowane — bez spoiny',
                      en: 'Lap-joint / threaded — no weld'),
                },
                onChanged: (v) => setState(() {
                  _flanges = v;
                  _recomputeCut();
                }),
              ),
            if (res.flangeEnds > 0 && res.valveEnds > 0)
              const SizedBox(height: 12),
            if (res.valveEnds > 0)
              _jointChoice(
                key: const ValueKey('import-cut-valves'),
                decoration: dec(context.tr(
                    pl: 'Zawory · złącza: ${res.valveEnds}',
                    en: 'Valves · joints: ${res.valveEnds}')),
                value: _valves,
                labels: {
                  CutEndJoint.unknown: context.tr(
                      pl: 'Nie wiem — do sprawdzenia',
                      en: 'Not sure — to check'),
                  CutEndJoint.butt: context.tr(
                      pl: 'Do wspawania (BW) — doczołowa',
                      en: 'Butt-weld ends (BW) — butt weld'),
                  CutEndJoint.fillet: context.tr(
                      pl: 'Mufowe (SW) — pachwinowa',
                      en: 'Socket-weld (SW) — fillet weld'),
                  CutEndJoint.none: context.tr(
                      pl: 'Kołnierzowe / gwintowane — bez spoiny',
                      en: 'Flanged / threaded — no weld'),
                },
                onChanged: (v) => setState(() {
                  _valves = v;
                  _recomputeCut();
                }),
              ),
          ],
        ),
    ];
  }

  Widget _jointChoice({
    required Key key,
    required InputDecoration decoration,
    required CutEndJoint value,
    required Map<CutEndJoint, String> labels,
    required ValueChanged<CutEndJoint> onChanged,
  }) =>
      DropdownButtonFormField<CutEndJoint>(
        key: key,
        initialValue: value,
        isExpanded: true,
        itemHeight: null,
        decoration: decoration,
        selectedItemBuilder: (_) => [
          for (final j in CutEndJoint.values)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(switch (j) {
                CutEndJoint.unknown =>
                  context.tr(pl: 'Do ustalenia', en: 'To check'),
                CutEndJoint.butt =>
                  context.tr(pl: 'Doczołowa', en: 'Butt weld'),
                CutEndJoint.fillet =>
                  context.tr(pl: 'Pachwinowa', en: 'Fillet weld'),
                CutEndJoint.none => context.tr(pl: 'Bez spoiny', en: 'No weld'),
              }),
            ),
        ],
        items: [
          for (final j in CutEndJoint.values)
            DropdownMenuItem(
              value: j,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(labels[j]!),
              ),
            ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );

  /// Pod podglądem projektu CUT: reguły liczenia spoin
  /// (services/cut_quote_import.dart).
  List<Widget> _cutAssumptions() {
    if (_cut == null) return const [];
    final rules = [
      context.tr(
          pl: 'Spoina na każdym końcu odcinka przy kształtce — tam, gdzie CUT '
              'odejmuje szczelinę spoiny. Wymiar: OD i ścianka tego odcinka.',
          en: 'A weld at every end of a pipe piece that meets a fitting — '
              'where CUT takes off the root gap. Size: OD and wall of that '
              'piece.'),
      context.tr(
          pl: 'Kolano, trójnik, redukcja — doczołowa (BW): trójnik to 3 '
              'spoiny, redukcja — 2 o różnych średnicach. Kształtka osiowa '
              'ze skanu bez typu — spoina jest, rodzaj przyjęty jako '
              'doczołowa.',
          en: 'Elbow, tee, reducer — butt weld (BW): a tee is 3 welds, a '
              'reducer 2 of different sizes. An axial fitting from a scan '
              'with no type — the weld is there, taken as a butt weld.'),
      context.tr(
          pl: 'Kołnierz: WN — doczołowa, SO / SW — pachwinowa, luźny / '
              'gwintowany — bez spoiny. Zawór: BW — doczołowa, SW — '
              'pachwinowa, kołnierzowy / gwintowany — bez spoiny. Bez '
              'wyboru — do sprawdzenia.',
          en: 'Flange: WN — butt weld, SO / SW — fillet weld, lap-joint / '
              'threaded — no weld. Valve: BW — butt weld, SW — fillet weld, '
              'flanged / threaded — no weld. Not picked — to check.'),
      context.tr(
          pl: 'Koniec kształtki bez odcinka rury po drugiej stronie — do '
              'sprawdzenia, nie do ceny. Dwie różne kształtki spawane wprost '
              'do siebie (np. kolano 90° z kolanem 45°) projekt pokazuje jako '
              'dwa wolne końce, choć to jedna spoina — ten licznik może być '
              'zawyżony.',
          en: 'A fitting end with no pipe piece on the other side — to check, '
              'not priced. Two different fittings welded straight together '
              '(e.g. 90° elbow to a 45° elbow) show up as two free ends though '
              'it is one weld — that count may be too high.'),
      context.tr(
          pl: 'Odcinek dłuższy niż sztanga — doczołowa rura–rura na każdy '
              'podział z listy cięć.',
          en: 'A piece longer than the stock bar — a pipe-to-pipe butt weld '
              'for every split on the cut list.'),
      context.tr(
          pl: 'Koniec otwarty — bez spoiny. Spoin rura–rura na końcach '
              'otwartych (np. montażowych) ani odgałęzień wspawanych bez '
              'trójnika (olet, króciec) projekt nie zapisuje — dodaj je '
              'ręcznie.',
          en: 'Open end — no weld. Pipe-to-pipe welds at open ends (e.g. '
              'field welds) and branches welded on without a tee (olet, '
              'set-on) are not in the project — add them by hand.'),
      context.tr(
          pl: 'Pozycja spawania — z wyceny (warsztat PA, obiekt PF); zmienisz '
              'ją przy grupie.',
          en: 'Welding position — from the quote (shop PA, field PF); change '
              'it on the group.'),
    ];
    return [
      QuoteSection(
        adaptToDark: true,
        key: const ValueKey('import-cut-assumptions'),
        title: context.tr(
            pl: 'Założenia liczenia spoin', en: 'How welds are counted'),
        children: [
          for (final r in rules)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ',
                      style:
                          TextStyle(color: context.calcTextSec, height: 1.4)),
                  Expanded(
                    child: Text(r,
                        style: TextStyle(
                            fontSize: 12.5,
                            color: context.calcTextSec,
                            height: 1.4)),
                  ),
                ],
              ),
            ),
        ],
      ),
    ];
  }

  String _batchLabel(JournalBatch batch) {
    final place = switch (batch.site) {
      ImportLocation.shop => context.tr(pl: 'Warsztat', en: 'Shop'),
      ImportLocation.field => context.tr(pl: 'Na obiekcie', en: 'Field'),
      ImportLocation.unknown => context.tr(pl: 'Brak miejsca', en: 'Location unknown'),
    };
    final grade = batch.grade.isEmpty
        ? context.tr(pl: 'brak materiału', en: 'material unknown')
        : batch.grade;
    return '$place · $grade';
  }

  Future<void> _chooseBatch(JournalImportBatches batches) async {
    final choices = batches.choices;
    final picked = await showOwnerBoundBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .8),
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 12),
            itemCount: choices.length + 2,
            itemBuilder: (_, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Text(ctx.tr(pl: 'Materiał i miejsce pracy', en: 'Material and work site'),
                      style: Theme.of(ctx).textTheme.titleLarge),
                );
              }
              final i = index - 2;
              final batch = i < 0 ? null : choices[i];
              final chosen = _batch == batch;
              return ListTile(
                key: ValueKey(i < 0 ? 'batch-all' : 'batch-option-$i'),
                leading: Icon(chosen ? Icons.radio_button_checked : Icons.radio_button_off),
                selected: chosen,
                title: Text(batch == null
                    ? ctx.tr(pl: 'Wszystkie spoiny', en: 'All welds')
                    : _batchLabel(batch)),
                subtitle: Text(_weldCount(batch == null ? batches.all.weldCount : batches.count(batch))),
                onTap: () => Navigator.pop(ctx, i),
              );
            },
          ),
        ),
      ),
    );
    if (!mounted || picked == null || !identical(batches, _batches)) return;
    final next = picked < 0 ? null : choices[picked];
    if (next == _batch) return;
    setState(() {
      // A geometry key may be shared by different welds. Only narrowing
      // from all rows guarantees a position override still applies.
      final narrowing = _batch == null;
      _batch = next;
      _setPlan(batches.planFor(next), _label, keepSelection: narrowing);
    });
  }

  Widget _batchPicker(JournalImportBatches batches) {
    final batch = _batch;
    final title = batch == null
        ? context.tr(pl: 'Wybierz materiał i miejsce', en: 'Filter by material and site')
        : _batchLabel(batch);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: OutlinedButton(
        key: const ValueKey('import-batch'),
        onPressed: () => _chooseBatch(batches),
        style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
        child: Row(children: [
          const Icon(Icons.filter_list),
          const SizedBox(width: 10),
          Expanded(child: Text(title)),
          const Icon(Icons.expand_more),
        ]),
      ),
    );
  }

  Widget _journalSettings(List<QuoteImportGroup> selected) {
    final materials = {for (final g in selected) ...g.journalMaterials};
    final unknown = materials.remove('');
    final field = selected.fold(0, (n, g) => n + g.fieldCount);
    final shop = selected.fold(0, (n, g) => n + g.shopCount);
    final noLocation = selected.fold(0, (n, g) => n + g.count) - shop - field;
    final site = widget.quote.site;
    final material = widget.quote.material;
    final grades = [
      ...materials.take(3),
      if (materials.length > 3) '+${materials.length - 3}',
      if (unknown) context.tr(pl: 'brak danych', en: 'unknown'),
    ].join(', ');
    final siteMismatch = (site == QuoteSite.shop && field > 0) ||
        (site == QuoteSite.field && shop > 0);
    return QuoteNotice(
      key: const ValueKey('import-journal-settings'),
      adaptToDark: true,
      icon: Icons.fact_check_outlined,
      text: [
        context.tr(pl: 'Dziennik · $grades', en: 'Journal · $grades'),
        if (siteMismatch || noLocation > 0)
          [
            if (field > 0) context.tr(pl: 'Na obiekcie · $field', en: 'Field · $field'),
            if (shop > 0) context.tr(pl: 'Warsztat · $shop', en: 'Shop · $shop'),
            if (noLocation > 0)
              context.tr(pl: 'Nie podano miejsca · $noLocation', en: 'Location unknown · $noLocation'),
          ].join('   '),
        context.tr(
            pl: 'Wycena · ${material.labelPl} · ${site.labelPl}',
            en: 'Quote · ${material.labelEn} · ${site.labelEn}'),
        context.tr(
            pl: 'Sprawdź materiał i miejsce pracy. Koszt i czas wynikają z ustawień wyceny.',
            en: 'Check the material and work site. Cost and time use the quote settings.'),
      ].join('\n'),
    );
  }

  Widget _compareScanMaterial(AiScanResult scan) {
    final material = scanMaterialForReview(scan);
    final quote = widget.quote.material;
    final label = material.text ?? context.tr(pl: 'brak danych', en: 'unknown');
    final needsCheck = material.group != quote.code;
    final comparison = context.tr(
      pl: 'Skan · $label\nWycena · ${quote.labelPl}',
      en: 'Scan · $label\nQuote · ${quote.labelEn}',
    );
    if (!needsCheck) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(comparison, style: TextStyle(color: context.calcTextSec)),
      );
    }
    return QuoteNotice(
      key: const ValueKey('import-scan-material'),
      adaptToDark: true,
      icon: Icons.science_outlined,
      text: [
        comparison,
        context.tr(
          pl: 'Sprawdź materiał. Koszt i czas zależą od ustawień wyceny.',
          en: 'Check the material. Cost and time use the quote settings.',
        ),
      ].join('\n'),
    );
  }

  String get _editedTitle => context.tr(
      pl: 'Poprawione numery', en: 'Edited weld numbers');

  String _editDetails(ScanWeldNumbers edits) {
    final skip = context.tr(pl: 'pominięto', en: 'skipped');
    return [
      for (final group in edits.groups)
        if (edits.choices[group.id] case final values?)
          '${group.mark} (×${values.length}) — ${values.map((n) => n ?? skip).join(' / ')}',
    ].join('\n');
  }

  Widget _linkedScan(_ScanItem item) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(item.label.isEmpty ? _date(item.record.createdAt) : item.label,
            style: TextStyle(color: context.calcTextSec, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text([
          _date(item.record.createdAt),
          if ((item.record.name ?? '').trim().isNotEmpty &&
              item.record.name!.trim() != item.label) item.record.name!.trim(),
        ].join(' · '), style: TextStyle(color: context.calcTextSec)),
        if (_scanPage(item) case final info?)
          Text(info, style: TextStyle(color: context.calcText, fontWeight: FontWeight.w600)),
        if (item.journals.isNotEmpty)
          Text(context.tr(
            pl: 'Wybierz jedno źródło. Dziennik zawiera wymiary zapisane w projekcie.',
            en: 'Choose one source. The journal uses dimensions saved in the project.'),
            style: TextStyle(color: context.calcTextSec)),
        for (final journal in item.journals)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: Material(
              color: context.calcArc.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('import-linked-${journal.projectId}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                minLeadingWidth: 0,
                horizontalTitleGap: 8,
                leading: Icon(Icons.menu_book_outlined, color: context.calcArc),
                title: Text(_projectName(journal.name),
                    style: TextStyle(color: context.calcArc, fontWeight: FontWeight.w800)),
                subtitle: Text([
                  context.tr(pl: 'Dziennik', en: 'Journal'),
                  if (_savedPage(journal.page) case final value?) value,
                  _weldCount(journal.entries.length),
                  _date(journal.createdAt),
                ].join(' · ')),
                trailing: Icon(Icons.chevron_right, color: context.calcArc),
                onTap: () => _pickScan(item, journal: journal),
              ),
            ),
          ),
        if (item.edits case final edits?)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Material(
              color: context.calcArc.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('import-reviewed-${item.record.id}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                minLeadingWidth: 0,
                horizontalTitleGap: 8,
                leading: Icon(Icons.fact_check_outlined, color: context.calcArc),
                title: Text(_editedTitle, style: TextStyle(
                    color: context.calcArc, fontWeight: FontWeight.w800)),
                subtitle: Text(_editDetails(edits), maxLines: 3, overflow: TextOverflow.ellipsis),
                trailing: Icon(Icons.chevron_right, color: context.calcArc),
                onTap: () => _pickScan(item, reviewed: true),
              ),
            ),
          )
        else if (item.numbers.hasEdits)
          QuoteNotice(
            adaptToDark: true,
            key: ValueKey('import-invalid-${item.record.id}'),
            icon: Icons.warning_amber,
            text: context.tr(
              pl: 'Nie udało się odtworzyć poprawek. Sprawdź numery w skanerze ISO.',
              en: 'Could not restore edits. Check the weld numbers in the ISO scanner.'),
          ),
        if (item.scan != null)
          OutlinedButton.icon(
            key: ValueKey('import-scan-${item.record.id}'),
            onPressed: () => _pickScan(item),
            icon: const Icon(Icons.history),
            label: Text(context.tr(
                pl: 'Odczyt bez poprawek', en: 'Original scan readings')),
          ),
      ]),
    );
  }

  List<Widget> _scanStage() {
    if (_scans.isEmpty) {
      return [
        Text(
          context.tr(
              pl: 'Nie ma zapisanych skanów. Zeskanuj izometryk w Skanerze '
                  'ISO — odczyt zapisze się sam i wróci tutaj.',
              en: 'There are no stored scans. Scan an isometric in the ISO '
                  'scanner — the reading is stored and shows up here.'),
          style: TextStyle(color: context.calcTextSec, height: 1.45),
        ),
      ];
    }
    return [
      QuoteSection(
        adaptToDark: true,
        title: context.tr(
            pl: 'Wybierz odczyt (najnowsze na górze)',
            en: 'Pick a reading (newest first)'),
        children: [
          for (final item in _scans)
            if (item.journals.isNotEmpty || (item.numbers.hasEdits && item.scan != null))
              _linkedScan(item)
            else
            ListTile(
              key: ValueKey('import-scan-${item.record.id}'),
              contentPadding: EdgeInsets.zero,
              minVerticalPadding: 10,
              enabled: item.scan != null,
              leading: Icon(Icons.history, color: context.calcArc),
              title: Text(item.label.isEmpty
                  ? context.tr(pl: 'Skan bez nazwy', en: 'Unnamed scan')
                  : item.label),
              subtitle: Text(
                [
                  if (_scanPage(item) case final value?) value,
                  _date(item.record.createdAt),
                  if ((item.record.name ?? '').trim().isNotEmpty &&
                      item.record.name!.trim() != item.label)
                    item.record.name!.trim(),
                  if (item.scan == null)
                    context.tr(pl: 'uszkodzony odczyt', en: 'damaged reading'),
                ].join('  ·  '),
                style: TextStyle(fontSize: 12, color: context.calcTextMut),
              ),
              trailing: Icon(Icons.chevron_right, color: context.calcTextMut),
              onTap: () => _pickScan(item),
            ),
        ],
      ),
    ];
  }

  String _projectName(String p) =>
      p.isEmpty ? context.tr(pl: '(bez projektu)', en: '(no project)') : p;

  Widget _journalChoice(JournalPricingSource source) {
    final chosen = source == _journalSource;
    final ink = chosen ? context.calcArc : context.calcText;
    final drawings = {
      for (final e in source.entries)
        if (e.isoDrawing.trim().isNotEmpty)
          [e.isoDrawing.trim(), if (e.isoRev.trim().isNotEmpty) 'rev ${e.isoRev.trim()}'].join(' '),
    };
    final sizes = {
      for (final e in source.entries)
        if (parseJournalDimensionMm(e.od) case final od?)
          [
            'Ø${formatQuoteInput(od, en: _en)}',
            if (parseJournalDimensionMm(e.t) case final wall?)
              formatQuoteInput(wall, en: _en),
          ].join(' × '),
    };
    String sample(Set<String> values) => [
      ...values.take(3),
      if (values.length > 3) '+${values.length - 3}',
    ].join(', ');
    final title = [
      if (source.projectId == null)
        context.tr(pl: 'Bez powiązania z CUT', en: 'No linked CUT project')
      else if (drawings.isNotEmpty) sample(drawings)
      else context.tr(pl: 'Projekt CUT', en: 'CUT project'),
      if (sizes.isNotEmpty) '${sample(sizes)} mm',
    ].join(' · ');
    final details = [
      if (_savedPage(source.page) case final value?) value,
      _weldCount(source.entries.length),
      if (source.createdAt case final date?) _date(date),
      sample(source.entries.map((e) => e.weldNo.trim())
          .where((n) => n.isNotEmpty).toSet()),
    ].where((part) => part.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: chosen ? context.calcArc.withValues(alpha: .09) : context.calcCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: chosen ? ink : context.calcBorder)),
        child: ListTile(
          key: ValueKey('journal-choice-${source.projectId ?? 'manual'}'),
          selected: chosen,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          minLeadingWidth: 0,
          horizontalTitleGap: 8,
          leading: Icon(chosen ? Icons.check_circle : Icons.radio_button_unchecked, color: ink),
          title: Text(title, style: TextStyle(color: ink, fontWeight: FontWeight.w700)),
          subtitle: Text(details, style: TextStyle(color: context.calcTextSec)),
          onTap: () => setState(() {
            if (chosen) return;
            _journalSource = source;
            _batch = null;
            _package = null;
            _recomputeJournal();
          }),
        ),
      ),
    );
  }

  List<Widget> _journalStage() {
    if (_journal.isEmpty) {
      return [
        Text(
          context.tr(
              pl: 'Dziennik spoin jest pusty. Spoiny trafiają do niego ręcznie '
                  'albo z mapy spoin skanu ISO.',
              en: 'The weld journal is empty. Welds get there by hand or from '
                  'the weld map of an ISO scan.'),
          style: TextStyle(color: context.calcTextSec, height: 1.45),
        ),
      ];
    }
    final projects = _journalNames;
    final source = _journalSource;
    final variants = _variants;
    final packages = source == null ? const <String>[] : journalImportPackages(source.entries);
    final counts = <String, int?>{};
    for (final p in _journal) {
      counts[p.name] = counts.containsKey(p.name) ? null : p.entries.length;
    }
    InputDecoration dec(String l) => InputDecoration(
        labelText: l, isDense: true, border: const OutlineInputBorder());
    return [
      QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Zakres z dziennika', en: 'Journal scope'),
        children: [
          DropdownButtonFormField<String>(
            key: const ValueKey('import-project'),
            initialValue: _project,
            hint: Text(context.tr(pl: 'Wybierz projekt', en: 'Choose a project'),
                overflow: TextOverflow.ellipsis),
            isExpanded: true,
            decoration: dec(context.tr(pl: 'Projekt', en: 'Project')),
            items: [
              for (final p in projects)
                DropdownMenuItem(
                  value: p,
                  child: Text(counts[p] == null ? _projectName(p) : '${_projectName(p)}  (${counts[p]})',
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => _selectJournalProject(v)),
          ),
          if (variants.length > 1) ...[
            const SizedBox(height: 12),
            Text(context.tr(
                pl: 'Kilka projektów ma tę samą nazwę. Wybierz jeden.',
                en: 'Several projects share this name. Choose one.'),
                style: TextStyle(color: context.calcText, fontWeight: FontWeight.w700)),
            for (final variant in variants) _journalChoice(variant),
          ],
          if (source != null) ...[
          if (variants.length == 1 && _savedPage(source.page) != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_savedPage(source.page)!,
                  style: TextStyle(color: context.calcText, fontWeight: FontWeight.w600)),
            ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            // Inny projekt = inna lista pakietów: pole zaczyna od nowa.
            key: ValueKey('import-package-${variants.length > 1 ? source.projectId ?? 'manual' : _project ?? ''}'),
            initialValue: _package ?? _kAllPackages,
            isExpanded: true,
            decoration:
                dec(context.tr(pl: 'Pakiet testowy', en: 'Test package')),
            items: [
              DropdownMenuItem(
                value: _kAllPackages,
                child: Text(
                    context.tr(pl: 'Wszystkie pakiety', en: 'All packages')),
              ),
              for (final p in packages)
                DropdownMenuItem(
                  value: p,
                  child: Text(
                      p.isEmpty
                          ? context.tr(pl: '(bez pakietu)', en: '(no package)')
                          : p,
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() {
              _package = (v == null || v == _kAllPackages) ? null : v;
              _recomputeJournal();
            }),
          ),
          SwitchListTile(
            key: const ValueKey('import-only-open'),
            contentPadding: EdgeInsets.zero,
            value: _onlyOpen,
            onChanged: (v) => setState(() {
              _onlyOpen = v;
              _recomputeJournal();
            }),
            title: Text(context.tr(
                pl: 'Tylko spoiny jeszcze niewykonane',
                en: 'Only welds not made yet')),
            subtitle: Text(
              context.tr(
                  pl: 'Bez daty spawania i bez stempla spawacza — np. wycena '
                      'dokończenia pakietu.',
                  en: 'No weld date and no welder stamp — e.g. a quote to '
                      'finish a package.'),
              style: TextStyle(fontSize: 12, color: context.calcTextMut),
            ),
          ),
          ],
        ],
      ),
      if (_plan != null) ..._previewStage(_plan!),
    ];
  }

  List<Widget> _previewStage(QuoteImportPlan plan) {
    final en = _en;
    final selectedGroups =
        plan.groups.where((g) => _selected.contains(g.key)).toList();
    final selectedWelds = selectedGroups.fold(0, (a, g) => a + g.count);
    final noSize =
        plan.skipped.where((s) => s.reason == ImportSkipReason.noSize).toList();
    final badSize = plan.skipped
        .where((s) => s.reason == ImportSkipReason.badSize)
        .toList();
    List<String> refsFor(ImportSkipReason r) => [
          for (final s in plan.skipped)
            if (s.reason == r) s.weld.ref,
        ];
    final journalUsed = _excludedJournalRows > 0 &&
        (_stage == _Stage.journal || _scan?.journal != null);
    final repeated = refsFor(ImportSkipReason.repeatedNumber);
    final branches = refsFor(ImportSkipReason.ambiguousBranch);
    final flanges = refsFor(ImportSkipReason.flangeType);
    final valves = refsFor(ImportSkipReason.valveEnds);
    final untyped = refsFor(ImportSkipReason.fittingType);
    final openPorts = refsFor(ImportSkipReason.openPort);
    final archiveInfo = _stage == _Stage.preview && _scan != null
        ? _scanPage(_scan!.item, compare: _scan!.journal)
        : null;
    return [
      if (_stage == _Stage.preview && _scan != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            [
              if (_scan!.journal != null)
                context.tr(pl: 'Dziennik spoin', en: 'Weld journal')
              else if (_scan!.reviewed)
                _editedTitle
              else
                context.tr(pl: 'Odczyt bez poprawek', en: 'Original scan readings'),
              _label,
              if (_savedPage(_scan!.journal?.page) case final value?) value,
              if (_scan!.journal != null && _scan!.item.label != _label)
                _scan!.item.label,
              _date(_scan!.journal?.createdAt ?? _scan!.item.record.createdAt),
            ].where((s) => s.isNotEmpty).join(' · '),
            style: TextStyle(
                fontWeight: FontWeight.w700,
                color: context.calcTextSec,
                fontSize: 13),
          ),
        ),
      if (archiveInfo != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text([
            if (_scan!.journal != null)
              context.tr(pl: 'Dla porównania w archiwum', en: 'Archive for comparison'),
            archiveInfo,
          ].join('\n'), style: TextStyle(color: context.calcTextSec)),
        ),
      if (_batches case final batches?
          when _batch != null || batches.choices.length > 1)
        _batchPicker(batches),
      if (selectedGroups.any((g) => g.journalRows.isNotEmpty))
        _journalSettings(selectedGroups)
      else if (plan.groups.isNotEmpty && _scan?.journal == null && _scan?.item.scan != null)
        _compareScanMaterial(_scan!.item.scan!),
      if (_scan?.reviewed == true)
        QuoteNotice(
          adaptToDark: true,
          key: const ValueKey('import-marks-details'),
          icon: Icons.fact_check_outlined,
          color: context.calcArc,
          text: [
            context.tr(pl: 'Wymiary ze skanu. Tylko numery po korekcie.',
                en: 'Original scan sizes with edited weld numbers.'),
            _editDetails(_scan!.item.edits!),
          ].join('\n'),
        ),
      if (_usage?.conflict == true)
        QuoteNotice(
          key: const ValueKey('import-scan-conflict'),
          adaptToDark: true,
          icon: Icons.warning_amber,
          text: context.tr(
            pl: 'Wycena zawiera ten arkusz z innego źródła lub sprzed zmiany. Sprawdź pozycje i usuń poprzedni import tego arkusza, zanim dodasz nowy.',
            en: 'This sheet is already priced from another source or version. Check and remove its previous items before importing a new version.'),
        )
      else if (_usage?.used.isNotEmpty == true)
        QuoteNotice(
          key: const ValueKey('import-scan-used'),
          adaptToDark: true,
          icon: Icons.check_circle_outline,
          color: context.calcArc,
          text: context.tr(
            pl: 'Pominięto spoiny już dodane z tego arkusza.',
            en: 'Welds already added from this sheet were excluded.'),
        ),
      if (journalUsed)
        QuoteNotice(
          key: const ValueKey('import-journal-used'),
          adaptToDark: true,
          icon: Icons.check_circle_outline,
          color: context.calcArc,
          text: context.tr(
            pl: 'Pominięto wpisy z dziennika już ujęte w wycenie ($_excludedJournalRows).',
            en: 'Journal entries already in this quote were skipped ($_excludedJournalRows).'),
        ),
      if (_batch != null && plan.groups.isEmpty)
        QuoteNotice(
          adaptToDark: true,
          key: const ValueKey('import-batch-empty'),
          text: context.tr(
            pl: 'Brak spoin dla tego materiału i miejsca. Zmień zakres lub filtry dziennika.',
            en: 'No welds for this material and location. Change the scope or journal filters.'),
        ),
      if (plan.isEmpty && (_usage?.conflict == true || _batch != null))
        const SizedBox.shrink()
      else if (plan.isEmpty && (journalUsed || (_cut?.review?.used.isNotEmpty ?? false) || _usage?.used.isNotEmpty == true))
        Text(context.tr(pl: 'Brak nowych spoin przy tym wyborze.', en: 'No new welds for this selection.'))
      else if (plan.isEmpty)
        QuoteNotice(
          adaptToDark: true,
          text: context.tr(
              pl: 'W tym źródle nie ma spoin.',
              en: 'There are no welds in this source.'),
        )
      else ...[
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            _cut != null && plan.groups.isEmpty
                ? context.tr(
                    pl: 'Brak nowych spoin gotowych do wyceny.',
                    en: 'No new welds are ready to quote.')
                : _scan != null && plan.groups.isEmpty
                ? context.tr(
                    pl: 'Brak spoin gotowych do wyceny.',
                    en: 'No welds are ready to quote.')
                : context.tr(
                pl: 'Zaznaczone: ${selectedGroups.length} z ${plan.groups.length} '
                    'pozycji ($selectedWelds z ${plan.weldCount} ${plan.weldCount == 1 ? 'spoiny' : 'spoin'}). Etykieta '
                    'pozycji: „$_label”.',
                en: 'Selected: ${selectedGroups.length} of ${plan.groups.length} '
                    '${plan.groups.length == 1 ? 'item' : 'items'} ($selectedWelds of ${plan.weldCount} ${plan.weldCount == 1 ? 'weld' : 'welds'}). Item '
                    'label: "$_label".'),
            key: const ValueKey('import-summary'),
            style: TextStyle(
                fontSize: 13, color: context.calcTextSec, height: 1.4),
          ),
        ),
        if (repeated.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-duplicate-number'),
            icon: Icons.content_copy_rounded,
            text: context.tr(
              pl: 'Powtórzone numery. Pominięte odczyty: ${repeated.length}. '
                  'Porównaj numery z rysunkiem. Poprawione spoiny możesz dodać z dziennika.'
                  '${_refsText(repeated, en: false)}',
              en: 'Repeated numbers skipped (${repeated.length} readings). '
                  'Check the drawing. You can add corrected welds from the journal.'
                  '${_refsText(repeated, en: true)}'),
          ),
        if (branches.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-branch-conflict'),
            icon: Icons.straighten,
            text: context.tr(
              pl: 'Pominięto niejednoznaczne odejścia. Sprawdź średnice i ścianki króćca oraz rury głównej.'
                  '${_refsText(branches, en: false)}',
              en: 'Ambiguous branches skipped. Check diameters and wall thicknesses on the branch and header.'
                  '${_refsText(branches, en: true)}'),
          ),
        if (noSize.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-skipped'),
            icon: Icons.straighten,
            text: context.tr(
                pl: 'Pominięte (brak wymiaru): ${noSize.length} — spoiny bez '
                    'średnicy OD albo ścianki nie są zgadywane.'
                    '${_refsText(noSize.map((s) => s.weld.ref), en: false)} '
                    'Uzupełnij wymiar w źródle albo dodaj je ręcznie.',
                en: 'Skipped (no size): ${noSize.length} — welds without an '
                    'outside diameter or wall are not guessed.'
                    '${_refsText(noSize.map((s) => s.weld.ref), en: true)} '
                    'Fill in the size at the source or add them by hand.'),
          ),
        if (badSize.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-bad-size'),
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
                pl: 'Pominięte (wymiar poza zakresem): ${badSize.length} — '
                    'sprawdź OD i ściankę w źródle (literówka?).'
                    '${_refsText(badSize.map((s) => s.weld.ref), en: false)}',
                en: 'Skipped (size out of range): ${badSize.length} — check '
                    'the OD and wall at the source (typo?).'
                    '${_refsText(badSize.map((s) => s.weld.ref), en: true)}'),
          ),
        if (flanges.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-check-flanges'),
            icon: Icons.help_outline,
            text: context.tr(
                pl: 'Do sprawdzenia — kołnierze: ${flanges.length}. Projekt '
                    'CUT nie zapisuje typu kołnierza (WN, SO, luźny), a od '
                    'niego zależy spoina — wybierz typ wyżej.'
                    '${_refsText(flanges, en: false)}',
                en: 'To check — flanges: ${flanges.length}. The CUT project '
                    'does not store the flange type (WN, SO, lap-joint) and '
                    'the weld depends on it — pick the type above.'
                    '${_refsText(flanges, en: true)}'),
          ),
        if (valves.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-check-valves'),
            icon: Icons.help_outline,
            text: context.tr(
                pl: 'Do sprawdzenia — końce zaworów: ${valves.length}. '
                    'Projekt CUT nie zapisuje, czy zawór jest do wspawania, '
                    'mufowy czy kołnierzowy — wybierz wyżej.'
                    '${_refsText(valves, en: false)}',
                en: 'To check — valve ends: ${valves.length}. The CUT project '
                    'does not store whether a valve is butt-weld, socket-weld '
                    'or flanged — pick it above.'
                    '${_refsText(valves, en: true)}'),
          ),
        if (untyped.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-check-untyped'),
            icon: Icons.help_outline,
            text: context.tr(
                pl: 'Do sprawdzenia — kształtki bez typu: ${untyped.length}. '
                    'Projekt ze skanu lub szkicu ISO (albo wpis usunięty z '
                    'biblioteki) nie mówi, czy to kołnierz, zawór czy '
                    'redukcja — spoina nie jest zgadywana. Spoiny takiego '
                    'rysunku dokładniej zaimportujesz ze skanu ISO.'
                    '${_refsText(untyped, en: false)}',
                en: 'To check — fittings without a type: ${untyped.length}. '
                    'A project from an ISO scan or sketch (or a deleted '
                    'library entry) does not say whether it is a flange, a '
                    'valve or a reducer — the weld is not guessed. Import '
                    'the welds of such a drawing from the ISO scan instead.'
                    '${_refsText(untyped, en: true)}'),
          ),
        if (openPorts.isNotEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('import-check-open-ports'),
            icon: Icons.help_outline,
            text: context.tr(
                pl: 'Wolne końce kształtek (${openPorts.length}): ${_countedList(openPorts)}. '
                    'Pominięto je w wycenie. Sprawdź na rysunku, czy trzeba dodać spoinę.',
                en: 'Free fitting ends (${openPorts.length}): ${_countedList(openPorts)}. '
                    'Excluded from the quote. Check the drawing for missing welds.'),
          ),
        for (final g in plan.groups)
          _GroupTile(
            key: ValueKey('import-group-${g.key}'),
            group: g,
            selected: _selected.contains(g.key),
            position: _positions[g.key] ?? g.position,
            en: en,
            onSelected: (v) => setState(() {
              if (v) {
                _selected.add(g.key);
              } else {
                _selected.remove(g.key);
              }
            }),
            onPosition: (p) => setState(() {
              if (p == g.position) {
                _positions.remove(g.key);
              } else {
                _positions[g.key] = p;
              }
            }),
          ),
      ],
    ];
  }

  static String _refsText(Iterable<String> refs, {required bool en}) {
    final named = refs.where((r) => r.trim().isNotEmpty).toList();
    if (named.isEmpty) return '';
    const max = 8;
    final shown = named.take(max).join(', ');
    final more = named.length > max ? ' … (+${named.length - max})' : '';
    return en ? ' Welds: $shown$more.' : ' Spoiny: $shown$more.';
  }

  /// „TEE Ø114.3 ×2, ELB90 Ø60.3" — powtórzenia zliczone, kolejność źródła.
  static String _countedList(Iterable<String> items) {
    final counts = <String, int>{};
    for (final i in items) {
      counts[i] = (counts[i] ?? 0) + 1;
    }
    return [
      for (final e in counts.entries)
        e.value > 1 ? '${e.key} ×${e.value}' : e.key,
    ].join(', ');
  }

  String _weldCount(int n) {
    if (_en) return n == 1 ? '1 weld' : '$n welds';
    if (n == 1) return '1 spoina';
    final few = n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14);
    return few ? '$n spoiny' : '$n spoin';
  }

  Widget? _bottomBar() {
    final plan = _plan;
    if (_loading || plan == null ||
        plan.groups.isEmpty ||
        (_stage != _Stage.preview && _stage != _Stage.journal)) {
      return null;
    }
    final welds = plan.groups
        .where((g) => _selected.contains(g.key))
        .fold(0, (a, g) => a + g.count);
    final compare = _overlaps(plan).isNotEmpty;
    return Material(
      color: context.calcCard,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
              border: Border(top: BorderSide(color: context.calcBorder))),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: FilledButton.icon(
            key: const ValueKey('import-confirm'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              backgroundColor: kArc,
              foregroundColor: kOnArc,
            ),
            onPressed: !_loading && welds > 0 &&
                    (_cut?.review?.changed != true || _checkedRevision)
                ? _confirm : null,
            icon: Icon(compare ? Icons.difference_outlined : Icons.playlist_add_check),
            label: Text(
              compare
                  ? context.tr(pl: 'Porównaj zakres ISO', en: 'Compare ISO scope')
                  : context.tr(
                  pl: 'Dodaj do wyceny (${_weldCount(welds)})',
                  en: 'Add to quote (${_weldCount(welds)})'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> children;
    if (_loading) {
      children = const [
        Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    } else if (_error != null) {
      children = [
        QuoteNotice(
            adaptToDark: true,
            text: _error!,
            color: context.calcFail,
            icon: Icons.error_outline),
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: switch (_stage) {
                _Stage.scans => _openScans,
                _Stage.journal => _openJournal,
                _Stage.cut => _openCut,
                _ => _back,
              },
              icon: const Icon(Icons.refresh),
              label: Text(context.tr(pl: 'Spróbuj ponownie', en: 'Try again')),
            )),
      ];
    } else {
      children = switch (_stage) {
        _Stage.source => _sourceStage(),
        _Stage.scans => _scanStage(),
        _Stage.journal => _journalStage(),
        _Stage.cut => _cutStage(),
        _Stage.preview => _plan == null
            ? const []
            : [
                ..._cutPreviewHead(),
                ..._previewStage(_plan!),
                ..._cutAssumptions(),
              ],
      };
    }
    return PopScope(
      canPop: _stage == _Stage.source,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          leading: _stage == _Stage.source
              ? IconButton(
                  tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                )
              : IconButton(
                  key: const ValueKey('import-back'),
                  tooltip: context.tr(pl: 'Wstecz', en: 'Back'),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: _back,
                ),
          title: Text(_title),
        ),
        body: WorkspaceBody(
            child: ListView(
          key: ValueKey(_stage),
          padding: EdgeInsets.fromLTRB(
              16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
          children: children,
        )),
        bottomNavigationBar: _bottomBar(),
      ),
    );
  }
}

class _IsoReviewSheet extends StatelessWidget {
  const _IsoReviewSheet(this.matches, this.quantity);
  final String quantity;
  final Map<IsoComparison, IsoReviewMarks> matches;

  @override
  Widget build(BuildContext context) {
    String source(IsoQuoteKind kind, String revision, ScanSheetSnapshot? page) {
      final name = switch (kind) {
        IsoQuoteKind.scan => context.tr(pl: 'Skan', en: 'Scan'),
        IsoQuoteKind.cut => 'CUT',
        IsoQuoteKind.journal => context.tr(pl: 'Dziennik', en: 'Journal'),
      };
      final rev = revision.isEmpty
          ? context.tr(pl: 'brak rewizji', en: 'revision unknown')
          : context.tr(pl: 'Rew. $revision', en: 'Rev. $revision');
      return [
        name, rev,
        if (page?.label case final value?)
          context.tr(pl: 'Arkusz $value', en: 'Sheet $value')
        else if (page?.edited == true)
          context.tr(pl: 'Bez numeru arkusza', en: 'No sheet number'),
      ].join(' · ');
    }

    final separatePages = matches.entries.every((e) =>
        e.value.repeated.isEmpty &&
        e.value.before.isNotEmpty && e.value.after.isNotEmpty &&
        e.key.beforePage?.label != null && e.key.afterPage?.label != null &&
        e.key.beforePage!.label != e.key.afterPage!.label &&
        e.key.before == e.key.after);

    Widget marks(Set<String> values) => Text(
        _QuoteImportSheetState._refsText(values.toList()..sort(compareWeldNos),
                en: context.language == AppLanguage.en)
            .trim(),
        style: Theme.of(context).textTheme.labelLarge);

    final text = Theme.of(context).textTheme;
    return SafeArea(
        child: ConstrainedBox(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .92),
      child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Text(
                separatePages
                    ? context.tr(pl: 'Ten sam rysunek ISO', en: 'Same ISO drawing')
                    : context.tr(pl: 'Możliwe podwójne naliczenie',
                        en: 'Possible double counting'),
                style: text.titleLarge),
            const SizedBox(height: 8),
            Text(separatePages
                ? context.tr(pl: 'Do dodania · $quantity. Sprawdź, czy to osobny zakres.',
                    en: 'Adding · $quantity. Check that this is separate work.')
                : context.tr(
                pl: 'Do dodania · $quantity. Sprawdź, czy te prace są już w wycenie. Poprzednie pozycje pozostaną bez zmian.',
                en: 'Adding · $quantity. Check whether this work is already in the quote. Existing items will stay unchanged.')),
            for (final entry in matches.entries) ...[
              const Divider(height: 24),
              Text(
                  entry.key.drawing.isEmpty
                      ? context.tr(pl: 'Ten sam skan ISO', en: 'Same ISO scan')
                      : entry.key.drawing,
                  style: text.titleMedium),
              const SizedBox(height: 6),
              Text(context.tr(
                  pl: 'W wycenie · ${source(entry.key.priorKind, entry.key.before, entry.key.beforePage)}',
                  en: 'In quote · ${source(entry.key.priorKind, entry.key.before, entry.key.beforePage)}')),
              if (entry.value.repeated.isEmpty && entry.value.before.isNotEmpty) ...[
                marks(entry.value.before),
                const SizedBox(height: 8),
              ],
              Text(context.tr(
                  pl: 'Do dodania · ${source(entry.key.nextKind, entry.key.after, entry.key.afterPage)}',
                  en: 'Adding · ${source(entry.key.nextKind, entry.key.after, entry.key.afterPage)}')),
              if (entry.value.repeated.isEmpty && entry.value.after.isNotEmpty)
                marks(entry.value.after),
              if (entry.value.repeated.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                    context.tr(
                        pl: 'Te same oznaczenia (${entry.value.repeated.length})',
                        en: 'Repeated marks (${entry.value.repeated.length})'),
                    style: text.labelLarge),
                Text((entry.value.repeated.toList()..sort(compareWeldNos)).join(', ')),
                if (entry.key.beforePage?.label != null &&
                    entry.key.afterPage?.label != null &&
                    entry.key.beforePage!.label != entry.key.afterPage!.label) ...[
                  const SizedBox(height: 8),
                  Text(context.tr(
                      pl: 'Różne arkusze mogą pokazywać tę samą spoinę. Porównaj miejsce połączenia przed dodaniem.',
                      en: 'Different sheets can show the same weld. Check the joint location before adding it.')),
                ],
              ] else if (!separatePages)
                Text(context.tr(
                    pl: 'Porównaj zakres na rysunku. Numery spoin mogły się zmienić.',
                    en: 'Compare the work on the drawing. Weld numbers may have changed.')),
            ],
            const SizedBox(height: 16),
            FilledButton(
                key: const Key('iso-review-cancel'),
                onPressed: () => Navigator.pop(context, false),
                child: Text(
                    context.tr(pl: 'Wróć do podglądu', en: 'Back to preview'),
                    textAlign: TextAlign.center)),
            const SizedBox(height: 8),
            OutlinedButton(
                key: const Key('iso-review-add'),
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                    context.tr(
                        pl: 'Dodaj jako osobne prace',
                        en: 'Add as separate work'),
                    textAlign: TextAlign.center)),
          ]),
    ));
  }
}

/// Krótka nazwa pozycji: „PF·PH / 5G".
String _positionShort(WeldPosition p, {required bool en}) =>
    (en ? p.labelEn : p.labelPl).split(' — ').first;

class _GroupTile extends StatelessWidget {
  final QuoteImportGroup group;
  final bool selected;
  final WeldPosition position;
  final bool en;
  final ValueChanged<bool> onSelected;
  final ValueChanged<WeldPosition> onPosition;

  const _GroupTile({
    super.key,
    required this.group,
    required this.selected,
    required this.position,
    required this.en,
    required this.onSelected,
    required this.onPosition,
  });

  @override
  Widget build(BuildContext context) {
    final g = group;
    final joint = g.toJoint(id: '', position: position);
    final changed = position != g.position;
    final positionNote = changed
        ? context.tr(pl: 'zmieniona ręcznie', en: 'changed by hand')
        : g.positionAssumedCount == g.count
            ? context.tr(
                pl: 'przyjęta z wyceny (brak w danych)',
                en: 'from the quote (not in the data)')
            : g.positionAssumedCount > 0
                ? context.tr(
                    pl: '${g.positionAssumedCount} bez pozycji w danych — '
                        'przyjęto z wyceny',
                    en: '${g.positionAssumedCount} with no position in the '
                        'data — taken from the quote')
                : '';
    final where = [
      if (g.shopCount > 0)
        context.tr(pl: 'warsztat ${g.shopCount}', en: 'shop ${g.shopCount}'),
      if (g.fieldCount > 0)
        context.tr(pl: 'obiekt ${g.fieldCount}', en: 'field ${g.fieldCount}'),
      if (g.unknownLocationCount > 0 && (g.shopCount > 0 || g.fieldCount > 0))
        context.tr(
            pl: 'bez oznaczenia ${g.unknownLocationCount}',
            en: 'unmarked ${g.unknownLocationCount}'),
    ];
    final refs = _QuoteImportSheetState._refsText(g.refs, en: en).trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: context.calcCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
              color: selected
                  ? context.calcArc.withValues(alpha: 0.6)
                  : context.calcBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelected(!selected),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(2, 6, 0, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: selected,
                  onChanged: (v) => onSelected(v ?? false),
                  activeColor: context.calcArc,
                  checkColor: kOnArc,
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: (selected ? context.calcArc : context.calcTextMut)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text('${g.count}×',
                        style: TextStyle(
                            color: selected
                                ? context.calcArc
                                : context.calcTextMut,
                            fontWeight: FontWeight.w900,
                            fontSize: 15)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(jointKindShort(g.kind, en: en),
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 15)),
                        Text(jointSizeLabel(joint, en: en),
                            style: TextStyle(
                                fontSize: 12.5, color: context.calcTextSec)),
                        Text(
                          [
                            _positionShort(position, en: en),
                            if (positionNote.isNotEmpty) positionNote,
                          ].join('  ·  '),
                          style: TextStyle(
                              fontSize: 12.5,
                              color: changed
                                  ? context.calcArc
                                  : context.calcTextSec),
                        ),
                        if (where.isNotEmpty)
                          Text(where.join('  ·  '),
                              style: TextStyle(
                                  fontSize: 12, color: context.calcTextMut)),
                        if (g.kindAssumedCount > 0)
                          Text(
                            context.tr(
                                pl: 'Rodzaj nieoznaczony (${g.kindAssumedCount}) '
                                    '— przyjęto doczołową',
                                en: 'Joint type not marked (${g.kindAssumedCount}) '
                                    '— taken as butt weld'),
                            style: TextStyle(
                                fontSize: 12, color: context.calcWarn),
                          ),
                        if (g.kind == JointKind.branch && g.headerOdMm <= 0)
                          Text(
                            context.tr(
                                pl: 'Rura główna nieznana — uzupełnij w pozycji',
                                en: 'Header unknown — fill it in the item'),
                            style: TextStyle(
                                fontSize: 12, color: context.calcWarn),
                          ),
                        if (refs.isNotEmpty)
                          Text(refs,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11.5, color: context.calcTextMut)),
                      ],
                    ),
                  ),
                ),
                PopupMenuButton<WeldPosition>(
                  tooltip: context.tr(
                      pl: 'Pozycja spawania', en: 'Welding position'),
                  icon: Icon(Icons.swap_vert, color: context.calcTextSec),
                  onSelected: onPosition,
                  itemBuilder: (_) => [
                    for (final p in WeldPosition.values)
                      CheckedPopupMenuItem(
                        value: p,
                        checked: p == position,
                        child: Text(en ? p.labelEn : p.labelPl),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
