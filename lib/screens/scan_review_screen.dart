/// Last stop between a photographed isometric and a real cut list.
///
/// The scanner reads the drawing, [planFromScan] turns that reading into a
/// [ScanPlan], and this screen is where the fitter checks it before anything
/// is written to the database:
///
///   * the project header (diameter, wall, material) is editable, because a
///     vision model reads a title block far less reliably than the man
///     standing in front of the pipe, and so is the root gap per weld, which
///     no drawing carries but every cut on this screen takes off,
///   * everything the model was unsure about is shown in colour at full
///     size — never as small grey print,
///   * every blocking gap is listed at the top saying exactly what is
///     missing — a gap about the project blocks the save, a gap about one
///     cut keeps only THAT cut out of the save (spec §2 rule 6, §9), and the
///     cuts left out are named before anything is written,
///   * every segment can be corrected (dimension, end component, its size,
///     a take-out, how the dimension was measured) without leaving the
///     screen,
///   * the rest of what the drawing gives is on its own tabs: the weld map
///     (with "create weld journal entries"), the bill of materials compared
///     with the scan, and the spools.
///
/// Nothing is invented here either. This screen never computes a cut length
/// itself: it edits the scan, re-runs [planFromScan], and asks
/// [cutMmForStops] for the arithmetic, so the number saved comes from
/// [PrefabEngine] exactly like a hand-built segment does.
library;

import '../widgets/workshop_app_bar.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../database/project_dao.dart';
import '../database/scan_cut_history.dart';
import '../database/iso_scan_dao.dart';
import '../domain/iso_notebook/iso_length_text.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/local_record_scope.dart';
import '../i18n/app_language.dart';
import '../models/project.dart';
import '../models/scan_sheet.dart';
import '../services/iso_scanner_ai.dart';
import '../services/scan_outputs.dart';
import '../services/scan_cut_edits.dart';
import '../services/scan_graph.dart' show isOletComponent;
import '../services/scan_weld_numbers.dart';
import '../widgets/scan_weld_number_editor.dart';
import '../services/scan_to_project.dart';
import '../services/iso_parser.dart';
import '../services/unit_parser.dart';
import '../services/prefab_engine.dart' show SideStop;
import '../services/welder_identity.dart';
import '../data/pipe_schedules.dart';
import '../utils/haptic.dart';
import 'cut_list_summary_screen.dart';
import 'fitter_route_handover.dart';
import 'weld_journal_screen.dart';
import '../domain/iso3d/scan_pipe_scene.dart';
import 'iso3d_preview_screen.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../widgets/iso_expression_keys.dart';
import '../widgets/scan_photo_comparison.dart';
import '../widgets/number_field.dart';
import '../widgets/project_identity_fields.dart';

enum _ReducerAction { first, second, resize }

// Shared by the review cards, correction dialogs and pickers.
class _ReviewInk {
  _ReviewInk(BuildContext context) : theme = Theme.of(context);
  final ThemeData theme;
  bool get dark => theme.brightness == Brightness.dark;
  Color get card => dark ? theme.colorScheme.surfaceContainerLow : Colors.white;
  Color get border => dark ? theme.colorScheme.outline : const Color(0xFFD8E3DD);
  Color get accent => dark ? const Color(0xFF88E4D4) : const Color(0xFF09695E);
  Color get amber => dark ? const Color(0xFFFFD88D) : const Color(0xFF80580D);
  Color get red => dark ? const Color(0xFFFFB4AB) : const Color(0xFFA63535);
  Color get green => dark ? const Color(0xFF96E4B6) : const Color(0xFF256949);
  Color get secondary => dark ? theme.colorScheme.onSurface : const Color(0xFF41594F);
  Color get muted => dark ? theme.colorScheme.onSurfaceVariant : kTextMut;
  Color get fitting => dark ? theme.colorScheme.surfaceContainerHighest : const Color(0xFFEEF4EF);
}

/// Default stock bar length (mm) for a project created from a scan — the
/// same 6 m the manual "new project" form starts from.
const double _kDefaultStockLengthMm = 6000;

/// Default saw kerf (mm), matching the manual form's default.
const double _kDefaultSawKerfMm = 1.5;

/// Default root gap per weld (mm) — the manual "new project" form starts
/// from 0 as well, so a scanned project and a typed one begin alike.
const String _kDefaultGapText = '0';

class ScanReviewScreen extends StatelessWidget {
  static ScanCutEdits decodeDraft(String encoded, AiScanResult original) =>
      ScanCutEdits.decode(encoded, original,
        validFitting: (type, valve) => _kScanTypeChoices.any((c) =>
            c.type == type && c.valveType == valve));

  /// The finished AI reading of the drawing.
  final AiScanResult scan;

  /// Project name typed on the scanner screen, if any. Wins over the line
  /// number from the title block — the fitter named it on purpose.
  final String? suggestedName;

  /// Diameter / wall the fitter already knows. These beat anything read off
  /// the drawing (see [planFromScan]).
  final double? initialDiameterMm;
  final double? initialWallThicknessMm;

  /// The photo the scan was read from, shown (zoomable) above the cuts — the
  /// messages here say "check it on the drawing", and the drawing used to be
  /// a screen back.
  final String? imagePath;

  final String? scanRef;

  const ScanReviewScreen({
    super.key,
    required this.scan,
    this.suggestedName,
    this.initialDiameterMm,
    this.initialWallThicknessMm,
    this.imagePath,
    this.scanRef,
  });

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _ScanReviewBody(
          key: ValueKey(scanRef),
          scan: scan, suggestedName: suggestedName, initialDiameterMm: initialDiameterMm,
          initialWallThicknessMm: initialWallThicknessMm, imagePath: imagePath, scanRef: scanRef, session: session,
        ),
      );
}

class _ScanReviewBody extends StatefulWidget {
  const _ScanReviewBody({super.key, required this.scan, required this.session, this.suggestedName,
      this.initialDiameterMm, this.initialWallThicknessMm, this.imagePath, this.scanRef});
  final String? scanRef;
  final AiScanResult scan;
  final String? suggestedName;
  final double? initialDiameterMm;
  final double? initialWallThicknessMm;
  final String? imagePath;
  final LocalRecordSession session;

  @override
  State<_ScanReviewBody> createState() => _ScanReviewScreenState();
}

enum _Marks { empty, reading, restored, saving, saved, reset, invalid, conflict, failedRead, failedSave, unavailable }

enum _CutStatus { empty, reading, restored, saving, saved, invalid, conflict, failedRead, failedSave }

enum _CutView { all, pending, excluded }

enum _PipeField { gap, diameter, wall, material }

class _ScanReviewScreenState extends State<_ScanReviewBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _cutsScroll = ScrollController(keepScrollOffset: false);
  final _fieldKeys = {for (final field in _PipeField.values) field: GlobalKey()};
  final _fieldFocus = {
    for (final field in _PipeField.values)
      if (field != _PipeField.material) field: FocusNode(),
  };

  // Check the actual inputs. A cleared field can still have a fallback
  // value in the table used to build the plan, but cannot be saved.
  _PipeField? get _missingField {
    if (_requiresRescan || _segments.isEmpty) return null;
    if (_gapMm == null) return _PipeField.gap;
    if (_diameterMm == null) return _PipeField.diameter;
    if (_wallThicknessMm == null) return _PipeField.wall;
    if (_materialGroup == null) return _PipeField.material;
    return null;
  }

  void _goToMissingField() {
    final field = _missingField;
    if (field == null || _saving || !widget.session.isCurrent) return;
    FocusScope.of(context).unfocus();
    _tabs.index = 0;
    // The header can be outside the lazy viewport or on an unbuilt tab.
    void reveal({required bool retry}) {
      if (!mounted || !widget.session.isCurrent || _tabs.index != 0 ||
          ModalRoute.of(context)?.isCurrent != true || field != _missingField) {
        return;
      }
      final target = _fieldKeys[field]?.currentContext;
      if (target == null) {
        if (!retry) return;
        if (_cutsScroll.hasClients) _cutsScroll.jumpTo(0);
        WidgetsBinding.instance.addPostFrameCallback((_) => reveal(retry: false));
        return;
      }
      Scrollable.ensureVisible(target, alignment: .12);
      _fieldFocus[field]?.requestFocus();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => reveal(retry: true));
    WidgetsBinding.instance.scheduleFrame();
  }

  final _weldScroll = ScrollController(keepScrollOffset: false);
  final _spoolScroll = ScrollController(keepScrollOffset: false);
  _CutView _view = _CutView.all;
  Set<String> _priorityCuts = const {};

  void _reviewMissingCuts(List<PlannedSegment> pipes) {
    setState(() {
      _priorityCuts = pipes.map((s) => s.sourceId).toSet();
      _view = _CutView.excluded;
    });
    if (_cutsScroll.hasClients) _cutsScroll.jumpTo(0);
    _tabs.animateTo(0);
  }
  /// Working copy of the scan. Every correction the fitter makes is written
  /// back here and the plan is rebuilt from it, so one code path (the
  /// planner) decides what a corrected drawing means.
  late AiScanResult _scan;
  late AiScanResult _reviewedScan;
  final _reducers = <String, ReducerSize>{};
  final _reducerAnchors = <String, GlobalKey>{};
  late final _spoolIndex = ScanSpoolIndex(_scan.spools);

  late final TextEditingController _nameCtrl;
  late final TextEditingController _diaCtrl;
  late final TextEditingController _wallCtrl;

  /// Line / ISO + revision / client / class (schema v22), prefilled from the
  /// title block; saved on the project and carried into the weld journal.
  late final ProjectIdentityControllers _identityCtrl;
  late final TextEditingController _sheetCtrl;
  String get _originalSheet => _scan.titleBlock.sheet?.trim() ?? '';
  bool get _sheetEdited => _sheetCtrl.text.trim() != _originalSheet;

  /// Root gap per weld (mm) of the project this scan becomes. It is stored on
  /// the project and taken off every cut here exactly as the segment builder
  /// takes it off — this screen used to save every project with gap 0 and
  /// cut without one, so the same run came out longer than if it had been
  /// built by hand, by the gap on every weld.
  final TextEditingController _gapCtrl =
      TextEditingController(text: _kDefaultGapText);

  /// SS / CS. Starts from the title block, overridable — the group only
  /// filters the component library, but it is stored on the project.
  String? _materialGroup;

  /// Dimension references the fitter confirmed (stop per side), by segment id.
  final Map<String, ScanStops> _refChoice = {};

  /// The fitter's answers the planner itself takes into account.
  final Map<String, int> _segDn = {};
  final Map<String, String> _segSpool = {};
  final Map<String, String> _weldSpool = {};
  final Map<String, String> _weldSize = {};
  final Map<String, String> _weldHeader = {};
  final Map<String, double> _segWall = {};
  final Map<String, double> _takeouts = {};
  final Map<String, String> _measuredSizes = {};

  /// Segment ids where the planner refused to derive a reference on its own.
  Set<String> _refNeeded = const {};

  late ScanPlan _plan;
  late List<PlannedSegment> _segments;
  late ScanReviewGate _gate;
  late ScanWeldNumbers _numbers;
  late final _archive = IsoScanDao(captureOwner: widget.session.captureOwner);
  ScanNumberDraft? _numberDraft;
  _Marks _marks = _Marks.empty;
  bool get _writingMarks => _marks == _Marks.reading || _marks == _Marks.saving;
  bool get _marksBlocked => _writingMarks || switch (_marks) {
    _Marks.conflict || _Marks.failedRead || _Marks.failedSave ||
    _Marks.invalid || _Marks.unavailable => true,
    _ => false,
  };
  Map<String, WeldNumbers> _numberChoices = {};
  List<PlannedWeld> get _welds => _numbers.active;
  late List<BomLine> _bom;
  late List<ScanSpoolSummary> _spools;

  bool _saving = false;
  bool _awaitingReview = false;
  // A corrected warning card can disappear above the visible list. Return
  // to the actual edited pipe, not to whichever card moved into its place.
  final _segmentAnchors = <String, GlobalKey>{};
  final _weldAnchors = <String, GlobalKey>{};

  /// Set when a save failed. Kept on screen (not just a SnackBar) because it
  /// explains how to retry while keeping the corrected scan.
  String? _saveError;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    // Every segment gets an id up front: the planner falls back to a
    // positional id for an unnamed one, and a positional id cannot be
    // matched back onto the scan once the route has been reordered — a
    // correction would land on the wrong pipe.
    _scan = scanWithSegmentIds(widget.scan);

    final first = planFromScan(
      _scan,
      diameterMm: widget.initialDiameterMm,
      wallThicknessMm: widget.initialWallThicknessMm,
    );

    _initialPipe = first.project;
    _automaticSize = widget.initialDiameterMm == null &&
        widget.initialWallThicknessMm == null;
    final suggested = widget.suggestedName?.trim();
    _nameCtrl = TextEditingController(
      text: (suggested != null && suggested.isNotEmpty)
          ? suggested
          : (first.project.name ?? ''),
    );
    _diaCtrl = TextEditingController(
      text: _fmt(widget.initialDiameterMm ?? first.project.diameterMm),
    );
    _wallCtrl = TextEditingController(
      text: _fmt(widget.initialWallThicknessMm ?? first.project.wallThicknessMm),
    );
    _materialGroup = first.project.materialGroup;
    _sheetCtrl = TextEditingController(text: _originalSheet);
    _identityCtrl = ProjectIdentityControllers(ProjectIdentity.clean(
      lineNo: first.project.lineNo,
      isoNo: first.project.isoNo,
      isoRev: first.project.isoRev,
      spec: first.project.spec,
    ));

    _recompute();
    _original = _scan;
    _initialIdentification = {
      for (final e in _identification.entries) e.key: e.value.text,
    };
    _defaults = _cutInputs().encode(_original);
    if (widget.scanRef != null) _loadCuts();
  }

  late final ScanProjectDraft _initialPipe;
  late bool _automaticSize;
  bool _automaticMaterial = true;
  late final AiScanResult _original;
  late final String _defaults;
  ScanCutDraft? _cutDraft;
  bool _verifyOldPipe = false;
  _CutStatus _cutState = _CutStatus.empty;
  bool get _cutsBlocked => switch (_cutState) {
    _CutStatus.empty || _CutStatus.saved || _CutStatus.restored => false,
    _ => true,
  };

  late final Map<String, String> _initialIdentification;
  Map<String, TextEditingController> get _identification => {
    'sheet': _sheetCtrl,
    'name': _nameCtrl, 'line': _identityCtrl.lineNo, 'iso': _identityCtrl.isoNo,
    'revision': _identityCtrl.isoRev, 'client': _identityCtrl.client, 'spec': _identityCtrl.spec,
  };

  ScanCutEdits _cutInputs() => ScanCutEdits(
    automaticSize: _automaticSize,
    reducers: _reducers,
    automaticMaterial: _automaticMaterial,
    identification: {
      for (final e in _identification.entries)
        if (e.key == 'sheet' ? _sheetEdited : e.value.text != _initialIdentification[e.key])
          e.key: e.key == 'sheet' ? e.value.text.trim() : e.value.text,
    },
    scan: _scan, diameter: _diaCtrl.text, wall: _wallCtrl.text, gap: _gapCtrl.text,
    material: _materialGroup, dn: _segDn, thickness: _segWall, takeouts: _takeouts,
    measuredSizes: _measuredSizes,
    spools: _segSpool, weldSpools: _weldSpool, weldSizes: _weldSize,
    headers: _weldHeader, stops: _refChoice,
  );

  void _restoreInputs(String encoded) {
    final edits = ScanReviewScreen.decodeDraft(encoded, _original);
    for (final e in _identification.entries) {
      e.value.text = edits.identification[e.key] ?? _initialIdentification[e.key]!;
    }
    _scan = edits.scan;
    _reducers..clear()..addAll(edits.reducers);
    _automaticSize = edits.automaticSize && widget.initialDiameterMm == null &&
        widget.initialWallThicknessMm == null;
    _automaticMaterial = edits.automaticMaterial;
    _diaCtrl.text = edits.diameter;
    _wallCtrl.text = edits.wall;
    _gapCtrl.text = edits.gap;
    _materialGroup = edits.material;
    // Previously a valve or support could supply the pipe's size. Do not
    // replace a fitter's measurement, or silently accept an obsolete guess.
    _verifyOldPipe = !edits.usesScopedPipeDefaults && (
        (_diameterMm != null && _diameterMm != _initialPipe.diameterMm) ||
        (_wallThicknessMm != null && _wallThicknessMm != _initialPipe.wallThicknessMm) ||
        (edits.material != null && edits.material != _initialPipe.materialGroup));
    _segDn..clear()..addAll(edits.dn);
    _segWall..clear()..addAll(edits.thickness);
    _takeouts..clear()..addAll(edits.takeouts);
    _measuredSizes..clear()..addAll(edits.measuredSizes);
    _segSpool..clear()..addAll(edits.spools);
    _weldSpool..clear()..addAll(edits.weldSpools);
    _weldSize..clear()..addAll(edits.weldSizes);
    _weldHeader..clear()..addAll(edits.headers);
    _refChoice..clear()..addAll(edits.stops);
    _recompute();
  }

  Future<void> _loadCuts() async {
    final session = widget.session;
    if (!session.isCurrent) return;
    setState(() => _cutState = _CutStatus.reading);
    try {
      final draft = await _archive.readCuts(widget.scanRef!);
      if (!mounted || !session.isCurrent) return;
      _cutDraft = draft;
      try {
        final data = draft.inputs;
        _restoreInputs(data ?? _defaults);
        _cutState = data == null ? _CutStatus.empty : _CutStatus.restored;
      } catch (_) {
        _restoreInputs(_defaults);
        _cutState = _CutStatus.invalid;
      }
      setState(() {});
      if (_numbers.groups.isNotEmpty) await _loadNumbers();
    } catch (error) {
      if (!mounted || !session.isCurrent) return;
      setState(() => _cutState = error is ScanCutsChanged
          ? _CutStatus.conflict : _CutStatus.failedRead);
    }
  }

  // Serialise saves against the previous version, coalescing rapid typing.
  // An accepted edit can finish on leaving the route, never under a new owner.
  String? _pendingCuts;
  Future<void> _rememberCuts() async {
    if (_verifyOldPipe) return;
    if (widget.scanRef == null || _cutDraft == null || !widget.session.isCurrent) return;
    if (_cutState == _CutStatus.conflict || _cutState == _CutStatus.invalid ||
        _cutState == _CutStatus.failedRead || _cutState == _CutStatus.reading) {
      return;
    }
    final session = widget.session;
    _pendingCuts = _cutInputs().encode(_original);
    if (_cutState == _CutStatus.saving) return;
    setState(() => _cutState = _CutStatus.saving);
    try {
      while (_pendingCuts != null) {
        final data = _pendingCuts!;
        _pendingCuts = null;
        _cutDraft = await _archive.saveCuts(_cutDraft!, data == _defaults ? null : data);
        if (!session.isCurrent) return;
      }
      if (mounted) {
        setState(() => _cutState = _cutDraft!.inputs == null
            ? _CutStatus.empty : _CutStatus.saved);
      }
    } catch (error) {
      if (!mounted || !session.isCurrent) return;
      setState(() => _cutState = error is ScanCutsChanged
          ? _CutStatus.conflict : _CutStatus.failedSave);
    }
  }

  Future<void> _resetCuts() async {
    final draft = _cutDraft;
    if (draft == null || _saving || _writingMarks || !widget.session.isCurrent) return;
    final confirm = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_tr('Wrócić do odczytu?', 'Return to the original scan?')),
        content: Text(_tr(
          'Usuniesz zmiany nazwy, danych projektu, wymiarów, końców, odjęć, pakietów i przypisań spoin dla tego skanu. Numery spoin i zapisane projekty zostaną bez zmian.',
          'This resets the title, project details, dimensions, fittings, take-outs, spools and weld assignments for this scan. Weld numbers and saved projects stay unchanged.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx,false), child: Text(_tr('Anuluj','Cancel'))),
          FilledButton(key: const Key('scan-reset-cuts-confirm'), onPressed: () => Navigator.pop(ctx,true),
              child: Text(_tr('Przywróć odczyt','Restore original'))),
        ],
      ),
    );
    if (!mounted || !widget.session.isCurrent || confirm != true || draft != _cutDraft) return;
    final old = _cutState;
    setState(() => _cutState = _CutStatus.reading);
    try {
      await _archive.saveCuts(draft, null);
      if (mounted && widget.session.isCurrent) await _loadCuts();
    } catch (error) {
      if (!mounted || !widget.session.isCurrent) return;
      setState(() => _cutState = error is ScanCutsChanged ? _CutStatus.conflict : old);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          _tr('Nie przywrócono odczytu.', 'Could not restore the original.'))));
    }
  }

  Widget _draftBanner() {
    final problem = _cutsBlocked && _cutState != _CutStatus.saving;
    final ink = _ReviewInk(context);
    final color = problem ? ink.red : ink.green;
    final status = switch (_cutState) {
      _CutStatus.conflict => _tr('Zmieniono ten skan. Otwórz go ponownie z archiwum.',
          'This scan changed. Reopen it from the archive.'),
      _CutStatus.invalid => _tr('Nie można odtworzyć poprawek. Możesz wrócić do pierwotnego odczytu.',
          'Edits could not be read. You can return to the original scan.'),
      _CutStatus.failedRead => _tr('Nie wczytano poprawek.', 'Could not load edits.'),
      _CutStatus.failedSave => _tr('Poprawki są tylko na ekranie. Ponów zapis przed wyjściem.',
          'Edits are only on screen. Retry saving before leaving.'),
      _CutStatus.restored => _tr('Wczytano Twoje poprawki cięć.', 'Your cut edits are restored.'),
      _CutStatus.saved => _tr('Poprawki zapisane na urządzeniu.', 'Edits saved on this device.'),
      _ => _tr('Zapisuję poprawki…','Saving edits…'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Icon(problem ? Icons.error_outline : Icons.save_outlined, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(child: Text(status, style: TextStyle(color: color))),
        if (_cutState == _CutStatus.failedRead || _cutState == _CutStatus.failedSave)
          TextButton(key: const Key('scan-retry-cuts'),
              onPressed: _cutState == _CutStatus.failedRead ? _loadCuts : _rememberCuts,
              child: Text(_tr('Ponów','Retry')))
        else if (_cutState != _CutStatus.conflict && _cutState != _CutStatus.invalid)
          IconButton(key: const Key('scan-reset-cuts'),
              tooltip: _tr('Przywróć odczyt','Restore original'),
              onPressed: _cutState == _CutStatus.saving || _writingMarks ? null : _resetCuts,
              icon: const Icon(Icons.restore)),
      ]),
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final node in _fieldFocus.values) {
      node.dispose();
    }
    _cutsScroll.dispose();
    _weldScroll.dispose();
    _spoolScroll.dispose();
    _nameCtrl.dispose();
    _diaCtrl.dispose();
    _wallCtrl.dispose();
    _gapCtrl.dispose();
    _identityCtrl.dispose();
    _sheetCtrl.dispose();
    super.dispose();
  }

  // ── Plan ────────────────────────────────────────────────────────────────

  double? get _diameterMm => _positive(_diaCtrl.text);
  double? get _wallThicknessMm => _positive(_wallCtrl.text);

  /// The gap as typed, or null when it is not a number ≥ 0. Empty is not
  /// "no gap": the field starts at 0, so an empty one means the fitter
  /// deleted it and has not said what it is.
  double? get _gapMm {
    final v = parseDecimal(_gapCtrl.text);
    if (v == null || !v.isFinite || v < 0) return null;
    return v;
  }

  /// Rebuilds the plan from the (possibly corrected) scan and re-applies the
  /// fitter's answers on top of it.
  void _recompute() {
    _reviewedScan = withReducerSizes(_scan, _reducers);
    final base = planFromScan(
      _reviewedScan,
      diameterMm: _diameterMm,
      wallThicknessMm: _wallThicknessMm,
      gapMm: _gapMm ?? 0,
      fitter: ScanFitterInput(
        segmentDn: Map.of(_segDn),
        segmentSpool: Map.of(_segSpool),
        segmentWallMm: Map.of(_segWall),
        takeoutMm: Map.of(_takeouts),
        measuredSizes: Map.of(_measuredSizes),
      ),
    );

    _refNeeded = base.segments
        .where((s) => s.needsDimRefConfirmation)
        .map((s) => s.sourceId)
        .toSet();

    // The fitter's answer only fills a reference the planner could not
    // derive. Where the two ends already decide it, a leftover answer must
    // not override the derived one.
    _segments = base.segments.map((s) {
      if (!s.needsDimRefConfirmation) return s;
      final choice = _refChoice[s.sourceId];
      return choice == null ? s : s.withStops(choice);
    }).toList(growable: false);

    _plan = base;
    _gate = evaluateReview(
      plan: base,
      segments: _segments,
      materialGroup: _materialGroup,
      headerComplete: _diameterMm != null &&
          _wallThicknessMm != null &&
          _materialGroup != null,
    );
    if ((_view == _CutView.excluded && _gate.blocked.isEmpty) ||
        (_view == _CutView.pending && !_segments.any(_needsReview))) {
      _view = _CutView.all;
    }
    final rawWelds = buildWeldMap(_reviewedScan, _segments,
        spoolChoices: _weldSpool, sizeChoices: _weldSize,
        headerChoices: _weldHeader);
    _numbers = ScanWeldNumbers(rawWelds, _numberChoices);
    _numberChoices = _numbers.choices;
    final sizes = {for (final w in rawWelds) w.sizeReviewKey};
    _weldSize.removeWhere((key, _) => !sizes.contains(key));
    _weldHeader.removeWhere((key, _) => !sizes.contains(key));
    final checks = {for (final w in rawWelds) w.spoolReview?.key};
    _weldSpool.removeWhere((key, _) => !checks.contains(key));
    _bom = compareBom(_reviewedScan, _segments);
    _spools = buildSpools(_reviewedScan, _segments, _welds);
  }

  PlannedSegment? _segmentById(String? id) {
    if (id == null) return null;
    for (final s in _segments) {
      if (s.sourceId == id) return s;
    }
    return null;
  }

  bool get _canSave => !_saving && !_cutsBlocked && !_writingMarks && _gapMm != null && _gate.canSaveProject;

  double get _totalCutMm {
    double sum = 0;
    for (final s in _gate.savable) {
      final c = s.cutMm;
      if (c != null && c.isFinite && c > 0) sum += c;
    }
    return sum;
  }

  void _apply(void Function() change, {bool remember = true}) {
    if (!mounted || !widget.session.isCurrent) return;
    final priorPairs = _weldHeader.length;
    setState(() {
      change();
      _recompute();
    });
    if (remember) _rememberCuts();
    if (_weldHeader.length < priorPairs && _tabs.index != 1) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: const Key('scan-review-branch-again'),
          elevation: 0,
          content: Text(_tr('Sprawdź ponownie parę rur BR.',
              'Recheck the branch and header.')),
          action: SnackBarAction(
            label: _tr('Spoiny', 'Welds'),
            onPressed: () {
              if (mounted && widget.session.isCurrent) _tabs.animateTo(1);
            },
          ),
        ));
    }
  }

  // ── Corrections on the scan ─────────────────────────────────────────────

  /// Replaces the dimension of one drawing segment with what the fitter read
  /// off the drawing himself.
  ///
  /// Confidence is raised to [AiConfidence.high] and the reading is marked
  /// as his own, because the number is no longer the model's guess —
  /// leaving it low would keep nagging him about his own reading.
  void _setDimension(String segmentId, double mm, String expr) {
    _apply(() {
      _scan = _copyScan(
        segments: _scan.segments
            .map((s) => s.id != segmentId
                ? s
                : s.copyWith(
                    dimensionMm: mm,
                    rawDimension: expr,
                    confidence: AiConfidence.high,
                    userConfirmed: true,
                  ))
            .toList(),
      );
    });
  }

  /// The drawing segment and the field (`fromId` / `toId`) behind one end of
  /// a planned run — for a merged olet header, the far end of the half on
  /// that side.
  ({String segmentId, bool isFrom})? _endRef(
      PlannedSegment segment, bool isStart) {
    final parts = segment.sourceParts;
    if (parts.length == 1) {
      return (segmentId: parts.single, isFrom: isStart);
    }
    // Only the adjacent source span can tell which end is internal.
    // Two distant open ends both have null IDs and never form a joint.
    final id = isStart ? parts.first : parts.last;
    final next = isStart ? parts[1] : parts[parts.length - 2];
    final outer = _scan.segments.where((s) => s.id == id).firstOrNull;
    final inner = _scan.segments.where((s) => s.id == next).firstOrNull;
    if (outer == null || inner == null) return null;
    final shared = {outer.fromId, outer.toId}
        .intersection({inner.fromId, inner.toId})
      ..remove(null)
      ..remove('');
    if (shared.length != 1) return null;
    return (segmentId: id, isFrom: outer.fromId != shared.single);
  }

  String _newEndId(String base) {
    final used = {
      for (final c in _scan.components) ...[c.id, ...c.connectedTo],
      for (final s in _scan.segments) ...[s.id, s.fromId, s.toId],
      for (final mark in _scan.weldMarks) ...mark.betweenIds,
    };
    var id = base;
    for (var n = 2; used.contains(id); n++) {
      id = '$base#$n';
    }
    return id;
  }

  /// Points one end of a segment at a component of the given type, creating
  /// the component when the drawing did not name one.
  ///
  /// [type] `null` means "open end" — the reference is cleared and the
  /// segment simply stops there.
  ///
  /// The fitter's earlier answers for this end (how it was measured, a
  /// typed take-out) are dropped: they were given for the component that sat
  /// on this end before, and a different body (or none) makes it a
  /// different question.
  void _setEndComponent(
    PlannedSegment segment, {
    required bool isStart,
    required String? type,
    required List<PlannedSegment> affected,
    required bool detachOutlet,
    String? valveType,
  }) {
    _apply(() {
      final ref = _endRef(segment, isStart);
      if (ref == null) return;
      final source = _scan.segments
          .where((s) => s.id == ref.segmentId)
          .toList(growable: false);
      if (source.isEmpty) return;
      final existingId = ref.isFrom ? source.first.fromId : source.first.toId;
      if (!detachOutlet && existingId != null) _reducers.remove(existingId);
      for (final pipe in affected) {
        _refChoice.remove(pipe.sourceId);
        if (existingId != null) {
          final key = ScanFitterInput.takeoutKey(existingId, pipe.sourceId);
          _takeouts.remove(key);
          _measuredSizes.remove(key);
        }
      }

      String? targetId;
      var components = _scan.components;

      if (type != null) {
        targetId = (!detachOutlet && existingId != null && existingId.isNotEmpty)
            ? existingId
            : _newEndId('fix_${ref.segmentId}_${ref.isFrom ? 'a' : 'b'}');
        final previous = components.where((c) => c.id == targetId).toList();
        final keep = previous.isEmpty ? null : previous.first;
        components = [
          ...components.where((c) => c.id != targetId),
          correctedScanFitting(targetId, type, valveType, keep),
        ];
      }

      _scan = _copyScan(
        components: components,
        segments: _scan.segments
            .map((s) => s.id != ref.segmentId
                ? s
                : s.copyWith(
                    fromId: ref.isFrom ? targetId : s.fromId,
                    toId: ref.isFrom ? s.toId : targetId,
                  ))
            .toList(),
      );
    });
  }

  AiScanResult _copyScan({
    List<AiSegment>? segments,
    List<AiComponent>? components,
  }) =>
      _scan.copyWith(segments: segments, components: components);

  // ── Save ────────────────────────────────────────────────────────────────

  /// Writes the project and every cut that can be saved, or nothing at all;
  /// with [withJournal] also the weld journal entries of the saved runs.
  ///
  /// The project, cuts, chosen journal entries and audit history share
  /// one transaction, including revalidation of the approved weld numbers.
  /// Cuts that are still blocked are NOT written; they
  /// are named in a confirmation before the save, so nothing is left out
  /// silently.
  Future<void> _save({bool withJournal = false, bool openJournal = false}) async {
    final scroll = switch (_tabs.index) {
      1 => _weldScroll,
      3 => _spoolScroll,
      _ => _cutsScroll,
    };
    if (!_canSave || (withJournal && _marksBlocked)) return;

    final diameterMm = _diameterMm;
    final wallMm = _wallThicknessMm;
    final gapMm = _gapMm;
    final material = _materialGroup;
    if (diameterMm == null ||
        wallMm == null ||
        gapMm == null ||
        material == null) {
      return;
    }

    // Reserve before the journal query and confirmation dialog: two quick
    // taps must never submit the same scan twice.
    setState(() { _saving = true; _saveError = null; });
    final session = widget.session;
    final projectDao = ProjectDao(captureOwner: session.captureOwner);
    final journalDao = WeldJournalDao(owner: session.captureOwner);
    final projectId = const Uuid().v4();
    final typedName = _nameCtrl.text.trim();
    final name = typedName.isEmpty
        ? _tr('Skan izometryku', 'Isometric scan')
        : typedName;
    final savable = _gate.savable;
    final blocked = _gate.blocked;
    final identity = _identityCtrl.value;
    final spoolLabels = _spoolIndex.labels;

    WeldJournalImport? journal;
    if (withJournal) {
      try {
        final existing = await journalDao.listAll();
        if (!mounted || !session.isCurrent) return;
        journal = weldJournalEntries(
          welds: _welds,
          excluded: _numbers.excluded.map(_numberLabel).toList(),
          scan: _reviewedScan,
          projectId: projectId,
          projectName: name,
          savedSegmentIds: savable.map((s) => s.sourceId).toSet(),
          existing: existing,
          newId: () => const Uuid().v4(),
          spoolLabels: spoolLabels,
          identity: identity,
        );
      } catch (e) {
        if (!mounted) return;
        if (!session.isCurrent) return;
        debugPrint('Scan journal lookup: ${e.runtimeType}');
        if (scroll.hasClients) scroll.jumpTo(0);
        setState(() {
          _saving = false;
          _saveError = _tr('Nie udało się wczytać dziennika spoin. Spróbuj ponownie.',
              'Could not open the weld journal. Please try again.');
        });
        return;
      }
    }

    ScanCutHistory? reviewed;
    if (identity.isoNo != null || widget.scanRef != null) {
      try {
        reviewed = await projectDao.scanHistory(widget.scanRef, identity.isoNo);
      } catch (_) {
        if (!mounted || !session.isCurrent) return;
        if (scroll.hasClients) scroll.jumpTo(0);
        setState(() {
          _saving = false;
          _saveError = _tr('Nie udało się sprawdzić zapisanych projektów. Spróbuj ponownie.',
              'Could not check the saved projects. Try again.');
        });
        return;
      }
      if (!mounted || !session.isCurrent) return;
    }
    final prior = reviewed?.projects ?? const <PriorCut>[];
    if (blocked.isNotEmpty || journal != null || prior.isNotEmpty) {
      // A confirmation is waiting for the fitter. Keep the form locked
      // without suggesting in the background that the write has begun.
      setState(() => _awaitingReview = true);
      bool? ok;
      if (prior.isEmpty) {
        ok = await _confirmSave(savable, blocked, journal);
      } else {
        final choice = await _confirmSeparate(reviewed!, identity, savable,
            blocked, journal, diameterMm, wallMm);
        if (!mounted || !session.isCurrent) return;
        if (choice?.open case final selected?) {
          await _openPreviousList(projectDao, selected, identity, scroll);
          return;
        }
        ok = choice?.save;
        if (ok == true) journal = choice?.plan;
      }
      if (mounted) setState(() => _awaitingReview = false);
      if (!mounted || !session.isCurrent) return;
      if (ok != true) {
        setState(() {
          _saving = false;
          // Only the explicit review action jumps to the omitted cuts.
          // Dismissing the dialog leaves the current tab and scroll intact.
          if (ok == false && blocked.isNotEmpty) {
            _priorityCuts = const {};
            _view = _CutView.excluded;
          }
        });
        if (ok == false && blocked.isNotEmpty) {
          if (_cutsScroll.hasClients) _cutsScroll.jumpTo(0);
          _tabs.animateTo(0);
        }
        return;
      }
    }

    await Haptic.tap();
    if (!mounted || !session.isCurrent) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final project = Project(
        id: projectId,
        name: name,
        materialGroup: material,
        diameterMm: diameterMm,
        wallThicknessMm: wallMm,
        currentDiameterMm: diameterMm,
        stockLengthMm: _kDefaultStockLengthMm,
        sawKerfMm: _kDefaultSawKerfMm,
        // The same gap every cut on this screen was computed with, so the
        // segment builder — which reads the project's gap on "edit" — gets
        // the same numbers back.
        gapMm: gapMm,
        createdAt: now,
        updatedAt: now,
        scanRef: widget.scanRef,
        lineNo: identity.lineNo,
        isoNo: identity.isoNo,
        isoRev: identity.isoRev,
        client: identity.client,
        spec: identity.spec,
      );
      final rows = <Map<String, Object?>>[];

      final fittings = scanFittingsFor(_reviewedScan, savable);
      for (var i = 0; i < savable.length; i++) {
        // One pure function builds the row, so what is saved here is exactly
        // what the segment builder reads back on "edit": each side's stop in
        // iso_ref and the length it took off in *_value_mm. Saved runs are
        // numbered 1..n without holes for the cuts left out.
        final seg = savable[i].renumbered(i + 1, savable[i].label);
        final row = segmentRowFor(
          seg,
          id: const Uuid().v4(),
          projectId: projectId,
          diameterMm: diameterMm,
          wallThicknessMm: wallMm,
          nowMs: now,
          spoolLabels: spoolLabels,
          fittings: fittings[seg.sourceId] ?? const [],
        );
        if (row == null) {
          // Unreachable while the gate holds; kept so a future change to it
          // can never silently write a segment with a missing column.
          throw StateError('segment ${seg.label} is incomplete');
        }
        rows.add(row);
      }
      final stamp = journal != null && journal.toInsert.isNotEmpty
          ? (await WelderIdentityService.instance.get())?.stamp ?? ''
          : '';
      if (!mounted || !session.isCurrent) return;
      await projectDao.insertWithSegments(project, rows,
          reviewedProjects: reviewed,
          numberDraft: _numberDraft,
          cutDraft: _cutDraft,
          journal: journal == null
              ? null
              : (dao: journalDao, plan: journal, stamp: stamp));
      if (!session.isCurrent) return;
    } catch (error) {
      debugPrint('Scan project import: ${error.runtimeType}');
      if (!mounted || !session.isCurrent) return;
      if (scroll.hasClients) scroll.jumpTo(0);
      setState(() {
        _saving = false;
        if (error is ScanProjectsChanged) {
          _saveError = _tr('Lista projektów tego ISO zmieniła się. Nic nie zapisano. Ponów zapis i sprawdź listę.',
              'Projects for this ISO changed. Nothing was saved. Retry and check the list.');
          return;
        }
        if (error is ScanCutsChanged) {
          _cutState = _CutStatus.conflict;
          _tabs.animateTo(0);
          if (_cutsScroll.hasClients) _cutsScroll.jumpTo(0);
          return;
        }
        if (error is ScanNumbersChanged) {
          _marks = _Marks.conflict;
          _saveError = _tr('Zmieniono numery spoin. Projekt nie został zapisany.',
              'Weld numbers changed. The project was not saved.');
          return;
        }
        _saveError = error is ScanJournalChanged
            ? _tr('Dziennik zmienił się po podglądzie. Nic nie zapisano. Ponów próbę i sprawdź numery spoin.',
                'The journal changed after preview. Nothing was saved. Try again and check the weld numbers.')
            : withJournal
                ? _tr('Nie zapisano projektu, cięć ani wpisów w dzienniku. Twoje poprawki są nadal na ekranie. Spróbuj ponownie.',
                    'The project, cuts and journal entries were not saved. Your edits are still here. Please try again.')
                : _tr('Nie udało się zapisać projektu. Żaden odcinek nie został zapisany. Spróbuj ponownie.',
                    'Could not save the project. No segments were saved. Please try again.');
      });
      await Haptic.error();
      return;
    }
    if (!mounted || !session.isCurrent) return;
    Haptic.saved();
    if (journal != null) {
      final created = journal.toInsert.length;
      final omitted = journal.omittedCount;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(_tr(
            'Dziennik spoin · dodano $created · pominięto $omitted',
            'Weld journal · $created added · $omitted skipped',
          )),
          duration: const Duration(seconds: 5),
        ));
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => openJournal
            ? WeldJournalScreen(cutProjectId: projectId)
            : CutListSummaryScreen(projectId: projectId),
      ),
    );
  }

  Future<void> _handoverQuote() async {
    if (_saving) return;
    await openScanQuoteHandover(
      context,
      scan: _reviewedScan,
      fallbackName: _nameCtrl.text.trim().isEmpty ? null : _nameCtrl.text.trim(),
      scanRef: widget.scanRef,
    );
  }

  Widget _journalPreview(WeldJournalImport journal, {bool showDrawing = true}) {
    final theme = Theme.of(context);
    final count = journal.toInsert.length;
    final skipped = journal.omittedCount;
    final uncertain = {
      for (final w in _welds)
        if (w.needsNumberCheck) w.number
    };
    final check = [
      for (final e in journal.toInsert)
        if (uncertain.contains(e.weldNo)) e.weldNo
    ];
    final chosenSizes = {
      for (final w in _welds)
        if (w.sizeSegmentId != null) w.number: _segmentById(w.sizeSegmentId),
    };
    final reviewed = {
      for (final w in _welds)
        if (w.reviewedFrom != null) w.number: _numberLabel(w)
    };
    final labels = [
      for (final entry in journal.toInsert)
        [
          reviewed[entry.weldNo] ?? entry.weldNo,
          if (entry.spool.isNotEmpty &&
              !(reviewed[entry.weldNo]?.contains(' · ${entry.spool}/') ?? false))
            entry.spool,
          if (chosenSizes[entry.weldNo] case final pipe?)
            entry.headerOd.isEmpty ? _sizeLabel(pipe)
                : "${_tr('Króciec ${pipe.label}', 'Branch ${pipe.label}')} · ${_sizeLabel(pipe)}",
          if (entry.headerOd.isNotEmpty)
            _tr('Rura główna Ø ${entry.headerOd} mm', 'Header Ø ${entry.headerOd} mm'),
        ].join(' · '),
    ];
    Widget notice(String reason, List<String> numbers) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('$reason · ${numbers.join(', ')}',
              style: TextStyle(
                  color: _ReviewInk(context).amber,
                  fontWeight: FontWeight.w600)),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (showDrawing) ...[
        Text(journal.drawingOrProject, style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
      ],
      Text(count == 0
          ? _tr('Bez nowych wpisów w dzienniku', 'No new journal entries')
          : _tr('Dziennik spoin: $count (Oczekuje)',
              'Weld journal: $count (Pending)')),
      if (check.isNotEmpty)
        notice(_tr('Sprawdź na rysunku', 'Check on the drawing'), check),
      if (labels.length > 4)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(_tr('Numery spoin i spoole', 'Weld numbers and spools')),
          children: [
            Align(
                alignment: Alignment.centerLeft, child: Text(labels.join('\n')))
          ],
        )
      else if (labels.isNotEmpty)
        Text(labels.join('\n'), style: theme.textTheme.titleSmall),
      if (skipped > 0) const SizedBox(height: 8),
      if (skipped > 0)
        Text(_tr('Pominięte spoiny · $skipped', 'Welds skipped · $skipped'),
            style: TextStyle(
                color: _ReviewInk(context).amber, fontWeight: FontWeight.w700)),
      if (journal.pendingSizes.isNotEmpty)
        notice(_tr('Pominięto bez wyboru wymiarów', 'Skipped until dimensions are chosen'),
            journal.pendingSizes),
      if (journal.pendingSpools.isNotEmpty)
        notice(_tr('Pominięto bez wyboru spoolu', 'Skipped until a spool is chosen'), journal.pendingSpools),
      if (journal.skipped.isNotEmpty)
        notice(
            _tr('Już w dzienniku', 'Already in the journal'), journal.skipped),
      if (journal.excluded.isNotEmpty)
        notice(_tr('Pominięto ręcznie', 'Skipped by choice'), journal.excluded),
      if (journal.repeated.isNotEmpty)
        notice(_tr('Powtórzone numery', 'Repeated numbers'), journal.repeated),
      if (journal.unlinked.isNotEmpty)
        notice(_tr('Brak powiązanych cięć', 'Missing matching cuts'),
            journal.unlinked),
      if (count == 0) ...[
        const SizedBox(height: 6),
        Text(_tr('Zapiszesz tylko projekt i cięcia.',
            'Only the project and cuts will be saved.')),
      ],
    ]);
  }

  Widget _compareRuns(PriorCut prior, List<RunSize> incoming, bool partial) {
    final result = RunComparison(prior.runs, incoming);
    final ink = _ReviewInk(context);
    final style = ink.theme.textTheme;
    String mm(double v) => v.toString().replaceFirst(RegExp(r'\.0$'), '');
    List<Widget> amounts(String label, Map<RunSize, int> rows) => [
          if (rows.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(label, style: style.labelLarge),
            for (final e in rows.entries)
              Text(
                  '${e.value} × CUT ${mm(e.key.cut)} mm · Ø${mm(e.key.od)} × ${mm(e.key.wall)} mm'),
          ],
        ];
    return ExpansionTile(
      key: ValueKey('scan-compare-${prior.id}'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 6),
      shape: const Border(),
      collapsedShape: const Border(),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(_tr('Porównaj wymiary', 'Compare dimensions'),
          style: style.labelLarge?.copyWith(color: ink.accent)),
      children: [
        if (partial)
          Text(
              _tr('Porównuję tylko odcinki gotowe do zapisu.',
                  'Only runs ready to save are compared.'),
              style: style.labelLarge?.copyWith(color: ink.amber)),
        Text(
            _tr('Zgodne wymiary · ${result.matching}',
                'Matching sizes · ${result.matching}'),
            style: style.titleSmall),
        ...amounts(
            _tr('Więcej na poprzedniej liście', 'Extra on the previous list'),
            result.previousOnly),
        ...amounts(_tr('Więcej na nowej liście', 'Extra on the new list'),
            result.incomingOnly),
        ...amounts(_tr('Na obu listach', 'On both lists'), result.common),
        const SizedBox(height: 8),
        Text(
            _tr('Porównanie obejmuje długość CUT, średnicę zewnętrzną i ściankę. Sprawdź materiał i oba końce na rysunku.',
                'Compares CUT length, outside diameter and wall. Check the material and both ends on the drawing.'),
            style: style.bodySmall),
      ],
    );
  }

  Future<void> _openPreviousList(ProjectDao dao, PriorCut selected,
      ProjectIdentity identity, ScrollController scroll) async {
    final session = widget.session;
    bool? unchanged;
    try {
      final current = await dao.scanHistory(widget.scanRef, identity.isoNo);
      unchanged = current.stillContains(selected);
    } catch (_) {
      // A read failure must never fall through to a new project insert.
    }
    if (!mounted || !session.isCurrent) return;
    final error = switch (unchanged) {
      true => null,
      false => _tr('Lista zmieniła się lub została usunięta. Ponów porównanie.',
          'The list has changed or was removed. Compare again.'),
      null => _tr('Nie udało się sprawdzić listy. Spróbuj ponownie.',
          'Could not check the list. Try again.'),
    };
    setState(() {
      _awaitingReview = false;
      _saving = false;
      _saveError = error;
    });
    if (error != null) {
      if (scroll.hasClients) scroll.jumpTo(0);
      return;
    }
    // Keep the unsaved review (including its active tab) under the list.
    // Coming back never resumes a previous save or journal import.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
        builder: (_) => CutListSummaryScreen(projectId: selected.id)));
  }

  Future<({bool save, PriorCut? open, WeldJournalImport? plan})?> _confirmSeparate(
      ScanCutHistory history,
      ProjectIdentity identity,
      List<PlannedSegment> savable,
      List<PlannedSegment> blocked,
      WeldJournalImport? journal,
      double diameterMm,
      double wallMm) {
    final ink = _ReviewInk(context);
    final text = ink.theme.textTheme;
    String revision(String? value) => value == null || value.isEmpty
        ? _tr('Brak rewizji', 'Revision unknown')
        : _tr('Rew. $value', 'Rev. $value');
    final runs = savable.length;
    final sizes = [
      for (final s in savable)
        (
          cut: s.cutMm!,
          od: s.diameterMm ?? diameterMm,
          wall: s.wallThicknessMm ?? wallMm
        ),
    ];
    final knownSource = ScanNumberDraft.sheetFor(widget.scanRef) != null;
    final sheet = _sheetCtrl.text.trim();
    Widget sheetLabel(String value, bool edited) =>
        Text(edited
            ? _tr('Arkusz po korekcie · $value', 'Corrected sheet · $value')
            : _tr('Arkusz wg skanu · $value', 'Scanned sheet · $value'),
            style: text.titleSmall);
    final prior = history.projects;
    final options = <String,List<String>>{};
    if (journal != null) {
      for (final mark in journal.candidates.keys) {
        final sources = history.distinctSources(sheet, journal.skippedSources[mark]);
        if (sources.isNotEmpty) options[mark] = sources;
      }
    }
    var preview = journal;
    return showOwnerBoundDialog<({bool save, PriorCut? open, WeldJournalImport? plan})>(
      context: context,
      builder: (ctx) => Dialog(
        key: const Key('iso-prior-projects'),
        backgroundColor: ink.card,
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        constraints: const BoxConstraints(maxWidth: 480),
        child: Scrollbar(
            thumbVisibility: true,
            child: SingleChildScrollView(
              primary: true,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                      _tr('Sprawdź istniejące listy cięć',
                          'Check existing cut lists'),
                      style: text.titleLarge),
                  const SizedBox(height: 10),
                  Text(_tr(
                      'Uniknij powtórnego cięcia. Poprzednie listy zostaną bez zmian.',
                      'Avoid cutting twice. Existing lists will stay unchanged.')),
                  for (final p in prior) ...[
                    const SizedBox(height: 12),
                    Container(
                      decoration: BoxDecoration(
                          color: ink.fitting,
                          borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.all(12),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.name.isEmpty
                                ? _tr('Projekt bez nazwy', 'Unnamed project')
                                : p.name, style: text.titleSmall),
                            Text([
                              if (p.drawing.isNotEmpty) p.drawing,
                              revision(p.revision),
                              _tr('Odcinki: ${p.runs.length}',
                                  'Runs: ${p.runs.length}'),
                            ].join(' · ')),
                            if (p.printedSheet case final value?)
                              sheetLabel(value, p.sheetEdited)
                            else if (p.sheetEdited)
                              Text(_tr('Usunięto numer arkusza', 'Sheet number cleared')),
                            if (p.line.isNotEmpty)
                              Text(_tr('Linia: ${p.line}', 'Line: ${p.line}')),
                            if (p.client.isNotEmpty)
                              Text(_tr('Klient: ${p.client}', 'Client: ${p.client}')),
                            if (p.spec.isNotEmpty)
                              Text(_tr('Klasa: ${p.spec}', 'Class: ${p.spec}')),
                            if (p.sameScan)
                              Text(_tr('Ten sam skan', 'Same scan'),
                                  style: text.labelLarge
                                      ?.copyWith(color: ink.amber))
                            else if (knownSource && p.sourceSheet != null)
                              Text(_tr('Inny skan · ten sam numer ISO',
                                  'Different scan · same ISO number'),
                                  style: text.labelLarge?.copyWith(color: ink.amber)),
                            if (journal?.skippedFor(p.id) case final marks?
                                when marks.isNotEmpty)
                              Text(
                                _tr('W dzienniku tej listy · ${marks.join(', ')}',
                                    'In this list’s journal · ${marks.join(', ')}'),
                                key: ValueKey('iso-prior-marks-${p.id}'),
                                style: text.labelLarge,
                              ),
                            _compareRuns(p, sizes, blocked.isNotEmpty),
                            OutlinedButton.icon(
                              key: ValueKey('iso-prior-open-${p.id}'),
                              icon: const Icon(Icons.list_alt, size: 20),
                              onPressed: () => Navigator.pop(ctx, (save: false, open: p, plan: null)),
                              label: Text(_tr('Otwórz tę listę', 'Open this list'),
                                  textAlign: TextAlign.center),
                            ),
                          ]),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(_tr('Nowa lista', 'New list'),
                      style: text.titleMedium?.copyWith(color: ink.accent)),
                  Text([
                    if (identity.isoNo case final number?) number,
                    revision(identity.isoRev),
                    _tr('Odcinki: $runs', 'Runs: $runs'),
                  ].join(' · ')),
                  if (sheet.isNotEmpty) sheetLabel(sheet, _sheetEdited)
                  else if (_sheetEdited)
                    Text(_tr('Usunięto numer arkusza', 'Sheet number cleared')),
                  if (identity.lineNo case final line?)
                    Text(_tr('Linia: $line', 'Line: $line')),
                  if (identity.client case final client?)
                    Text(_tr('Klient: $client', 'Client: $client')),
                  if (identity.spec case final spec?)
                    Text(_tr('Klasa: $spec', 'Class: $spec')),
                  if (blocked.isNotEmpty)
                    Text(
                        _tr('Pominę ${blocked.map((s) => "#${s.label}").join(", ")}. Dopisz je ręcznie.',
                            'Skipping ${blocked.map((s) => "#${s.label}").join(", ")}. Add these manually.'),
                        style: text.labelLarge?.copyWith(color: ink.amber)),
                  const SizedBox(height: 6),
                  Text(_tr('Nie przeniosę odhaczeń, wytopów ani zdjęć.',
                      'Saw ticks, heat numbers and photos won’t carry over.')),
                  if (journal != null) ...[
                    const Divider(height: 24),
                    StatefulBuilder(builder: (_, update) {
                      final current = preview!;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (journal.skipped.isNotEmpty)
                            Text(_tr(
                                'Porównaj arkusze i rewizje. Ten sam numer może oznaczać inną spoinę.',
                                'Compare sheets and revisions. The same number may refer to a different weld.')),
                          if (options.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(_tr('Zaznacz tylko odrębne spoiny.',
                                'Select only physically separate welds.'),
                                style: text.titleSmall),
                            for (final option in options.entries)
                              CheckboxListTile(
                                key: ValueKey('iso-separate-weld-${option.key}'),
                                contentPadding: EdgeInsets.zero,
                                controlAffinity: ListTileControlAffinity.leading,
                                title: Text(_tr('Dodaj ${option.key} na arkuszu $sheet',
                                    'Add ${option.key} on sheet $sheet')),
                                subtitle: Text(_tr('W dzienniku · ${option.value.join(', ')}',
                                    'In journal · ${option.value.join(', ')}')),
                                value: current.separate.contains(option.key),
                                onChanged: (yes) => update(() {
                                  final next = current.separate.toSet();
                                  if (yes == true) {
                                    next.add(option.key);
                                  } else {
                                    next.remove(option.key);
                                  }
                                  preview = journal.chooseSeparate(next, sheet);
                                }),
                              ),
                          ],
                          if (journal.skipped.isNotEmpty) const SizedBox(height: 12),
                          _journalPreview(current, showDrawing: identity.isoNo == null),
                        ],
                      );
                    }),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('iso-prior-back'),
                    onPressed: () => Navigator.pop(ctx, (save: false, open: null, plan: null)),
                    child: Text(
                        blocked.isEmpty
                            ? _tr('Wróć do skanu', 'Back to scan')
                            : _tr('Sprawdź pominięte', 'Review skipped cuts'),
                        textAlign: TextAlign.center),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton(
                    key: const Key('iso-prior-save'),
                    onPressed: () => Navigator.pop(ctx, (save: true, open: null, plan: preview)),
                    child: Text(
                        blocked.isEmpty
                            ? _tr('Zapisz osobną listę', 'Save separate list')
                            : _tr('Zapisz osobno $runs z ${_segments.length}',
                                'Save $runs of ${_segments.length} separately'),
                        textAlign: TextAlign.center),
                  ),
                ],
              ),
            )),
      ),
    );
  }

  /// Summary before a save that leaves cuts out or writes journal entries —
  /// spec §2 rule 5: a change of data is summarised and confirmed.
  Future<bool?> _confirmSave(List<PlannedSegment> savable,
      List<PlannedSegment> blocked, WeldJournalImport? journal) {
    return showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _ReviewInk(context).card,
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        constraints: const BoxConstraints(maxWidth: 480),
        title: Text(blocked.isEmpty
            ? _tr('Zapisać projekt?', 'Save the project?')
            : _tr('Niepełna lista cięć', 'Incomplete cut list')),
        content: Scrollbar(
          thumbVisibility: true,
          child: SingleChildScrollView(
            primary: true,
            padding: const EdgeInsets.only(right: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_tr(
                  'Zapiszę ${savable.length} z ${savable.length + blocked.length} '
                      'odcinków.',
                  'Saving ${savable.length} of '
                      '${savable.length + blocked.length} runs.',
                )),
                if (blocked.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _tr(
                      'Pominę ${blocked.map((s) => "#${s.label}").join(", ")}. '
                          'Po zapisie trzeba je będzie dopisać ręcznie.',
                      'Skipping ${blocked.map((s) => "#${s.label}").join(", ")}. '
                          'After saving, you’ll need to add these cuts manually.',
                    ),
                    style: TextStyle(color: _ReviewInk(context).amber),
                  ),
                ],
                if (journal != null) ...[
                  const SizedBox(height: 8),
                  _journalPreview(journal),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (blocked.isNotEmpty) ...[
            TextButton(
              key: const Key('scan-save-ready'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr(
                'Zapisz tylko ${savable.length} z ${_segments.length}',
                'Save only ${savable.length} of ${_segments.length}',
              )),
            ),
            FilledButton(
              key: const Key('scan-check-excluded'),
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(_tr('Sprawdź pominięte', 'Review skipped cuts'),
                  textAlign: TextAlign.center),
            ),
          ] else ...[
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(_tr('Wróć', 'Back')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                  journal?.toInsert.isEmpty == true
                      ? _tr('Zapisz tylko projekt', 'Save project only')
                      : _tr('Zapisz', 'Save'),
                  textAlign: TextAlign.center),
            ),
          ],
        ],
      ),
    );
  }

  // ── Editing dialogs ─────────────────────────────────────────────────────

  String _spoolName(String id) => _spoolIndex.labels[id] ?? id;

  Future<void> _editSpool(PlannedSegment seg) async {
    final marks = <String, List<String>>{};
    final source = {for (final part in _scan.segments) part.id: part.spoolId};
    for (final id in seg.sourceParts) {
      for (final spool in _spoolIndex.options(source[id])) {
        (marks[spool] ??= []).add(id);
      }
    }
    if (marks.isEmpty) {
      for (final c in _scan.components) {
        if (c.id == seg.start.componentId || c.id == seg.end.componentId) {
          for (final spool in _spoolIndex.options(c.spoolId)) {
            (marks[spool] ??= []).add(c.id);
          }
        }
      }
    }
    if (marks.length < 2) return;
    final repeated = marks.keys.any(_spoolIndex.hasRepeatedLabel);
    String reference(String id) {
      final others =
          _segments.where((s) => s.spoolId == id && s.sourceId != seg.sourceId);
      if (others.isEmpty) {
        return _tr(
            'Brak innych przypisanych odcinków', 'No other assigned runs');
      }
      return [
        _tr('Inne odcinki', 'Other runs'),
        for (final s in others.take(2))
          [
            if (s.dn != null) 'DN ${s.dn}',
            if (s.cutMm != null) 'CUT ${_fmt(s.cutMm)} mm' else s.label,
          ].join(' · '),
        if (others.length > 2) '+${others.length - 2}',
      ].join('\n');
    }

    final result = await _chooseJournalOrPipeValue(
      title: _tr('Wybierz spool', 'Choose spool'),
      instruction: repeated
          ? _tr(
              'Oznaczenie się powtarza. W nawiasach są identyfikatory ze skanu. Porównaj odcinki z rysunkiem. W razie wątpliwości anuluj.',
              'The mark is repeated. Brackets show scan IDs. Compare the runs with the drawing. Cancel if unsure.')
          : _tr(
              'Sprawdź oznaczenie całej rury. Jeśli rysunek pokazuje osobne rury, anuluj wybór.',
              'Check the mark for the whole pipe on the drawing. Cancel if the drawing shows separate pipes.'),
      selected: seg.spoolId,
      choices: {
        for (final mark in marks.entries)
          mark.key: repeated
              ? reference(mark.key)
              : mark.value.length == 1
                  ? _tr('Odcinek · ${mark.value.single}',
                      'Span · ${mark.value.single}')
                  : _tr('Odcinki · ${mark.value.join(", ")}',
                      'Spans · ${mark.value.join(", ")}'),
      },
    );
    if (result == null || !mounted || !widget.session.isCurrent) return;
    _apply(() => _segSpool[seg.sourceId] = result);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.session.isCurrent) return;
      final anchor = _segmentAnchors[seg.sourceId]?.currentContext;
      if (anchor != null) Scrollable.ensureVisible(anchor, alignment: .06);
    });
  }

  Future<void> _editWeldSpool(PlannedWeld weld) async {
    final check = weld.spoolReview!;
    String pipeLabels(String option) => weld.segmentIds
        .map(_segmentById)
        .whereType<PlannedSegment>()
        .where((s) => s.spoolId == option)
        .map((s) => [
              s.label,
              if (s.dn != null) 'DN ${s.dn}',
              if (s.cutMm != null) 'CUT ${_fmt(s.cutMm)} mm',
            ].join(' · '))
        .join(', ');
    final result = await _chooseJournalOrPipeValue(
      title:
          _tr('Spool spoiny ${weld.number}', 'Spool for weld ${weld.number}'),
      instruction: _tr(
          'Porównaj oznaczenia na rysunku. Zmienisz tylko wpis spoiny w dzienniku. Oznaczenie rury pozostanie bez zmian.',
          'Check the marks on the drawing. This choice applies only to the weld journal. The pipe keeps its mark.'),
      selected: weld.spoolId,
      choices: {
        for (final option in check.options)
          option: option == check.printed || pipeLabels(option).isEmpty
              ? _tr('Odczyt przy spoinie', 'Read at the weld')
              : "${_tr('Rura', 'Pipe')} · ${pipeLabels(option)}",
      },
    );
    if (result == null || !mounted || !widget.session.isCurrent) return;
    _apply(() => _weldSpool[check.key] = result);
  }

  String _sizeLabel(PlannedSegment s) => [
        if (s.dn != null) 'DN ${s.dn}',
        if (s.diameterMm != null) 'Ø ${_fmt(s.diameterMm)} mm',
        if (s.wallThicknessMm != null) 't ${_fmt(s.wallThicknessMm)} mm',
        if (s.dn == null && s.diameterMm == null && s.wallThicknessMm == null)
          _tr('Brak wymiarów', 'Dimensions missing'),
      ].join(' · ');

  String _pairSize(PlannedSegment pipe) =>
      _sizeLabel(pipe)
          .replaceAll(' mm', '\u00a0mm')
          .replaceAll('Ø ', 'Ø\u00a0')
          .replaceAll('t ', 't\u00a0');

  List<PlannedSegment> _sizeOptions(PlannedWeld weld, {PlannedSegment? branch}) {
    final pipes = weld.segmentIds.map(_segmentById).whereType<PlannedSegment>().toList();
    if (!weld.isBranch) return pipes;
    bool matches(PlannedSegment side, PlannedSegment main) =>
        validBranchPair(side, main, requiredHeaderId: weld.requiredHeaderId);
    return [
      for (final pipe in pipes)
        if (branch == null
            ? pipes.any((main) => matches(pipe, main))
            : matches(branch, pipe)) pipe,
    ];
  }

  // A single, physically connected pair needs one comparison, not two
  // separate pickers with one option each. Never accept it on opening.
  Future<void> _reviewOutletPair(PlannedWeld weld, PlannedSegment branch,
      PlannedSegment header) async {
    final path = widget.imagePath;
    final key = weld.sizeReviewKey!;
    Widget dialog(BuildContext ctx) {
      final ink = _ReviewInk(ctx);
      final title = _tr('Para rur · ${weld.number}', 'Pipe pair · ${weld.number}');
      final fields = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_tr('Porównaj oba odcinki z rysunkiem.',
              'Check both runs against the drawing.')),
          for (final (label, pipe) in [
            (_tr('Króciec', 'Branch'), branch),
            (_tr('Rura główna', 'Header'), header),
          ])
            Container(
              key: ValueKey('scan-pair-${pipe.sourceId}'),
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: ink.fitting,
                  borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('$label · #${pipe.label}',
                    style: TextStyle(color: ink.accent, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(_pairSize(pipe), style: const TextStyle(fontWeight: FontWeight.w700)),
                if (_gate.blocked.contains(pipe))
                  Text(_tr('CUT do sprawdzenia', 'Check cut'),
                      style: TextStyle(color: ink.amber))
                else if (pipe.cutMm != null)
                  Text('CUT ${_fmt(pipe.cutMm)} mm'),
              ]),
            ),
        ],
      );
      final actions = [
        TextButton(onPressed: () => Navigator.pop(ctx),
            child: Text(_tr('Anuluj', 'Cancel'))),
        FilledButton(
          key: Key(weld.needsSizeCheck ? 'scan-apply-size' : 'scan-revoke-size'),
          onPressed: () => Navigator.pop(ctx, weld.needsSizeCheck),
          child: Text(weld.needsSizeCheck ? _tr('Potwierdź', 'Confirm')
              : _tr('Cofnij wybór', 'Undo selection')),
        ),
      ];
      if (path != null) {
        return ScanPhotoComparison(
            path: path, title: title, fields: fields, actions: actions);
      }
      return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          scrollable: true, title: Text(title), content: fields, actions: actions);
    }
    final accept = path == null
        ? await showOwnerBoundDialog<bool>(context: context, builder: dialog)
        : await Navigator.of(context)
            .push(ownerBoundPageRoute<bool>(builder: dialog));
    if (accept == null || !mounted || !widget.session.isCurrent) return;
    _apply(() {
      if (accept) {
        _weldSize[key] = branch.sourceId;
        _weldHeader[key] = header.sourceId;
      } else {
        _weldSize.remove(key);
        _weldHeader.remove(key);
      }
    });
    _focusWeld(key);
  }

  Future<void> _editWeldSize(PlannedWeld weld) async {
    final key = weld.sizeReviewKey!;
    if (weld.requiredHeaderId != null) {
      final branch = _sizeOptions(weld).singleOrNull;
      if (branch == null) return;
      final header = _sizeOptions(weld, branch: branch).singleOrNull;
      if (header != null) await _reviewOutletPair(weld, branch, header);
      return;
    }
    Future<String?> choose(String title, String instruction,
        List<PlannedSegment> pipes, String? selected, {bool next = false}) {
      final dimensions = {
        for (final s in pipes)
          s.sourceId: weld.isBranch ? _pairSize(s) : _sizeLabel(s),
      };
      return _chooseJournalOrPipeValue(
        title: title,
        instruction: instruction,
        selected: dimensions.containsKey(selected) ? selected : null,
        next: next,
        dimensions: dimensions,
        choices: {
          for (final s in pipes)
            s.sourceId: [
              _tr('Odcinek ${s.label}', 'Run ${s.label}'),
              if (s.cutMm != null) 'CUT ${_fmt(s.cutMm)} mm',
            ].join(' · '),
        },
      );
    }
    final result = await choose(
      weld.isBranch ? _tr('1/2 · Króciec', '1/2 · Branch') :
          _tr('Wymiary spoiny ${weld.number}', 'Weld dimensions ${weld.number}'),
      weld.isBranch ? _tr('${weld.number} · Wskaż odgałęzienie na rysunku.',
          '${weld.number} · Choose the branch shown on the drawing.') :
          _tr('Wskaż rurę przy spoinie. Sprawdź średnicę (Ø) i ściankę (t). Wybór dotyczy tylko dziennika.',
          'Select the pipe at the weld. Check diameter (Ø) and wall (t). Only the journal entry will change.'),
      _sizeOptions(weld), weld.sizeSegmentId, next: weld.isBranch,
    );
    if (result == null || !mounted || !widget.session.isCurrent) return;
    String? main;
    if (weld.isBranch) {
      final branch = _segmentById(result)!;
      final label = '${branch.label} · ${_pairSize(branch)}';
      main = await choose(
        _tr('2/2 · Rura główna', '2/2 · Header'),
        _tr('Króciec $label\nWskaż rurę, do której dochodzi króciec.',
            'Branch $label\nSelect the pipe the branch joins.'),
        _sizeOptions(weld, branch: branch),
        result == weld.sizeSegmentId ? weld.headerSegmentId : null,
      );
      if (main == null || !mounted || !widget.session.isCurrent) return;
    }
    _apply(() {
      _weldSize[key] = result;
      if (main != null) _weldHeader[key] = main;
    });
    _focusWeld(key);
  }

  void _focusWeld(String key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.session.isCurrent || _tabs.index != 1) return;
      final card = _weldAnchors[key]?.currentContext;
      if (card != null) Scrollable.ensureVisible(card, alignment: .06);
    });
  }

  Future<String?> _chooseJournalOrPipeValue({
    required String title,
    required String instruction,
    required Map<String, String> choices,
    Map<String, String>? dimensions,
    bool next = false,
    required String? selected,
  }) async {
    final path = widget.imagePath;
    Widget dialog(BuildContext ctx) => StatefulBuilder(builder: (ctx, update) {
          final ink = _ReviewInk(ctx);
          final fields = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(instruction),
              for (final mark in choices.entries)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Material(
                    clipBehavior: Clip.antiAlias,
                    color: selected == mark.key
                        ? ink.accent.withValues(alpha: .12)
                        : ink.fitting,
                    borderRadius: BorderRadius.circular(12),
                    child: ListTile(
                      key: ValueKey(dimensions == null
                          ? 'scan-spool-choice-${mark.key}'
                          : 'scan-size-choice-${mark.key}'),
                      selected: selected == mark.key,
                      selectedColor: ink.accent,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      title: Text(dimensions?[mark.key] ?? _spoolName(mark.key),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      subtitle: Text(mark.value),
                      trailing: Icon(selected == mark.key
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off),
                      onTap: () => update(() => selected = mark.key),
                    ),
                  ),
                ),
            ],
          );
          final actions = [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(_tr('Anuluj', 'Cancel'))),
            FilledButton(
              key: dimensions == null
                  ? const Key('scan-apply-spool')
                  : const Key('scan-apply-size'),
              onPressed:
                  selected == null ? null : () => Navigator.pop(ctx, selected),
              child: Text(next ? _tr('Dalej', 'Next') : _tr('Potwierdź', 'Confirm')),
            ),
          ];
          if (path != null) {
            return ScanPhotoComparison(
                path: path, title: title, fields: fields, actions: actions);
          }
          return AlertDialog(
              scrollable: true,
              title: Text(title),
              content: fields,
              actions: actions);
        });
    return path == null
        ? await showOwnerBoundDialog<String>(context: context, builder: dialog)
        : await Navigator.of(context)
            .push(ownerBoundPageRoute<String>(builder: dialog));
  }

  Widget _headerSpan(BuildContext ctx, AiSegment part, int index, int count) {
    final ink = _ReviewInk(ctx);
    final mm = scanDimensionMm(part);
    final raw = part.rawDimension?.trim() ?? '';
    final mismatch = scanDimensionMismatch(part);
    final uncertain = !part.userConfirmed && part.confidence != AiConfidence.high;
    final formula = scanProjectionFormula(part);
    final check = mismatch || uncertain || mm == null ||
        (!part.userConfirmed && scanProjectionMismatch(part));
    final where = index == 0 ? _tr('Początek', 'Start') :
        index == count - 1 ? _tr('Koniec', 'End') :
        _tr('Między odejściami', 'Between outlets');
    final value = mm == null ? _tr('Brak wymiaru', 'Missing dimension') : '${_fmt(mm)} mm';
    final label = raw.isEmpty || raw == _fmt(mm) ? value :
        mismatch ? _tr('Rysunek $raw · odczyt $value', 'Drawing $raw · reading $value') :
        mm == null ? '$raw · $value' : '$raw = $value';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: check ? ink.amber.withValues(alpha:.11) : ink.fitting,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: ValueKey('scan-span-${part.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          title: Text('${part.id} · $where', style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: ink.secondary)),
            if (formula != null)
              Text(_tr('Z rzutów · $formula mm', 'From projections · $formula mm')),
            if (formula == null && part.projections.isNotEmpty)
              Text(_tr('Sprawdź rzuty na rysunku', 'Check the projections on the drawing')),

            if (check || part.userConfirmed)
              Text(check ? _tr('Sprawdź wymiar', 'Check dimension') : _tr('Potwierdzono', 'Confirmed'),
                  style: TextStyle(color: check ? ink.amber : ink.green, fontWeight: FontWeight.w700)),
          ]),
          trailing: Icon(check ? Icons.warning_amber_rounded : Icons.edit_outlined,
              color: check ? ink.amber : ink.accent),
          onTap: () => Navigator.pop(ctx, part),
        ),
      ),
    );
  }

  Future<void> _editDimension(PlannedSegment seg) async {
    FocusManager.instance.primaryFocus?.unfocus();
    var partId = seg.sourceId;
    var initial = seg.isoExpr?.trim().isNotEmpty == true
        ? seg.isoExpr!.trim()
        : (seg.isoMm != null ? _fmt(seg.isoMm) : '');
    if (seg.sourceParts.length > 1) {
      // A header may cross several takeoffs. Correct one printed span at a time.
      final parts = [
        for (final id in seg.sourceParts)
          _scan.segments.where((s) => s.id == id).firstOrNull,
      ].whereType<AiSegment>().toList();
      final picked = await showOwnerBoundBottomSheet<AiSegment>(
        context: context,
        backgroundColor: _ReviewInk(context).card,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .85),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              shrinkWrap: true,
              children: [
                Text(_tr('Jedna rura główna', 'One continuous pipe'),
                    style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 6),
                Text(_tr('Wybierz wymiar między punktami na rysunku.',
                    'Choose a span to check on the drawing.')),
                const SizedBox(height: 10),
                for (final (index, part) in parts.indexed)
                  _headerSpan(ctx, part, index, parts.length),
                TextButton(onPressed: () => Navigator.pop(ctx),
                    child: Text(_tr('Anuluj', 'Cancel'))),
              ],
            ),
          ),
        ),
      );
      if (picked == null) return;
      partId = picked.id;
      initial = picked.rawDimension?.trim() ?? '';
      if (initial.isEmpty && scanDimensionMm(picked) != null) {
        initial = isoLengthExpression(scanDimensionMm(picked)!);
      }
    }
    if (!mounted || !widget.session.isCurrent) return;
    final path = widget.imagePath;
    final source = _scan.segments.where((s) => s.id == partId).firstOrNull;
    final editor = _DimensionDialog(
      seqNo: seg.seqNo,
      label: seg.sourceParts.length > 1 ? '${seg.label} · $partId' : seg.label,
      initial: initial,
      imagePath: path,
      readMm: source?.dimensionMm,
      projection: source == null ? null : scanProjectionFormula(source),
      projectedMm: source == null ? null : scanProjectedMm(source),
      endpoints: [
        for (final start in [true, false])
          '${start ? _tr("Początek", "Start") : _tr("Koniec", "End")} · '
          '${_endpointLabel(start ? seg.start : seg.end)}'
          '${seg.stops == null || (start ? seg.start : seg.end).isOpenEnd ? "" : " · ${endpointDeductionText(seg, start: start, polish: !_isEnglish)}"}',
      ],
    );
    final value = path == null
        ? await showOwnerBoundDialog<({double mm, String expr})>(
            context: context, builder: (_) => editor)
        : await Navigator.of(context).push(
            ownerBoundPageRoute<({double mm, String expr})>(
                builder: (_) => editor));
    if (value == null || !mounted || !widget.session.isCurrent) return;
    _setDimension(partId, value.mm, value.expr);
    if (path != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.session.isCurrent) return;
        final anchor = _segmentAnchors[seg.sourceId]?.currentContext;
        if (anchor != null) {
          Scrollable.ensureVisible(anchor, alignment: 0.06);
        }
      });
    }
  }

  Future<void> _measureEnd(PlannedSegment seg, ScanEndpoint endpoint) async {
    final id = endpoint.componentId!;
    final key = ScanFitterInput.takeoutKey(id, seg.sourceId);
    final sizes = _plan.fittingSizes[id];
    if (sizes == null) return;
    final size = [
      if (seg.dn != null) 'DN${seg.dn}',
      if (seg.diameterMm != null) 'Ø ${_fmt(seg.diameterMm)}',
      if (seg.wallThicknessMm != null) 't ${_fmt(seg.wallThicknessMm)} mm',
    ].join(' · ');
    final previous = ScanPlan.measuredPipe(_measuredSizes[key], seg.sourceId);
    final to = _tr('na', 'to');
    final transition = switch (previous) {
      final old? when old.dn != null && seg.dn != null && old.dn != seg.dn =>
        'DN${old.dn} $to DN${seg.dn}',
      final old? when old.od != null && seg.diameterMm != null && old.od != seg.diameterMm =>
        'Ø ${_fmt(old.od)} $to ${_fmt(seg.diameterMm)} mm',
      final old? when old.wall != null && seg.wallThicknessMm != null && old.wall != seg.wallThicknessMm =>
        't ${_fmt(old.wall)} $to ${_fmt(seg.wallThicknessMm)} mm',
      _ => size,
    };
    final checking = endpoint.recheckMeasurement;
    var clear = false;
    final mm = await _askNumber(
      title: endpoint.isAxial
          ? _tr('Od osi do czoła · ${_endpointLabel(endpoint)}',
              'Centre to face · ${_endpointLabel(endpoint)}')
          : _tr('Długość korpusu · ${_endpointLabel(endpoint)}',
              'Body length · ${_endpointLabel(endpoint)}'),
      help: checking
          ? _tr('$transition\nPotwierdź lub zmień pomiar.',
              '$transition\nCheck or edit the value.')
          : endpoint.missingPl != null && !_isEnglish
              ? endpoint.missingPl!
              : (endpoint.missingEn ??
                  _tr('Wartość z karty producenta albo z pomiaru.',
                      'From the manufacturer\'s data sheet or measured.')),
      initial: _takeouts[key],
      onClear: _takeouts.containsKey(key) ? () => clear = true : null,
      unit: 'mm',
    );
    if (!mounted || !widget.session.isCurrent || sizes != _plan.fittingSizes[id]) return;
    if (clear) {
      _apply(() {
        _takeouts.remove(key);
        _measuredSizes.remove(key);
      });
    } else if (mm != null) {
      _apply(() {
        _takeouts[key] = mm;
        _measuredSizes[key] = sizes;
      });
    }
  }

  Future<void> _editEnd(PlannedSegment seg, {required bool isStart}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final endpoint = isStart ? seg.start : seg.end;
    final canType = seg.dnConflict == null && endpoint.componentId != null &&
        endpoint.isResolved &&
        (endpoint.isAxial || endpoint.isPhysical);
    final picked = await showOwnerBoundBottomSheet<_TypeChoice>(
      context: context,
      backgroundColor: _ReviewInk(context).card,
      isScrollControlled: true,
      builder: (ctx) => _TypePickerSheet(
        title: isStart
            ? _tr('Początek odcinka ${seg.label}',
                'Start of segment ${seg.label}')
            : _tr('Koniec odcinka ${seg.label}', 'End of segment ${seg.label}'),
        current: _currentFitting(endpoint),
        offerTypedValue: canType,
        typedValueLabel: endpoint.isAxial
            ? _tr('Wpisz take-out od osi do końca',
                'Type the take-out from centre to end')
            : _tr('Wpisz długość korpusu ręcznie', 'Type the body length'),
        tr: _tr,
      ),
    );
    if (picked == null || !mounted || !widget.session.isCurrent) return;
    if (identical(picked, _currentFitting(endpoint))) return;
    if (picked.typedValue) {
      await _measureEnd(seg, endpoint);
      return;
    }
    // Opening one end detaches that pipe only. Replacing a shared
    // component changes every connected pipe, including merged headers.
    final id = endpoint.componentId;
    final header = id == null ? null : _segments.where(
        (pipe) => pipe != seg && isHeaderAt(pipe, _scan, id)).firstOrNull;
    final detachOutlet = header != null;
    if (header != null) {
      // The outlet belongs to the through pipe. Retyping it in place would
      // split one approved header into several cuts, with no change to ISO.
      if (picked.type == 'olet') return;
      final size = _pairSize(header);
      final name = _tr(picked.pl, picked.en);
      final ok = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          scrollable: true,
          title: Text(_tr('Odłączyć króciec?', 'Disconnect branch?')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('#${seg.label} · $id / $name',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              Text(_tr('Rura główna #${header.label} pozostanie w całości. Odłączona spoina BR nie trafi do dziennika.',
                  'Header #${header.label} will stay in one piece. The disconnected BR weld will be skipped in the journal.')),
              const SizedBox(height: 4),
              Text(size, style: Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height: 10),
              Text(_tr('Jeśli zmieniasz element po drugiej stronie króćca, anuluj i wybierz drugi koniec.',
                  'To change the fitting on the opposite side of the branch, cancel and select its other end.')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false),
                child: Text(_tr('Anuluj', 'Cancel'))),
            FilledButton(
              key: const Key('scan-confirm-detach'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr('Odłącz króciec', 'Disconnect branch')),
            ),
          ],
        ),
      );
      if (!mounted || !widget.session.isCurrent || ok != true) return;
    }
    final affected = <PlannedSegment>[
      seg,
      if (!detachOutlet && id != null && id.isNotEmpty && picked.type != null)
        for (final pipe in _segments)
          if (pipe.sourceId != seg.sourceId &&
              (pipe.start.componentId == id || pipe.end.componentId == id))
            pipe,
    ];
    if (affected.length > 1) {
      final ok = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          title: Text(_tr('Wspólny element', 'Shared fitting')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$id · ${_tr(picked.pl, picked.en)}',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Text(_tr('Przeliczę te odcinki. Usunę ręczne odjęcia dla tego elementu i wybrane odniesienia wymiarów.',
                  'These pipes will be recalculated. This clears manual take-outs for this fitting and the selected dimension references.')),
              for (final pipe in affected)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text([
                    '#${pipe.label}',
                    if (pipe.cutMm != null) _tr('obecny CUT ${_fmt(pipe.cutMm)} mm', 'current CUT ${_fmt(pipe.cutMm)} mm'),
                    if (_takeouts[ScanFitterInput.takeoutKey(id!, pipe.sourceId)] case final mm?)
                      _tr('ręcznie ${_fmt(mm)} mm', 'manual ${_fmt(mm)} mm'),
                  ].join(' · ')),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx,false), child: Text(_tr('Anuluj', 'Cancel'))),
            FilledButton(
              key: const Key('scan-confirm-shared'),
              onPressed: () => Navigator.pop(ctx,true),
              child: Text(_tr('Zmień i przelicz', 'Apply and recalculate')),
            ),
          ],
        ),
      );
      if (!mounted || !widget.session.isCurrent || ok != true) return;
    }
    _setEndComponent(
      seg,
      affected: affected,
      detachOutlet: detachOutlet,
      isStart: isStart,
      type: picked.type,
      valveType: picked.valveType,
    );
  }

  void _resizeReducer(String id, ReducerSize? size) {
    _apply(() {
      if (size == null) {
        _reducers.remove(id);
      } else {
        _reducers[id] = size;
      }
      // A face-to-face measurement belongs to the old body.
      for (final pipe in _segments) {
        if (pipe.start.componentId != id && pipe.end.componentId != id) continue;
        final key = ScanFitterInput.takeoutKey(id, pipe.sourceId);
        _takeouts.remove(key);
        _measuredSizes.remove(key);
        _refChoice.remove(pipe.sourceId);
      }
    });
    if (size == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.session.isCurrent || _tabs.index != 0) return;
      final anchor = _reducerAnchors[id]?.currentContext;
      if (anchor != null) Scrollable.ensureVisible(anchor, alignment: .08);
    });
  }

  Future<void> _reviewReducer(ScanReducerMismatch r) async {
    final first = _segments.singleWhere((s) => s.sourceId == r.a.id);
    final second = _segments.singleWhere((s) => s.sourceId == r.b.id);
    final a = r.a.dn, b = r.b.dn;
    final ReducerSize? size = a == null || b == null || a == b
        ? null : a > b ? (large: a, small: b) : (large: b, small: a);
    final action = await showOwnerBoundDialog<_ReducerAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        title: Text(_tr('Redukcja ${r.id}', 'Reducer ${r.id}')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(r.size, style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(r.large == null || r.small == null
                ? _tr('Brakuje rozmiaru redukcji. Sprawdź na rysunku DN obu rur.',
                    'Reducer size incomplete. Check both pipe sizes on the drawing.')
                : _tr('Porównaj oba końce z rysunkiem. Wybierz rurę, żeby poprawić DN.',
                    'Compare both ends with the drawing. Select a pipe to change its DN.')),
            for (final (leg, pipe, choice) in [
              (r.a, first, _ReducerAction.first),
              (r.b, second, _ReducerAction.second),
            ])
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  key: ValueKey('scan-reducer-side-${pipe.sourceId}'),
                  onPressed: () => Navigator.pop(ctx, choice),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text('${_tr('Rura #${pipe.label}', 'Pipe #${pipe.label}')} · DN${leg.dn ?? "?"}'),
                ),
              ),
            const Divider(height: 28),
            if (size != null) ...[
              Text(_tr('Jeśli obie rury są poprawne, potwierdź rozmiar redukcji z rysunku. Sprawdź ponownie jej odjęcia.',
                  'If both pipes are correct, confirm the reducer size on the drawing. Recheck its deductions.')),
              const SizedBox(height: 10),
              FilledButton(
                key: const ValueKey('scan-reducer-confirm'),
                onPressed: () => Navigator.pop(ctx, _ReducerAction.resize),
                child: Text('${_tr('Zmień redukcję na', 'Change reducer to')} DN${size.large} × DN${size.small}', textAlign: TextAlign.center),
              ),
            ] else
              Text(_tr('Redukcja wymaga dwóch różnych DN. Jeśli to inny element, zmień jego typ na końcu odcinka.',
                  'A reducer needs two different sizes. For a different fitting, change its type at the pipe end.')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),
              child: Text(_tr('Anuluj', 'Cancel'))),
        ],
      ),
    );
    if (!mounted || !widget.session.isCurrent || action == null) return;
    if (action == _ReducerAction.resize) {
      if (size != null) _resizeReducer(r.id, size);
    } else {
      await _editSize(action == _ReducerAction.first ? first : second);
    }
  }

  Future<void> _editSize(PlannedSegment seg) async {
    final zone = _plan.sizeZones[seg.sourceId];
    final group = [
      for (final pipe in _segments)
        if (pipe.sourceId == seg.sourceId ||
            (zone != null && _plan.sizeZones[pipe.sourceId] == zone)) pipe,
    ];
    final hasChoice = group.any((pipe) => _segDn.containsKey(pipe.sourceId));
    final updateProject = _automaticSize && group.length == _segments.length;
    final conflict = seg.dnConflict;
    final marks = conflict?.choices ?? const <int>[];
    final labels = {for (final pipe in group) pipe.sourceId: '#${pipe.label}'};
    String markSource(int dn) {
      final hints = conflict?.reducerHints;
      if (hints != null && hints.isNotEmpty) {
        final ids = hints.keys.where((id) => hints[id] == dn).join(', ');
        return _tr('Redukcja $ids', 'Reducer $ids');
      }
      final reducer = conflict?.reducer;
      if (reducer != null) {
        final other = group.any((pipe) => pipe.sourceId == reducer.a.id)
            ? reducer.b.dn : reducer.a.dn;
        if (other == dn) return _tr('DN drugiej rury', 'Other pipe size');
        return _tr('Redukcja ${reducer.id}', 'Reducer ${reducer.id}');
      }
      final ids = conflict?.sources[dn];
      if (ids == null) return _tr('Na odcinku', 'On the run');
      return ids.map((id) => labels[id] ?? id).join(', ');
    }
    final options = [
      for (final dn in marks)
        ...kPipeWalls.where((r) => r.dn == dn),
      for (final row in kPipeWalls)
        if (!marks.contains(row.dn)) row,
    ];
    final choice = await showOwnerBoundBottomSheet<({int? dn, bool wall})>(
      context: context,
      backgroundColor: _ReviewInk(context).card,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.8),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(_tr('Rozmiar odcinka ${seg.label}', 'Size of run ${seg.label}'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
              if (seg.dn != null)
                ListTile(
                  key: const Key('scan-set-wall'),
                  leading: const Icon(Icons.straighten),
                  title: Text(_tr('Ścianka tego odcinka', 'Wall of this run')),
                  subtitle: Text('DN${seg.dn}  ·  ${seg.wallThicknessMm == null
                      ? _tr("Wpisz grubość", "Enter thickness")
                      : "${_fmt(seg.wallThicknessMm)} mm"}'),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => Navigator.pop(ctx, (dn: null, wall: true)),
                ),
              if (hasChoice)
                ListTile(
                  key: const Key('scan-restore-dn'),
                  leading: const Icon(Icons.restore),
                  title: Text(_tr('Cofnij wybór DN', 'Reset selected DN')),
                  onTap: () => Navigator.pop(ctx, (dn: null, wall: false)),
                ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Text(
                  group.length > 1
                      ? _tr('Wspólna średnica dla odcinków: ${group.map((p) => p.label).join(", ")}.',
                          'Shared size for runs: ${group.map((p) => p.label).join(", ")}.')
                      : _tr('Wybierz DN z rysunku.', 'Select the DN on the drawing.'),
                  style: TextStyle(fontSize: 13, color: _ReviewInk(context).secondary),
                ),
              ),
              if (updateProject)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(_tr('Ten wybór ustawi też domyślny rozmiar projektu.',
                      'This choice also sets the default pipe size for the project.'),
                      style: TextStyle(fontSize: 13, color: _ReviewInk(context).accent)),
                ),
              for (final row in options)
                ListTile(
                  subtitle: (conflict?.reducer == null
                          ? conflict?.runs.contains(row.dn) == true
                          : marks.contains(row.dn))
                      ? Text(markSource(row.dn))
                      : row.dn == conflict?.heading
                          ? Text(_tr('W numerze linii', 'In the line number'))
                          : null,
                  leading: Icon(row.dn == seg.dn
                      ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: row.dn == seg.dn ? _ReviewInk(context).accent : _ReviewInk(context).muted),
                  title: Text('DN${row.dn}'),
                  trailing: Text('Ø ${_fmt(row.od)} mm'),
                  onTap: () => Navigator.pop(ctx, (dn: row.dn, wall: false)),
                ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted || !widget.session.isCurrent) return;
    if (choice.wall) {
      await _editWall(seg);
      return;
    }
    final picked = choice.dn;
    _apply(() {
      for (final pipe in group) {
        if (pipe.dn != picked) _segWall.remove(pipe.sourceId);
        if (picked == null) {
          _segDn.remove(pipe.sourceId);
        } else if (_segDn.containsKey(pipe.sourceId)) {
          _segDn[pipe.sourceId] = picked;
        }
      }
      if (picked != null) _segDn[seg.sourceId] = picked;
      // Only a choice covering the entire drawing can change its defaults.
      // Reset restores the original suggestion, not the last chosen size.
      if (updateProject) {
        final pipe = picked == null ? _initialPipe : scanDefaultsForDn(_scan, picked);
        _diaCtrl.text = _fmt(pipe.diameterMm);
        _wallCtrl.text = _fmt(pipe.wallThicknessMm);
        if (_automaticMaterial) _materialGroup = pipe.materialGroup;
      }
    });
  }

  Future<void> _editWall(PlannedSegment seg) async {
    var clear = false;
    final mm = await _askNumber(
      title: _tr('Ścianka odcinka ${seg.label}', 'Wall of run ${seg.label}'),
      help: _tr(
        'DN${seg.dn} · Wpisz grubość z rysunku lub pomiaru dla tej rury.',
        'DN${seg.dn} · Enter the wall shown on the drawing or measured on this pipe.',
      ),
      initial: _segWall[seg.sourceId] ?? seg.wallThicknessMm,
      outsideDiameter: seg.diameterMm,
      onClear: _segWall.containsKey(seg.sourceId) ? () => clear = true : null,
      unit: 'mm',
    );
    if (!mounted || !widget.session.isCurrent) return;
    if (clear) {
      _apply(() => _segWall.remove(seg.sourceId));
    } else if (mm != null) {
      _apply(() => _segWall[seg.sourceId] = mm);
    }
  }

  Future<double?> _askNumber({
    required String title,
    required String help,
    double? initial,
    VoidCallback? onClear,
    double? outsideDiameter,
    required String unit,
  }) {
    return showOwnerBoundDialog<double>(
      context: context,
      builder: (ctx) => _NumberDialog(
        title: title,
        help: help,
        initial: initial,
        onClear: onClear,
        outsideDiameter: outsideDiameter,
        unit: unit,
        tr: _tr,
      ),
    );
  }

  Future<void> _editDimRef(PlannedSegment seg) async {
    // The proposed reference comes first but is not a confirmed choice.
    final options = <ScanStops, double?>{
      for (final ref in referenceOptions(seg)) ref: cutMmForStops(seg, ref),
    };
    final current = _refChoice[seg.sourceId];

    final picked = await showOwnerBoundBottomSheet<ScanStops>(
      context: context,
      backgroundColor: _ReviewInk(context).card,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .86),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                  child: Text(
                    _tr('Jak zmierzono wymiar? — odcinek ${seg.label}',
                        'How was it measured? — segment ${seg.label}'),
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Text(
                    _tr(
                      'Sprawdź oba końce linii wymiarowej na rysunku. Wybierz pasujące odjęcia.',
                      'Check both ends of the dimension line on the drawing. Choose the matching deductions.',
                    ),
                    style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).secondary),
                  ),
                ),
                for (final ref in options.keys)
                  ListTile(
                    enabled: options[ref] != null,
                    leading: Icon(
                      ref == current
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: options[ref] == null ? _ReviewInk(context).muted : _ReviewInk(context).accent,
                    ),
                    title: Text(
                      ref.label(polish: context.language != AppLanguage.en),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: options[ref] == null ? _ReviewInk(context).muted : null,
                      ),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _stopsInWords(seg, ref),
                          style: TextStyle(fontSize: 13, color: _ReviewInk(context).secondary),
                        ),
                        Text(
                          options[ref] == null
                              ? _tr('Sprawdź wymiar i odjęcia', 'Check the dimension and deductions')
                              : 'CUT ${options[ref]!.toStringAsFixed(1)} mm',
                          style: TextStyle(
                            color: options[ref] == null ? _ReviewInk(context).muted : _ReviewInk(context).green,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    onTap: options[ref] == null
                        ? null
                        : () => Navigator.pop(ctx, ref),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );

    if (picked == null || !mounted || !widget.session.isCurrent) return;
    _apply(() => _refChoice[seg.sourceId] = picked);
  }

  Widget _checkOldPipe() {
    final pipe = _initialPipe;
    final theme = Theme.of(context);
    final sizes = [
      if (pipe.dn != null) 'DN${pipe.dn}',
      if (pipe.schedule != null) 'SCH ${pipe.schedule}',
      if (pipe.diameterMm != null) 'Ø ${_fmt(pipe.diameterMm)} mm',
      if (pipe.wallThicknessMm != null)
        _tr('ścianka ${_fmt(pipe.wallThicknessMm)} mm', 'wall ${_fmt(pipe.wallThicknessMm)} mm'),
      if (pipe.materialGroup != null) pipe.materialGroup!,
    ];
    final od = _diameterMm;
    final wall = _wallThicknessMm;
    final closed = od != null && wall != null && 2 * wall >= od;
    bool invalid(TextEditingController c) =>
        c.text.trim().isNotEmpty && _positive(c.text) == null;
    final valid = !closed && !invalid(_diaCtrl) && !invalid(_wallCtrl);
    Widget field(String key, TextEditingController input, String label) => TextField(
      key: Key(key),
      controller: input,
      keyboardType: numberKeyboard(),
      inputFormatters: numberInputFormatters(),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        errorMaxLines: 5,
        errorText: invalid(input)
            ? _tr('Wpisz liczbę większą od zera', 'Enter a positive number')
            : closed && input == _wallCtrl
                ? _tr('Ścianka musi być cieńsza niż połowa średnicy.',
                    'Wall must be less than half the diameter.')
                : null,
      ),
    );
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(_tr('Sprawdź rurę', 'Check the pipe'))),
      body: SafeArea(child: WorkspaceBody(maxWidth: 640, child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(_tr('Dane ze starszego skanu', 'Earlier scan values'),
              style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(_tr(
              'Wcześniejsza wersja mogła pobrać dane innego elementu. Porównaj zapisane wartości z rysunkiem i popraw je w razie potrzeby.',
              'An earlier version may have used data from a different part. Compare the saved values with the drawing and correct them if needed.')),
          const SizedBox(height: 14),
          if (widget.imagePath != null) _drawingPanel(widget.imagePath!),
          if (sizes.isNotEmpty) ...[
            Text(_tr('Podpowiedź dla rury', 'Suggested pipe data'),
                style: theme.textTheme.titleSmall),
            Text(sizes.join(' · ')),
            const SizedBox(height: 16),
          ],
          Text(_tr('Zapisane wartości', 'Saved values'),
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 14),
          _pair(
            field('scan-old-od', _diaCtrl, _tr('Średnica OD (mm)', 'Diameter OD (mm)')),
            field('scan-old-wall', _wallCtrl, _tr('Ścianka (mm)', 'Wall (mm)')),
          ),
          const SizedBox(height: 24),
          Text(_tr('Materiał', 'Material')),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final group in const ['SS', 'CS'])
              ChoiceChip(
                label: Text(group == 'SS'
                    ? _tr('SS — nierdzewna', 'SS — stainless')
                    : _tr('CS — węglowa', 'CS — carbon')),
                selected: _materialGroup == group,
                onSelected: (selected) {
                  FocusScope.of(context).unfocus();
                  setState(() => _materialGroup = selected ? group : null);
                },
              ),
          ]),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('scan-confirm-pipe'),
            icon: const Icon(Icons.fact_check_outlined),
            label: Text(_tr('Potwierdź dane rury', 'Confirm pipe values')),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
            onPressed: !valid ? null : () {
              if (!_verifyOldPipe || !widget.session.isCurrent) return;
              FocusScope.of(context).unfocus();
              _apply(() => _verifyOldPipe = false);
            },
          ),
        ],
      ))),
    );
  }

  void _open3dPreview() {
    final scene = buildScanPipeScene(
      _reviewedScan,
      plannedSegments: _segments,
      title: _tr('Skaner ISO', 'ISO scanner'),
    );
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Iso3dPreviewScreen(scene: scene),
    ));
  }

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_verifyOldPipe && _cutState == _CutStatus.restored) return _checkOldPipe();
    if (_cutState == _CutStatus.invalid ||
        _cutState == _CutStatus.failedRead ||
        _cutState == _CutStatus.conflict) {
      // Never show a provisional CUT or accept edits over a stale reading.
      return Scaffold(
        appBar: AppBar(title: Text(_tr('Sprawdź skan', 'Review scan'))),
        body: SafeArea(child: WorkspaceBody(maxWidth: 640, child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _draftBanner(),
            if (_cutState == _CutStatus.invalid)
              Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
                key: const Key('scan-reset-cuts'),
                onPressed: _resetCuts,
                icon: const Icon(Icons.restore),
                label: Text(_tr('Przywróć odczyt', 'Restore original')),
              )),
          ],
        ))),
      );
    }
    return AbsorbPointer(
      absorbing: _saving,
      child: Scaffold(
        appBar: workshopAppBar(context, feedbackId: 'iso_scanner',
          // Give the user a choice of numeric values only. Never pass the
          // source image, project name, line identifier or OCR text.
          feedbackParameters: () => [
            if (_diameterMm case final diameter?)
              'OD ${_fmt(diameter)} mm',
            if (_wallThicknessMm case final wall?)
              '${_tr("Ścianka", "Wall")} ${_fmt(wall)} mm',
            if (_gapMm case final gap?)
              '${_tr("Szczelina", "Gap")} ${_fmt(gap)} mm',
            if (_segments.isNotEmpty)
              '${_tr("Odcinki gotowe", "Ready runs")} ${_gate.savable.length}/${_segments.length}',
            if (_gapMm != null && _gate.canSaveProject)
              '${_tr("Suma CUT", "Total CUT")} ${_totalCutMm.toStringAsFixed(1)} mm',
          ],
          title: Text(_tr('Sprawdź skan', 'Review scan')),
          actions: [
            IconButton(
              key: const Key('scan-review-3d'),
              icon: const Icon(Icons.view_in_ar_outlined),
              tooltip: _tr('Podgląd 3D rurociągu', '3D pipe preview'),
              onPressed: _segments.isEmpty ? null : _open3dPreview,
            ),
          ],
          bottom: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: _tr('Cięcia (${_segments.length})',
                  'Cuts (${_segments.length})')),
              Tab(text: _tr('Spoiny (${_welds.length})',
                  'Welds (${_welds.length})')),
              Tab(text: _tr('Materiały', 'Materials')),
              Tab(text: _tr('Spoole', 'Spools')),
            ],
          ),
        ),
        body: _cutState == _CutStatus.reading
            ? const Center(child: CircularProgressIndicator())
            : WorkspaceBody(maxWidth: 880, child: TabBarView(
          controller: _tabs,
          children: [
            _cutsTab(),
            if (_gapMm == null)
              for (int i = 1; i < 4; i++)
                Center(child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: OutlinedButton.icon(
                    key: const Key('scan-return-to-gap'),
                    onPressed: _goToMissingField,
                    icon: const Icon(Icons.arrow_back),
                    label: Text(_tr('Uzupełnij szczelinę w Cięciach',
                        'Enter the weld gap under Cuts')),
                  ),
                ))
            else ...[
              _weldsTab(),
              _bomTab(),
              _spoolsTab(),
            ],
          ],
        )),
        bottomNavigationBar: _cutState == _CutStatus.reading ? null : ListenableBuilder(
          listenable: _tabs,
          builder: (_, __) => _bottomBar(),
        ),
      ),
    );
  }

  bool _needsReview(PlannedSegment s) =>
      _gate.gapsFor(s.sourceId).isNotEmpty ||
      _plan.warningsFor(s.sourceId).isNotEmpty;

  Widget _cutsTab() {
    // Segment-scoped warnings live on their own card, in colour, next to the
    // number they are about — repeating them here would bury the ones that
    // belong to the drawing as a whole.
    final warnings = <String>[
      ..._plan.warnings
          .where((w) => w.segmentId == null &&
              !(w.code == ScanIssueCode.reducerChangesDiameter &&
                _segments.any((s) => s.dnConflict?.reducer?.id == w.componentId)))
          .map((w) => w.text(polish: !_isEnglish)),
      ..._scan.uncertainty,
    ];
    final glance = [
      for (final s in _segments)
        if (_plan
            .warningsFor(s.sourceId)
            .any((w) => w.code == ScanIssueCode.mediumConfidence))
          s,
    ];
    if (_requiresRescan) {
      return ListView(
        controller: _cutsScroll,
        padding: const EdgeInsets.all(12),
        children: [
          if (_cutState != _CutStatus.empty) _draftBanner(),
          _gapsCard(),
          if (widget.imagePath != null) _drawingPanel(widget.imagePath!),
          if (warnings.isNotEmpty) _warningsCard(warnings),
        ],
      );
    }
    final pending = _segments.where(_needsReview).toList();
    // Only the view changes. The full review gate still controls the project,
    // CUT total, welds and the confirmation before saving.
    final filtered = _view != _CutView.all;
    final excluded = _view == _CutView.excluded;
    final visible = switch (_view) {
      _CutView.all => _segments,
      _CutView.pending => pending,
      _CutView.excluded => [
        for (final id in _priorityCuts)
          ..._gate.blocked.where((s) => s.sourceId == id),
        ..._gate.blocked.where((s) => !_priorityCuts.contains(s.sourceId)),
      ],
    };
    return ListView(
      controller: _cutsScroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      children: [
        // Resolving a missing size removes warning cards above the focused
        // text field. Keep the form and those cards in one sliver child so
        // Flutter can still locate the caret during that same frame.
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.scanRef != null)
            _cutState == _CutStatus.empty ? const SizedBox.shrink() : _draftBanner(),
          if (!excluded && widget.imagePath != null) _drawingPanel(widget.imagePath!),
          if (_saveError != null) _errorBanner(_saveError!),
          if (_gate.projectGaps.isNotEmpty) _gapsCard(),
          if (pending.isNotEmpty && _segments.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: OutlinedButton.icon(
                key: const ValueKey('scan-focus-review'),
                onPressed: () => setState(() => _view = filtered ? _CutView.all : _CutView.pending),
                icon: Icon(filtered ? Icons.list_alt : Icons.filter_alt_outlined),
                label: Text(filtered
                    ? _tr('Pokaż wszystkie (${_segments.length})', 'Show all (${_segments.length})')
                    : _tr('Tylko do sprawdzenia (${pending.length})', 'Only cuts to review (${pending.length})')),
              ),
            ),
          if (!filtered && _gate.blocked.isNotEmpty) _blockedCutsCard(),
          for (final e in _reducers.entries)
            Align(key: _reducerAnchors.putIfAbsent(e.key, GlobalKey.new),
                alignment: Alignment.centerLeft, child: TextButton.icon(
              key: ValueKey('scan-reducer-reset-${e.key}'),
              onPressed: () => _resizeReducer(e.key, null),
              icon: const Icon(Icons.restore),
              label: Text('${_tr('Cofnij zmianę redukcji', 'Undo reducer change')} ${e.key} · DN${e.value.large} × DN${e.value.small}'),
            )),
          if (!excluded && warnings.isNotEmpty) _warningsCard(warnings),
          if (!filtered && glance.isNotEmpty)
            _issueCard(
              color: _ReviewInk(context).amber,
              icon: Icons.visibility_outlined,
              title: _tr(
                  'Do rzutu oka (${glance.length}) — wymiar odczytany średnio '
                      'pewnie',
                  'For a glance (${glance.length}) — dimension read with '
                      'medium confidence'),
              lines: [
                for (final s in glance)
                  '${_tr('Odcinek', 'Segment')} ${s.label}: ISO '
                      '${s.isoExpr?.trim().isNotEmpty == true ? s.isoExpr!.trim() : _fmt(s.isoMm)}',
              ],
              textColor: _ReviewInk(context).amber,
            ),
          if (!filtered || _gate.projectGaps.isNotEmpty || _missingField != null) _headerCard(),
        ]),
        // Blank is an unfinished edit. Never offer the planner's fallback
        // (zero gap) as a dimension to cut, even after reopening a scan.
        if (_gapMm != null) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
            child: Text(
              excluded
                  ? _tr('Poza listą cięć (${visible.length})', 'Excluded cuts (${visible.length})')
                  : filtered
                  ? _tr('Do sprawdzenia: ${visible.length} z ${_segments.length}. Filtr nie zmienia zapisu projektu.',
                      'Reviewing ${visible.length} of ${_segments.length}. The filter does not change what gets saved.')
                  : _tr('Odcinki (${_segments.length})', 'Segments (${_segments.length})'),
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w800, color: _ReviewInk(context).secondary),
            ),
          ),
          for (final seg in visible) _segmentCard(seg),
        ],
        if (excluded && widget.imagePath != null) _drawingPanel(widget.imagePath!),
        if (_segments.isEmpty && _gate.projectGaps.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _tr('Ze skanu nie wyszedł żaden odcinek rury.',
                  'The scan produced no pipe runs.'),
              style: TextStyle(color: _ReviewInk(context).red, fontSize: 14),
            ),
          ),
      ],
    );
  }

  bool get _isEnglish => context.language == AppLanguage.en;

  /// The photographed drawing, pinch-zoomable, folded away on demand.
  Widget _drawingPanel(String path) {
    final file = File(path);
    return Padding(
      key: const ValueKey('scan-review-drawing'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
      color: _ReviewInk(context).card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: _ReviewInk(context).border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: true,
          leading: Icon(Icons.image_outlined, color: _ReviewInk(context).secondary),
          title: Text(
            _tr('Rysunek — zdjęcie ze skanu', 'Drawing — the scanned photo'),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
          ),
          subtitle: Text(
            _tr('Rozsuń dwoma palcami, żeby przybliżyć wymiar',
                'Pinch to zoom in on a dimension'),
            style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).secondary),
          ),
          children: [
            SizedBox(
              height: 280,
              child: file.existsSync()
                  ? ClipRect(
                      child: InteractiveViewer(
                        minScale: 1,
                        maxScale: 8,
                        child: Image(
                            image: scanDrawingImage(file),
                            fit: BoxFit.contain,
                            errorBuilder: (_, error, stack) => Center(
                              child: Text(_tr('Nie udało się otworzyć zdjęcia.',
                                  'Could not open the photo.')),
                            )),
                      ),
                    )
                  : Center(
                      child: Text(
                        _tr('Zdjęcia nie ma już w telefonie.',
                            'The photo is no longer on the phone.'),
                        style: TextStyle(color: _ReviewInk(context).muted),
                      ),
                    ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// A reference option in words, end by end — "kołnierz: do przylgi (−Y
  /// 76 mm)" — so "oś-koniec" never has to be decoded at a flange, where the
  /// fitter reads "czoło" as the gasket face.
  String _stopsInWords(PlannedSegment seg, ScanStops stops) {
    String side(ScanEndpoint e, SideStop stop) {
      if (e.isOpenEnd) return _tr('koniec rury', 'pipe end');
      final what = e.label ?? e.rawType ?? _tr('element', 'component');
      if (e.isAxial) {
        final deduction = e.takeoutMm == null
            ? ''
            : ' (−${scanDeductionMm(e.takeoutMm!)}\u00a0mm)';
        return stop == SideStop.centre
            ? _tr('$what: do osi$deduction', '$what: to the centreline$deduction')
            : _tr('$what: do końca kształtki', '$what: to the fitting end');
      }
      final body = e.bodyLengthMm;
      final len = body == null ? ' ?' : ' ${scanDeductionMm(body)} mm';
      if (e.tool == 'flange') {
        return stop == SideStop.end
            ? _tr('$what: do przylgi (−Y$len)',
                '$what: to the gasket face (−Y$len)')
            : _tr('$what: do spoiny (bez Y)', '$what: to the weld (no Y)');
      }
      return stop == SideStop.end
          ? body == null
              ? _tr('$what: brak długości korpusu', '$what: body length missing')
              : _tr('$what: przez korpus (−${scanDeductionMm(body)}\u00a0mm)',
                  '$what: through the body (−${scanDeductionMm(body)}\u00a0mm)')
          : _tr('$what: do czoła', '$what: to its face');
    }

    return '${side(seg.start, stops.start)}\n${side(seg.end, stops.end)}';
  }

  Widget _errorBanner(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _ReviewInk(context).red.withValues(alpha: 0.18),
        border: Border.all(color: _ReviewInk(context).red, width: 1.4),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.report_gmailerrorred, color: _ReviewInk(context).red),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w700, color: _ReviewInk(context).red),
            ),
          ),
        ],
      ),
    );
  }

  /// What blocks the whole project (header, a failed scan).
  bool get _requiresRescan => _gate.projectGaps.any((gap) =>
      gap.code == ScanIssueCode.ambiguousScanIds || gap.code == ScanIssueCode.scanFailed);

  Widget _gapsCard() {
    final gaps = _gate.projectGaps;
    return _issueCard(
      color: _ReviewInk(context).red,
      icon: Icons.block,
      title: _requiresRescan
          ? _tr('Powtórz skan', 'Rescan the drawing')
          : _tr('Bez tego nie zapiszę projektu (${gaps.length})',
              'Blocking the save (${gaps.length})'),
      lines: [for (final g in gaps) g.text(polish: !_isEnglish)],
      textColor: _ReviewInk(context).red,
    );
  }

  /// Cuts that stay out of the save until answered — each named with why.
  Widget _blockedCutsCard() {
    final lines = <String>[];
    final mixed = <int, PlannedSegment>{};
    final reducers = <String, ScanReducerMismatch>{};
    final between = <int, PlannedSegment>{};
    final covered = <String>{};
    for (final seg in _gate.blocked.take(3)) {
      final hints = seg.dnConflict?.reducerHints;
      final zone = _plan.sizeZones[seg.sourceId];
      if (zone == null || between.containsKey(zone) ||
          hints == null || hints.isEmpty) {
        continue;
      }
      between[zone] = seg;
      covered.addAll(hints.keys);
      final sizes = hints.entries.map((e) => '${e.key} (DN${e.value})').join(' · ');
      lines.add(_tr('Dwa różne DN dla rury #${seg.label}. $sizes. Sprawdź rysunek.',
          'Two sizes for pipe #${seg.label}. $sizes. Check the drawing.'));
    }
    for (final seg in _gate.blocked.take(3)) {
      final gaps = _gate.gapsFor(seg.sourceId);
      for (final g in gaps) {
        final zone = _plan.sizeZones[seg.sourceId];
        final reducer = seg.dnConflict?.reducer;
        if (g.code == ScanIssueCode.diameterConflict && reducer != null) {
          if (!covered.contains(reducer.id) && !reducers.containsKey(reducer.id)) {
            reducers[reducer.id] = reducer;
            lines.add(g.text(polish: !_isEnglish));
          }
          continue;
        }
        if (zone != null && g.code == ScanIssueCode.diameterConflict &&
            seg.dnConflict != null && seg.dnConflict!.heading == null) {
          if (mixed.containsKey(zone)) continue;
          mixed[zone] = seg;
          lines.add(g.text(polish: !_isEnglish));
          continue;
        }
        lines.add('${_tr('Odcinek', 'Segment')} ${seg.label}: '
            '${g.text(polish: !_isEnglish)}');
      }
    }
    return _issueCard(
      color: _ReviewInk(context).red,
      icon: Icons.content_cut,
      title: _gate.savable.isEmpty
          ? _tr('Sprawdź przed zapisem (${_gate.blocked.length})',
              'Check before saving (${_gate.blocked.length})')
          : _tr('Te cięcia czekają na decyzję (${_gate.blocked.length})',
              'Cuts awaiting review (${_gate.blocked.length})'),
      lines: [
        ...lines,
        if (_gate.blocked.length > 3)
          _tr('Pozostałe odcinki (${_gate.blocked.length - 3}) znajdziesz w filtrze „Tylko do sprawdzenia”.',
              'Use “Only cuts to review” for the remaining ${_gate.blocked.length - 3}.'),
      ],
      textColor: _ReviewInk(context).red,
      actions: [
        for (final seg in between.values)
          OutlinedButton.icon(
            key: ValueKey('scan-between-${seg.sourceId}'),
            onPressed: () => _editSize(seg),
            icon: const Icon(Icons.straighten),
            label: Text(_tr('Wybierz DN rury #${seg.label}', 'Select DN for pipe #${seg.label}')),
          ),
        for (final r in reducers.values)
          OutlinedButton.icon(
            key: ValueKey('scan-reducer-review-${r.id}'),
            onPressed: () => _reviewReducer(r),
            icon: const Icon(Icons.compare_arrows),
            label: Text(_tr('Sprawdź redukcję ${r.id}', 'Check reducer ${r.id}')),
          ),
        for (final seg in mixed.values)
          OutlinedButton.icon(
            key: ValueKey('scan-zone-size-${seg.sourceId}'),
            onPressed: () => _editSize(seg),
            style: OutlinedButton.styleFrom(
              foregroundColor: _ReviewInk(context).accent,
              side: BorderSide(color: _ReviewInk(context).accent),
            ),
            icon: const Icon(Icons.straighten),
            label: Text(_tr('Wybierz wspólne DN · #${seg.label}',
                'Choose shared DN · #${seg.label}')),
          ),
      ],
    );
  }

  Widget _issueCard({
    required Color color,
    required IconData icon,
    required String title,
    required List<String> lines,
    List<Widget> actions = const [],
    required Color textColor,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        border: Border.all(color: color, width: 1.4),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w900, color: color),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '• $line',
                style: TextStyle(fontSize: 13.5, height: 1.35, color: textColor),
              ),
            ),
          ...actions,
        ],
      ),
    );
  }

  Widget _warningsCard(List<String> warnings) {
    return _issueCard(
      color: _ReviewInk(context).amber,
      icon: Icons.warning_amber_rounded,
      title: _tr('Sprawdź na rysunku (${warnings.length})',
          'Check against the drawing (${warnings.length})'),
      lines: warnings,
      textColor: _ReviewInk(context).amber,
    );
  }

  /// Line / ISO + revision / client / class read off the title block — folded
  /// to one line (they are prefilled, usually right) and editable on tap.
  Widget _identityTile() {
    final sheet = _sheetCtrl.text.trim();
    final identity = _identityCtrl.value
        .summary(english: context.language == AppLanguage.en);
    final summary = [
      if (sheet.isNotEmpty) _tr('Arkusz $sheet', 'Sheet $sheet')
      else if (_sheetEdited) _tr('Usunięto numer arkusza', 'Sheet number cleared'),
      if (identity.isNotEmpty) identity,
    ].join(' · ');
    final skipExport = sheet.isNotEmpty && cutSheetCaption(sheet, english: true) == null;
    // Own transparent Material: the header card paints its colour in a
    // DecoratedBox, which would hide the tile's ink.
    return Material(
      type: MaterialType.transparency,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const ValueKey('scan-identity'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          title: Text(
            _tr('Identyfikacja z rysunku', 'Drawing identification'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            summary.isEmpty
                ? _tr('Linia, ISO, rewizja, klient, klasa — brak na tabliczce',
                    'Line, ISO, revision, client, class — not on the title block')
                : summary,
            style: TextStyle(fontSize: 12, color: _ReviewInk(context).secondary),
          ),
          onExpansionChanged: (_) => setState(() {}),
          children: [
            if (widget.scanRef != null) ...[
              const SizedBox(height: 8),
              TextField(
                key: const Key('iso-edit-sheet'),
                controller: _sheetCtrl,
                enabled: !_saving && (!_cutsBlocked || _cutState == _CutStatus.saving),
                inputFormatters: [
                  FilteringTextInputFormatter.deny(invalidSheetCharacter),
                  LengthLimitingTextInputFormatter(80),
                  TextInputFormatter.withFunction((previous, next) =>
                      validSheetInput(next.text) ? next : previous),
                ],
                textCapitalization: TextCapitalization.characters,
                onChanged: (_) {
                  setState(() {});
                  _rememberCuts();
                },
                decoration: InputDecoration(
                  isDense: true,
                  labelText: _tr('Numer arkusza', 'Sheet number'),
                  hintText: _tr('np. 03/09', 'e.g. 03/09'),
                  helperText: _sheetEdited && _originalSheet.isNotEmpty
                      ? _tr('Odczyt ze zdjęcia · $_originalSheet', 'From photo · $_originalSheet')
                      : null,
                  helperMaxLines: 5,
                  suffixIcon: _sheetEdited ? IconButton(
                    tooltip: _tr('Przywróć numer ze zdjęcia', 'Restore original sheet number'),
                    icon: const Icon(Icons.undo),
                    onPressed: _saving ? null : () {
                      setState(() => _sheetCtrl.text = _originalSheet);
                      _rememberCuts();
                    },
                  ) : null,
                ),
              ),
              if (skipExport) ...[
                const SizedBox(height: 5),
                Text(_tr('Ten zapis zostanie tylko w aplikacji. Do wydruku wpisz krótki numer, np. 03/09.',
                    'This stays in the app. Use a short code such as 03/09 to include it in exports.'),
                    style: Theme.of(context).textTheme.bodySmall),
              ],
              SizedBox(height: _sheetEdited || skipExport ? 18 : 10),
            ],
            ProjectIdentityFields(
              controllers: _identityCtrl,
              onChanged: (_) => _rememberCuts(),
              enabled: !_saving,
              dense: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _pair(Widget first, Widget second) {
    return LayoutBuilder(builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      if (box.maxWidth < 410 * scale) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          first, const SizedBox(height: 10), second,
        ]);
      }
      return Row(children: [
        Expanded(child: first), const SizedBox(width: 10), Expanded(child: second),
      ]);
    });
  }

  Widget _headerCard() {
    final draft = _plan.project;
    return Container(
      key: const ValueKey('scan-pipe-editor'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _ReviewInk(context).card,
        border: Border.all(color: _ReviewInk(context).border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _segments.any((s) => s.dn != null && s.dn != draft.dn)
                ? _tr('Projekt · rozmiar domyślny', 'Project · default size')
                : _tr('Projekt', 'Project'),
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w800, color: _ReviewInk(context).secondary),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameCtrl,
            onChanged: (_) => _rememberCuts(),
            maxLength: 80,
            inputFormatters: [
              FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
            ],
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              labelText: _tr('Nazwa / nr linii', 'Name / line number'),
            ),
          ),
          _identityTile(),
          const SizedBox(height: 12),
          _pair(
            _numberField(
                  controller: _diaCtrl,
                  label: _tr('Średnica OD (mm)', 'Diameter OD (mm)'),
                  missing: _diameterMm == null,
                  source: _automaticSize ? ScanValueSource.scan : draft.diameterSource,
                ),
            _numberField(
                  controller: _wallCtrl,
                  label: _tr('Ścianka (mm)', 'Wall (mm)'),
                  missing: _wallThicknessMm == null,
                  source: _automaticSize ? ScanValueSource.scan : draft.wallThicknessSource,
                ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: _fieldKeys[_PipeField.gap],
            focusNode: _fieldFocus[_PipeField.gap],
            controller: _gapCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            onChanged: (_) => _apply(() {}),
            decoration: InputDecoration(
              isDense: true,
              labelText: _tr('Gap (mm na spoinę)', 'Gap (mm per weld)'),
              helperText: _tr(
                'Szczelina pod spoinę — odejmowana od CUT na każdej spoinie, '
                    'jak w kreatorze segmentu',
                'Root gap — taken off the CUT at every weld, as in the '
                    'segment builder',
              ),
              helperMaxLines: 6,
              errorMaxLines: 3,
              errorText: _gapMm == null
                  ? _tr('Wpisz 0, jeśli bez szczeliny',
                      'Enter 0 for no gap')
                  : null,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            _tr('Materiał', 'Material'),
            style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).secondary),
          ),
          const SizedBox(height: 6),
          Wrap(
            key: _fieldKeys[_PipeField.material],
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final group in const ['SS', 'CS'])
                ChoiceChip(
                  label: Text(group == 'SS'
                      ? _tr('SS — nierdzewna', 'SS — stainless')
                      : _tr('CS — węglowa', 'CS — carbon')),
                  selected: _materialGroup == group,
                  onSelected: (_) => _apply(() {
                    _automaticMaterial = false;
                    _materialGroup = group;
                  }),
                ),
            ],
          ),
          if (draft.materialText != null) ...[
            const SizedBox(height: 6),
            Text(
              _tr('Z rysunku: ${draft.materialText}',
                  'From drawing: ${draft.materialText}'),
              style: TextStyle(fontSize: 12, color: _ReviewInk(context).muted),
            ),
          ],
          if (draft.dn != null || draft.schedule != null) ...[
            const SizedBox(height: 8),
            Text(
              [
                if (draft.dn != null) 'DN${draft.dn}',
                if (draft.schedule != null) 'SCH ${draft.schedule}',
                if (_plan.auxiliarySegmentCount > 0)
                  _tr('pominięto ${_plan.auxiliarySegmentCount} linii pomocn.',
                      '${_plan.auxiliarySegmentCount} aux lines skipped'),
              ].join('  ·  '),
              style: TextStyle(fontSize: 12, color: _ReviewInk(context).muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    required bool missing,
    required ScanValueSource source,
  }) {
    final field = controller == _diaCtrl ? _PipeField.diameter : _PipeField.wall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: _fieldKeys[field],
          focusNode: _fieldFocus[field],
          controller: controller,
          keyboardType: numberKeyboard(),
          inputFormatters: numberInputFormatters(),
          onChanged: (_) => _apply(() => _automaticSize = false),
          decoration: InputDecoration(
            isDense: true,
            labelText: label,
            errorText: missing ? _tr('wpisz wartość', 'enter a value') : null,
            filled: missing,
            fillColor: missing ? _ReviewInk(context).red.withValues(alpha: 0.12) : null,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          switch (missing ? ScanValueSource.none : source) {
            ScanValueSource.scan => controller == _wallCtrl
                ? _tr('z tabeli wg DN i szeregu', 'from the DN and schedule table')
                : _tr('z tabeli wg DN', 'from the DN table'),
            ScanValueSource.caller => _tr('Twoja wartość', 'your value'),
            ScanValueSource.none => _tr('nie odczytano', 'not read'),
          },
          style: TextStyle(
            fontSize: 11,
            color: source == ScanValueSource.none ? _ReviewInk(context).red : _ReviewInk(context).muted,
            fontWeight: source == ScanValueSource.none
                ? FontWeight.w700
                : FontWeight.w400,
          ),
        ),
      ],
    );
  }

  Widget _segmentCard(PlannedSegment seg) {
    final segGaps = _gate.gapsFor(seg.sourceId);
    final segWarnings = _plan.warningsFor(seg.sourceId);
    final blocked = segGaps.isNotEmpty;
    final unsure = segWarnings.isNotEmpty;
    final needsRef = _refNeeded.contains(seg.sourceId);
    final sizeMissing = segGaps.any((g) =>
        g.code == ScanIssueCode.missingSegmentDiameter);
    final wallMissing =
        segGaps.any((g) => g.code == ScanIssueCode.missingSegmentWall);

    // Read with medium confidence ("slightly illegible"): not a block, but
    // the number itself is coloured so a glance at the drawing is not missed.
    final medium =
        segWarnings.any((w) => w.code == ScanIssueCode.mediumConfidence);
    final borderColor = blocked
        ? _ReviewInk(context).red
        : unsure
            ? _ReviewInk(context).amber
            : _ReviewInk(context).border;

    return Container(
      key: widget.imagePath == null ? null : _segmentAnchors.putIfAbsent(seg.sourceId, () => GlobalKey()),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _ReviewInk(context).card,
        border: Border.all(color: borderColor, width: blocked || unsure ? 1.4 : 1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('#${seg.label}', style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w900, color: _ReviewInk(context).secondary)),
              if (seg.startsNewRun)
                _tag(_tr('NOWY CIĄG', 'NEW RUN'), _ReviewInk(context).amber),
              if (seg.isBranch) _tag(_tr('ROZGAŁĘZIENIE', 'BRANCH'), _ReviewInk(context).amber),
              if (blocked) _tag(_tr('NIE CIĄĆ', 'DO NOT CUT'), _ReviewInk(context).red),
              Text(
                seg.cutMm == null || sizeMissing
                    ? _tr('CUT — brak', 'CUT — none')
                    : '${blocked ? _tr("Szkic · ", "Est. · ") : ""}CUT ${seg.cutMm!.toStringAsFixed(1)} mm',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  color: blocked || seg.cutMm == null ? _ReviewInk(context).red : _ReviewInk(context).accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _sizeLine(seg, sizeMissing: sizeMissing, wallMissing: wallMissing),
          if (_segSpool.containsKey(seg.sourceId) ||
              segGaps.any((g) => g.code == ScanIssueCode.spoolConflict))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton.icon(
                key: ValueKey('scan-spool-${seg.sourceId}'),
                onPressed: () => _editSpool(seg),
                icon: Icon(seg.spoolId == null ? Icons.warning_amber_rounded : Icons.edit_outlined, size: 18),
                label: Text(seg.spoolId == null
                    ? _tr('Wybierz spool', 'Choose spool')
                    : _tr('Zmień spool', 'Change spool')),
              ),
            ),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, bounds) {
            final narrow = bounds.maxWidth < MediaQuery.textScalerOf(context).scale(13) * 21;
            final start = _endButton(seg, isStart: true);
            final end = _endButton(seg, isStart: false);
            final arrow = Icon(narrow ? Icons.arrow_downward : Icons.arrow_forward,
                size: 16, color: _ReviewInk(context).muted);
            if (narrow) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [start, arrow, end]);
            }
            return Row(children: [
              Expanded(child: start),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: arrow),
              Expanded(child: end),
            ]);
          }),
          const SizedBox(height: 10),
          _pair(
            OutlinedButton.icon(
                  key: ValueKey('scan-iso-${seg.sourceId}'),
                  onPressed: () => _editDimension(seg),
                  icon: Icon(
                      medium ? Icons.visibility_outlined : Icons.straighten,
                      size: 18),
                  label: Text(
                    seg.isoMm == null
                        ? _tr('WPISZ WYMIAR', 'ENTER DIMENSION')
                        : seg.sourceParts.length > 1
                            ? 'ISO ${seg.isoExpr!.replaceAll('+', ' + ')} = ${_fmt(seg.isoMm)} mm'
                            : '${medium ? '? ' : ''}ISO ${seg.isoExpr?.trim().isNotEmpty == true ? seg.isoExpr!.trim() : _fmt(seg.isoMm)}',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: seg.isoMm == null
                        ? _ReviewInk(context).red
                        : (medium ? _ReviewInk(context).amber : null),
                    backgroundColor:
                        medium ? _ReviewInk(context).amber.withValues(alpha: 0.12) : null,
                    side: BorderSide(
                        color: seg.isoMm == null
                            ? _ReviewInk(context).red
                            : (medium ? _ReviewInk(context).amber : _ReviewInk(context).border),
                        width: medium ? 1.6 : 1),
                  ),
                ),
            OutlinedButton.icon(
                  key: ValueKey('scan-measure-${seg.sourceId}'),
                  onPressed: needsRef && !seg.start.recheckMeasurement && !seg.end.recheckMeasurement
                      ? () => _editDimRef(seg) : null,
                  icon: Icon(
                    seg.stops == null ? Icons.help_outline : Icons.check,
                    size: 18,
                  ),
                  label: Text(
                    seg.stops == null
                        ? _tr('ODNIESIENIE?', 'REFERENCE?')
                        : seg.stops!.label(
                            polish: !_isEnglish,
                            startOpen: seg.start.isOpenEnd,
                            endOpen: seg.end.isOpenEnd,
                          ),
                  ),
                  style: OutlinedButton.styleFrom(
                    disabledForegroundColor: _ReviewInk(context).secondary,
                    foregroundColor: seg.stops == null ? _ReviewInk(context).red : _ReviewInk(context).secondary,
                    side: BorderSide(
                        color: seg.stops == null ? _ReviewInk(context).red : _ReviewInk(context).border),
                  ),
                ),
          ),
          if (seg.isoNote != null) ...[
            const SizedBox(height: 8),
            _noteLine(Icons.functions, _ReviewInk(context).secondary,
                _tr('Wymiar z rzutów: ${seg.isoNote} mm',
                    'Dimension from projections: ${seg.isoNote} mm')),
          ],
          if (seg.refSource == ScanRefSource.drawing) ...[
            const SizedBox(height: 8),
            _noteLine(Icons.visibility, _ReviewInk(context).secondary,
                _tr('Odniesienie wymiaru odczytane z linii wymiarowej rysunku.',
                    'Dimension reference read off the drawing\'s dimension line.')),
          ],
          for (final w in segWarnings.where((w) => w.code != ScanIssueCode.dimensionFromProjections)) ...[
            const SizedBox(height: 8),
            _noteLine(Icons.warning_amber_rounded, _ReviewInk(context).amber,
                w.text(polish: !_isEnglish)),
          ],
          for (final g in segGaps) ...[
            const SizedBox(height: 8),
            _noteLine(Icons.block, _ReviewInk(context).red, g.text(polish: !_isEnglish)),
          ],
        ],
      ),
    );
  }

  /// "DN80 · OD 88.9 × 5.49 · za redukcją…" — the run's own size, tappable.
  Widget _sizeLine(PlannedSegment seg,
      {required bool sizeMissing, required bool wallMissing}) {
    final conflict = seg.dnConflict;
    final bad = sizeMissing || wallMissing || conflict != null;
    final reducer = conflict?.reducer;
    final between = conflict?.reducerHints.isNotEmpty == true;
    final text = !between && reducer != null
        ? '${_tr('Sprawdź redukcję ${reducer.id}', 'Check reducer ${reducer.id}')} · DN${conflict!.runs.singleOrNull ?? "?"}'
        : conflict != null
        ? '${_tr('Wybierz DN', 'Select size')} · ${conflict.label}'
        : seg.dn == null
        ? (sizeMissing
            ? _tr('DN? — wybierz średnicę odcinka', 'DN? — pick the run size')
            : _tr('DN nieznane', 'DN unknown'))
        : [
            'DN${seg.dn}',
            if (seg.diameterMm != null)
              'OD ${_fmt(seg.diameterMm)}'
                  '${seg.wallThicknessMm == null ? '' : ' × ${_fmt(seg.wallThicknessMm)}'}',
            if (wallMissing) _tr('ścianka?', 'wall?'),
            if (seg.dnNote != null) !_isEnglish ? seg.dnNote! : seg.dnNote!
                .replaceFirst('średnica projektu (rura główna)', 'project size (main pipe)')
                .replaceFirst('średnica projektu', 'project size')
                .replaceFirst('podane przez montera', 'entered by fitter')
                .replaceFirst('z rysunku (odcinek)', 'on the drawing')
                .replaceFirst('za redukcją', 'after reducer')
                .replaceFirst('wg redukcji', 'from reducers'),
          ].join(' · ');
    return InkWell(
      key: ValueKey('scan-size-${seg.sourceId}'),
      onTap: () => between || reducer == null ? _editSize(seg) : _reviewReducer(reducer),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(Icons.edit_outlined,
                size: 16, color: bad ? _ReviewInk(context).red : _ReviewInk(context).muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 12,
                  color: bad ? _ReviewInk(context).red : _ReviewInk(context).muted,
                  fontWeight: bad ? FontWeight.w800 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _endButton(PlannedSegment seg, {required bool isStart}) {
    final e = isStart ? seg.start : seg.end;
    final bad = e.recheckMeasurement || !e.isResolved || (e.isAxial && e.takeoutMm == null);
    final previous = _takeouts[ScanFitterInput.takeoutKey(e.componentId ?? '', seg.sourceId)];
    final label = _endpointLabel(e);
    // What this end takes off (e.g. a weld-neck flange: −Y 76 mm) under the
    // confirmed reference, or the proposed one before that.
    final needsSize = seg.dnConflict != null;
    final checkType = needsSize && seg.dnConflict!.heading == null;
    final detail = checkType
        ? _tr('Sprawdź typ elementu', 'Check fitting type')
        : needsSize
        ? _tr('Najpierw wybierz DN', 'Select the pipe size first')
        : endpointDeductionText(seg, start: isStart, polish: !_isEnglish);

    return InkWell(
      key: ValueKey('scan-end-${seg.sourceId}-${isStart ? "start" : "end"}'),
      onTap: () => needsSize && !checkType ? _editSize(seg) : _editEnd(seg, isStart: isStart),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        alignment: AlignmentDirectional.centerStart,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: bad ? _ReviewInk(context).red.withValues(alpha: 0.12) : _ReviewInk(context).fitting,
          border: Border.all(color: bad ? _ReviewInk(context).red : _ReviewInk(context).border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: bad ? _ReviewInk(context).red : _ReviewInk(context).secondary,
              ),
            ),
            if (!needsSize && e.recheckMeasurement && previous != null)
              OutlinedButton(
                key: ValueKey('scan-recheck-${seg.sourceId}-${isStart ? "start" : "end"}'),
                onPressed: () => _measureEnd(seg, e),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  foregroundColor: _ReviewInk(context).red,
                  side: BorderSide(color: _ReviewInk(context).red),
                ),
                child: Text(_tr('Sprawdź ${_fmt(previous)}\u00a0mm', 'Check ${_fmt(previous)}\u00a0mm'),
                    textAlign: TextAlign.center),
              )
            else if (detail != label) ...[
              const SizedBox(height: 2),
              Text(
                detail,
                style: TextStyle(
                    fontSize: 11.5, color: bad ? _ReviewInk(context).red : _ReviewInk(context).muted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _endpointLabel(ScanEndpoint e) {
    if (e.componentId == null) return _tr('otwarty koniec', 'open end');
    if (_reducers[e.componentId] case final size?) {
      return '${_tr("Redukcja", "Reducer")} ${e.componentId} · DN${size.large} × DN${size.small}';
    }
    final raw = e.label?.trim();
    if (e.tool == 'reducer' && (raw == null || raw.isEmpty || raw == e.componentId)) {
      final part = _reviewedScan.components.where((c) => c.id == e.componentId).firstOrNull;
      if (part != null) {
        final (large, small) = scanComponentSizes(part, _reviewedScan.sizeNotation);
        if (large != null || small != null) {
          return '${_tr("Redukcja", "Reducer")} ${e.componentId} · DN${large ?? "?"} × DN${small ?? "?"}';
        }
      }
    }
    final role = switch (e.role) {
      PortRole.run => _tr(' (przelot)', ' (run)'),
      PortRole.branch => _tr(' (odgałęzienie)', ' (branch)'),
      null => '',
    };
    final choice = _currentFitting(e);
    if (choice?.type == 'olet' && e.rawType != 'olet' &&
        (raw == null || raw.isEmpty)) {
      return '${e.rawType}$role';
    }
    final type = e.valveTypeUnknown
        ? _tr('Zawór · sprawdź typ', 'Valve · check type')
        : choice != null
            ? _tr(choice.pl, choice.en)
            : e.rawType ?? _tr('element', 'component');
    if (raw == null || raw.isEmpty || raw == type) return '$type$role';
    if (e.valveTypeUnknown || choice?.valveType != null) {
      return '$raw · $type$role';
    }
    return '$raw$role';
  }

  _TypeChoice? _currentFitting(ScanEndpoint end) {
    if (end.valveTypeUnknown) return null;
    if (end.componentId != null && isOletComponent(_scan.components
        .where((c) => c.id == end.componentId).firstOrNull)) {
      return _kScanTypeChoices.firstWhere((choice) => choice.type == 'olet');
    }
    for (final choice in _kScanTypeChoices) {
      if (choice.valveType != null) {
        if (end.tool == '${choice.valveType}Valve') return choice;
      } else if (choice.type == end.rawType &&
          (choice.type != null || end.componentId == null)) {
        return choice;
      }
    }
    return null;
  }

  Widget _noteLine(IconData icon, Color color, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 12.5, height: 1.3, color: color),
          ),
        ),
      ],
    );
  }

  Widget _tag(String text, Color color) {
    return Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        border: Border.all(color: color.withValues(alpha: 0.7), width: 0.8),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
            fontSize: 10, fontWeight: FontWeight.w900, color: color),
      ),
    );
  }

  // ── Welds tab ───────────────────────────────────────────────────────────

  Widget _saveWithoutWelds() => Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: _canSave ? () => _save() : null,
          icon: const Icon(Icons.playlist_add_check),
          label: Text(_tr('Zapisz bez spoin', 'Save without welds')),
        ),
      );

  String _numberLabel(PlannedWeld w) => [
        if (w.reviewedFrom != null && w.reviewedFrom != w.number)
          _tr('${w.number} (odczyt ${w.reviewedFrom})',
              '${w.number} (read as ${w.reviewedFrom})')
        else
          w.number,
        for (final id in w.segmentIds) _segmentById(id)?.label ?? id,
      ].join(' · ');

  String _jointContext(PlannedWeld w) => [
        for (final id in w.segmentIds)
          if (_segmentById(id) case final s?)
            [s.label, if (s.dn != null) 'DN${s.dn}',
              if (s.isoMm != null) 'ISO ${_fmt(s.isoMm!)} mm',
              if (s.cutMm != null) 'CUT ${_fmt(s.cutMm!)} mm'].join(' · ')
          else
            id,
        if (w.componentId != null) w.componentId!,
        if (w.jointType.isNotEmpty) w.jointType,
        if (w.isField) _tr('montażowa', 'field'),
        if (w.location == 'shop') _tr('warsztatowa', 'shop'),
      ].join(' · ');

  Future<void> _loadNumbers() async {
    if (_saving || _writingMarks || !widget.session.isCurrent) return;
    setState(() => _marks = _Marks.reading);
    try {
      final draft = await _archive.readNumbers(widget.scanRef!);
      if (!mounted || !widget.session.isCurrent) return;
      _numberDraft = draft;
      final Map<String, WeldNumbers> restored;
      try {
        restored = _numbers.restore(draft.choices);
      } on FormatException {
        _apply(() {
          _numberChoices = {};
          _marks = _Marks.invalid;
        }, remember: false);
        return;
      }
      _apply(() {
        _numberChoices = restored;
        _marks = restored.isEmpty ? _Marks.empty : _Marks.restored;
        _saveError = null;
      }, remember: false);
    } catch (error) {
      if (!mounted || !widget.session.isCurrent) return;
      setState(() => _marks = error is ScanNumbersChanged
          ? _Marks.unavailable : _Marks.failedRead);
    }
  }

  Future<void> _storeNumbers() async {
    final draft = _numberDraft;
    if (draft == null || _saving || _writingMarks || !widget.session.isCurrent) return;
    setState(() => _marks = _Marks.saving);
    try {
      final saved = await _archive.saveNumbers(draft, _numberChoices);
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _numberDraft = saved;
        _marks = _numberChoices.isEmpty ? _Marks.reset : _Marks.saved;
        _saveError = null;
      });
    } catch (error) {
      if (!mounted || !widget.session.isCurrent) return;
      setState(() => _marks = error is ScanNumbersChanged
          ? _Marks.conflict : _Marks.failedSave);
    }
  }

  Widget _numberArchiveStatus() {
    final ink = _ReviewInk(context);
    final problem = _marksBlocked && !_writingMarks;
    final color = problem ? ink.red : ink.secondary;
    final message = switch (_marks) {
      _Marks.reading => _tr('Wczytuję numery…', 'Loading weld numbers…'),
      _Marks.saving => _tr('Zapisuję numery…', 'Saving weld numbers…'),
      _Marks.empty => _tr('Zapamiętam poprawki numerów tylko dla tego skanu.',
          'Number edits will be saved for this scan only.'),
      _Marks.saved => _tr('Poprawki zapisane przy skanie.', 'Number edits saved with this scan.'),
      _Marks.reset => _tr('Przywrócono numery ze skanu.', 'Original weld numbers restored.'),
      _Marks.restored => _tr('Wczytano Twoje poprawki numerów.', 'Your number edits were restored.'),
      _Marks.failedRead => _tr('Nie udało się odczytać poprawek.', 'Could not load number edits.'),
      _Marks.failedSave => _tr('Poprawki są tylko na ekranie. Zapisz je przed wyjściem.',
          'Edits are on screen only. Save them before leaving.'),
      _Marks.conflict => _tr('Numery się zmieniły. Wczytanie zastąpi poprawki na ekranie.',
          'Weld numbers changed. Reloading will replace your on-screen edits.'),
      _Marks.invalid => _tr('Zapisane poprawki nie pasują do spoin. Przywróć oryginał i sprawdź numery.',
          'Saved edits do not match these welds. Restore the original and check the numbers.'),
      _Marks.unavailable => _tr('Brak tej wersji skanu. Możesz zapisać same cięcia.',
          'Scan revision unavailable. You can still save cuts only.'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(problem ? Icons.warning_amber_rounded : Icons.bookmark_border,
              size: 18, color: color),
          const SizedBox(width: 6),
          Expanded(child: Text(message, style: TextStyle(color: color, fontSize: 13))),
        ]),
        if (problem && _marks != _Marks.unavailable)
          TextButton(
            key: const Key('scan-number-recover'),
            onPressed: _saving ? null : switch (_marks) {
              _Marks.failedSave || _Marks.invalid => _storeNumbers,
              _ => _loadNumbers,
            },
            child: Text(switch (_marks) {
              _Marks.invalid => _tr('Przywróć numery ze skanu', 'Restore original numbers'),
              _Marks.conflict => _tr('Wczytaj zapisane numery', 'Reload saved numbers'),
              _ => _tr('Spróbuj ponownie', 'Retry'),
            }),
          ),
      ]),
    );
  }

  Future<void> _editNumbers(WeldNumberGroup group) async {
    if (_saving || _marksBlocked || !widget.session.isCurrent) return;
    final result = await Navigator.of(context).push(
        ownerBoundPageRoute<WeldNumbers>(
            builder: (_) => ScanWeldNumberEditor(
                path: widget.imagePath,
                group: group,
                labels: group.rows.map(_jointContext).toList(),
                previous: _numberChoices[group.id],
                reserved: _numbers.reservedFor(group))));
    if (!mounted || !widget.session.isCurrent || result == null) return;
    _apply(() {
      if (result.isEmpty) {
        _numberChoices = {..._numberChoices}..remove(group.id);
      } else {
        _numberChoices = {..._numberChoices, group.id: result};
      }
    }, remember: false);
    await _storeNumbers();
  }

  Widget _numberButton(WeldNumberGroup group, {bool spools = false}) {
    final checked = _numberChoices[group.id];
    final label = _marksBlocked ? _tr('Na ekranie', 'On screen')
        : checked == null ? _tr('Sprawdź numer', 'Check number')
        : _tr('Zmień numery', 'Edit numbers');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: OutlinedButton.icon(
        key: ValueKey('scan-${spools ? 'spools' : 'weld'}-numbers-${group.mark}'),
        style: OutlinedButton.styleFrom(
            disabledForegroundColor: _ReviewInk(context).secondary),
        onPressed: _saving || _marksBlocked ? null : () => _editNumbers(group),
        icon: Icon(_marksBlocked ? Icons.lock_outline
            : checked == null ? Icons.warning_amber_rounded : Icons.edit_outlined),
        label: Text(checked == null
            ? '$label · ${group.mark} (×${group.rows.length})'
            : '$label · ${checked.map((n) => n ?? _tr('pominięto', 'skipped')).join(' / ')}'),
      ),
    );
  }

  Widget _weldsTab() {
    final field = _welds.where((w) => w.isField).length;
    final pending = _welds.where(_numbers.pending);
    final derived =
        _welds.isNotEmpty && _welds.first.source == WeldSource.derived;
    return ListView(
      controller: _weldScroll,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      children: [
        if (_saveError != null) _errorBanner(_saveError!),
        Text(
          _tr(
            'Mapa spoin: ${_welds.length} (montażowych: $field). '
                '${derived ? 'Rysunek nie oznacza spoin — po jednej na każdym '
                    'połączeniu rury z kształtką, numery W-001… nadane przez '
                    'aplikację.' : _numberChoices.isEmpty ? 'Numery i typ z rysunku.' : 'Uwzględniono poprawki numerów.'}',
            'Weld map: ${_welds.length} (field: $field). '
                '${derived ? 'The drawing marks no welds — one per pipe-to-'
                    'fitting joint, numbered W-001… by the app.' : _numberChoices.isNotEmpty ? 'Includes number edits.' : 'Numbers and '
                    'type from the drawing.'}',
          ),
          style: TextStyle(fontSize: 13, color: _ReviewInk(context).secondary),
        ),
        const SizedBox(height: 10),
        if (_welds.isNotEmpty) ...[
          Text(
            _tr('Nowe spoiny z zapisanych cięć trafią do dziennika ze statusem „Oczekuje”. Istniejące wpisy pozostaną bez zmian.',
                'New welds from saved cuts will be added to the journal as pending. Existing entries stay unchanged.'),
            style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).muted),
          ),
          _saveWithoutWelds(),
        ],
        if (pending.isNotEmpty) ...[
          Text(
              _tr('Sprawdź oznaczone spoiny. Do czasu potwierdzenia pominiemy je w dzienniku.',
                  'Check the marked welds. They will be skipped in the journal until confirmed.'),
              style: TextStyle(
                  color: _ReviewInk(context).amber,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
        ],
        if (widget.scanRef != null && _numbers.groups.isNotEmpty) _numberArchiveStatus(),
        for (final group in _numbers.groups) _numberButton(group),
        for (final w in _welds) _weldCard(w),
        if (_welds.isEmpty)
          Text(_tr('Brak spoin do pokazania.', 'No welds to show.'),
              style: TextStyle(color: _ReviewInk(context).muted)),
      ],
    );
  }

  Widget _weldCard(PlannedWeld w) {
    final selected = _segmentById(w.sizeSegmentId);
    final header = _segmentById(w.headerSegmentId);
    final missingCuts = [
      if (header != null && selected != null)
        for (final pipe in [selected, header])
          if (_gate.blocked.contains(pipe)) pipe,
    ];
    final missingPair = w.isBranch && w.needsSizeCheck && _sizeOptions(w).isEmpty;
    final runs = selected?.label ??
        w.segmentIds.map((id) => _segmentById(id)?.label ?? id).join(', ');
    final loc = switch (w.location) {
      'field' => _tr('MONTAŻOWA', 'FIELD'),
      'shop' => _tr('WARSZTATOWA', 'SHOP'),
      _ => _tr('shop/field?', 'shop/field?'),
    };
    final unsure = w.needsNumberCheck;
    final check = w.spoolReview;
    return Container(
      key: w.sizeReviewKey == null
          ? null
          : _weldAnchors.putIfAbsent(w.sizeReviewKey!, () => GlobalKey()),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _ReviewInk(context).card,
        border: Border.all(
            color: unsure || _numbers.pending(w)
                ? _ReviewInk(context).amber
                : _ReviewInk(context).border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: [
              Text(w.number,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w900)),
              _tag(
                  loc,
                  w.isField
                      ? _ReviewInk(context).accent
                      : _ReviewInk(context).secondary),
              if (w.jointType.isNotEmpty)
                _tag(w.jointType, _ReviewInk(context).secondary),
              if (w.numberAssigned)
                _tag(_tr('NR NADANY', 'AUTO NO.'), _ReviewInk(context).muted),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            [
              if (header == null && w.dn != null) 'DN${w.dn}',
              if (header == null && w.odMm != null)
                'OD ${_fmt(w.odMm)}${w.wallMm == null ? '' : ' × ${_fmt(w.wallMm)}'}',
              if (_plan.project.materialText != null)
                _plan.project.materialText!,
              if (header == null && runs.isNotEmpty) _tr('odcinek $runs', 'run $runs'),
              if (w.spoolId != null) 'spool ${_spoolName(w.spoolId!)}',
              if (w.nde != null) 'NDE ${w.nde}',
              if (w.pwht == true) 'PWHT',
            ].join(' · '),
            style: TextStyle(fontSize: 12, color: _ReviewInk(context).muted),
          ),
          if (header != null && selected != null)
            for (final (label, pipe) in [
              (_tr('Króciec', 'Branch'), selected),
              (_tr('Rura główna', 'Header'), header),
            ])
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '$label · ', style: const TextStyle(fontWeight: FontWeight.w700)),
                  TextSpan(text: _tr('odcinek ${pipe.label}', 'run ${pipe.label}')),
                  TextSpan(text: '\n${_pairSize(pipe)}'),
                ])),
              ),
          if (missingCuts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_tr('Bez obu cięć spoina nie trafi do dziennika.',
                'Both cuts are needed to save this weld in the journal.'),
                style: TextStyle(color: _ReviewInk(context).amber)),
            TextButton.icon(
              key: ValueKey('scan-weld-cuts-${w.number}'),
              onPressed: () => _reviewMissingCuts(missingCuts),
              icon: const Icon(Icons.content_cut, size: 18),
              label: Text([
                _tr('Sprawdź cięcia', 'Review cuts'),
                missingCuts.map((s) => '#${s.label}').join(',\u00a0'),
              ].join(' · ')),
            ),
          ],
          if (missingPair && w.segmentIds.isEmpty && w.componentId != null)
            Text(_tr('Sprawdź połączenie z ${w.componentId} na rysunku. Brak potwierdzonego połączenia. Spoina nie trafi do dziennika.',
                'Check the connection to ${w.componentId} on the drawing. No confirmed connection. This weld will be skipped.'),
                style: TextStyle(color: _ReviewInk(context).amber))
          else if (missingPair && w.segmentIds.isEmpty)
            Text(_tr('Nie można potwierdzić połączenia rur. Sprawdź odejście na rysunku. Spoina nie trafi do dziennika.',
                'Pipe connection unconfirmed. Check the branch on the drawing. This weld will be skipped.'),
                style: TextStyle(color: _ReviewInk(context).amber))
          else if (missingPair)
            Text(_tr('Brak dwóch pasujących rur. Sprawdź DN i ścianki w Cięciach. Spoina nie trafi do dziennika.',
                'No matching pipe pair. Check DN and walls in Cuts. This weld will be skipped.'),
                style: TextStyle(color: _ReviewInk(context).amber))
          else if (w.sizeReviewKey != null) ...[
            const SizedBox(height: 8),
            if (w.needsSizeCheck && !w.isBranch)
              Text(_tr('Rury mają różne wymiary.', 'The pipes have different dimensions.'),
                  style: TextStyle(color: _ReviewInk(context).amber)),
            OutlinedButton.icon(
              key: ValueKey('scan-weld-size-${w.number}'),
              onPressed: () => _editWeldSize(w),
              icon: const Icon(Icons.straighten, size: 18),
              label: Text(w.requiredHeaderId != null
                  ? w.needsSizeCheck
                      ? _tr('Sprawdź parę rur', 'Check pipe pair')
                      : _tr('Pokaż parę rur', 'View pipe pair')
                  : w.isBranch
                  ? w.needsSizeCheck
                      ? _tr('Wskaż króciec i rurę główną', 'Select branch and header')
                      : _tr('Zmień parę rur', 'Change pipe pair')
                  : w.needsSizeCheck
                  ? _tr('Wybierz wymiary rury', 'Choose pipe dimensions')
                  : _tr('Zmień wybór rury', 'Change pipe selection')),
            ),
          ],
          if (check != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: ValueKey('scan-weld-spool-${w.number}'),
              onPressed: () => _editWeldSpool(w),
              icon: Icon(
                  w.needsSpoolCheck
                      ? Icons.warning_amber_rounded
                      : Icons.edit_outlined,
                  size: 18),
              label: Text(w.needsSpoolCheck
                  ? "${_tr('Wybierz spool', 'Choose spool')} · ${check.options.map(_spoolName).join(' / ')}"
                  : _tr('Zmień spool spoiny', 'Change weld spool')),
            ),
          ],
          if (unsure)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _tr('Niepewny odczyt spoiny — sprawdź numer na rysunku.',
                    'Low-confidence weld reading — check its number.'),
                style:
                    TextStyle(fontSize: 12, color: _ReviewInk(context).amber),
              ),
            ),
        ],
      ),
    );
  }

  // ── Materials tab ───────────────────────────────────────────────────────

  Widget _bomTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      children: [
        Text(
          _tr(
            'Materiały ze skanu (kształtki policzone na trasie, rura jako '
                'suma cięć) porównane z tabelą materiałową rysunku.',
            'Materials from the scan (fittings counted on the route, pipe as '
                'the sum of the cuts) against the drawing\'s bill of '
                'materials.',
          ),
          style: TextStyle(fontSize: 13, color: _ReviewInk(context).secondary),
        ),
        const SizedBox(height: 10),
        if (_scan.billOfMaterials.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              _tr('Rysunek nie ma tabeli materiałowej (albo AI jej nie '
                  'odczytała) — pokazuję tylko to, co wynika ze skanu.',
                  'The drawing has no bill of materials (or the AI did not '
                  'read it) — showing only what the scan gives.'),
              style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).amber),
            ),
          ),
        for (final l in _bom) _bomCard(l),
      ],
    );
  }

  Widget _bomCard(BomLine l) {
    final color = switch (l.status) {
      BomLineStatus.ok => _ReviewInk(context).green,
      BomLineStatus.mismatch => _ReviewInk(context).red,
      BomLineStatus.notCompared => _ReviewInk(context).muted,
    };
    final icon = switch (l.status) {
      BomLineStatus.ok => Icons.check_circle,
      BomLineStatus.mismatch => Icons.error_outline,
      BomLineStatus.notCompared => Icons.remove_circle_outline,
    };
    String q(double? v) => v == null ? '—' : _fmt(v);
    final unit = l.unit == 'szt' ? _tr('szt', 'pcs') : l.unit;
    final note = _isEnglish ? l.noteEn : l.notePl;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _ReviewInk(context).card,
        border: Border.all(
            color: l.status == BomLineStatus.mismatch ? _ReviewInk(context).red : _ReviewInk(context).border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_isEnglish ? l.labelEn : l.labelPl,
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(
                  _tr('rysunek ${q(l.drawingQty)} $unit · skan '
                      '${q(l.scanQty)} $unit',
                      'drawing ${q(l.drawingQty)} $unit · scan '
                      '${q(l.scanQty)} $unit'),
                  style: TextStyle(fontSize: 12, color: _ReviewInk(context).muted),
                ),
                if (note.isNotEmpty)
                  Text(note, style: TextStyle(fontSize: 12, color: color)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Spools tab ──────────────────────────────────────────────────────────

  Widget _spoolsTab() {
    final included = _gate.savable.map((seg) => seg.sourceId).toSet();
    return ListView(
      controller: _spoolScroll,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      children: [
        if (_saveError != null) _errorBanner(_saveError!),
        if (_scan.spools.isEmpty && _segments.every((s) => s.spoolId == null))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              _tr('Rysunek nie dzieli trasy na spoole — cała trasa poniżej.',
                  'The drawing marks no spools — the whole route below.'),
              style: TextStyle(
                  fontSize: 12.5, color: _ReviewInk(context).secondary),
            ),
          ),
        if (widget.scanRef != null && _numbers.groups.isNotEmpty) _numberArchiveStatus(),
        for (final group in _numbers.groups) _numberButton(group, spools: true),
        for (final w in _welds) ...[
          if (w.needsSizeCheck && _sizeOptions(w).isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: OutlinedButton.icon(
                key: ValueKey('scan-spools-size-${w.number}'),
                onPressed: () => _editWeldSize(w),
                icon: const Icon(Icons.straighten),
                label: Text(_tr('Wybierz wymiary spoiny ${w.number}',
                    'Choose dimensions for weld ${w.number}')),
              ),
            ),
          if (w.needsSpoolCheck)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: OutlinedButton.icon(
                onPressed: () => _editWeldSpool(w),
                icon: const Icon(Icons.warning_amber_rounded),
                label: Text(_tr('Wybierz spool spoiny ${w.number}',
                    'Choose spool for weld ${w.number}')),
              ),
            ),
        ],
        for (final s in _spools)
          if (s.segments.isNotEmpty || s.welds.isNotEmpty)
            _spoolCard(s, included),
        if (_welds.isNotEmpty) _saveWithoutWelds(),
      ],
    );
  }

  Widget _spoolCard(ScanSpoolSummary s, Set<String> included) {
    // A plausible number may still be blocked. Use exactly the CUT save set.
    final cuts =
        s.segments.where((seg) => included.contains(seg.sourceId)).toList();
    final total =
        cuts.fold<double>(0, (sum, seg) => sum + seg.cutMm!).toStringAsFixed(1);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _ReviewInk(context).card,
        border: Border.all(color: _ReviewInk(context).border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.id != null
                ? s.label
                : s.welds.any((w) => w.needsSpoolCheck)
                    ? _tr('Bez przypisanego spoolu', 'No spool assigned')
                    : _tr('Poza spoolami', 'Outside spools'),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          if (s.segments.isNotEmpty)
            Text(
              _tr(
                'Suma CUT (${cuts.length} z ${s.segments.length}) · $total mm',
                'Total CUT (${cuts.length} of ${s.segments.length}) · $total mm',
              ),
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _ReviewInk(context).accent),
            ),
          Text(
            _tr(
              'Spoiny: ${s.welds.length} (montażowe: ${s.fieldWelds})',
              'Welds: ${s.welds.length} (field: ${s.fieldWelds})',
            ),
            style: TextStyle(fontSize: 12, color: _ReviewInk(context).muted),
          ),
          const SizedBox(height: 6),
          for (final seg in s.segments)
            if (included.contains(seg.sourceId))
              Text(
                  '• ${seg.label}: CUT ${seg.cutMm!.toStringAsFixed(1)} mm${seg.dn == null ? "" : " · DN${seg.dn}"}',
                  style: const TextStyle(fontSize: 12.5))
            else
              Text(
                  '• ${seg.label}: ${_tr("NIE CIĄĆ · do sprawdzenia", "DO NOT CUT · needs review")}',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _ReviewInk(context).red)),
          if (s.welds.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${_tr('Spoiny', 'Welds')}: ${s.welds.map((w) => w.isField ? '${w.number} (FW)' : w.number).join(', ')}',
                style: TextStyle(
                    fontSize: 12, color: _ReviewInk(context).secondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final withJournal =
        (_tabs.index == 1 || _tabs.index == 3) && _welds.isNotEmpty;
    final pending = _welds.where(_numbers.pending).length;
    final missing = _cutsBlocked || _saving ? null : _missingField;
    final projectBlocked = _gate.projectGaps.length;
    final blockedCuts = _gate.blocked.length;
    final String status;
    final Color statusColor;
    if (_cutsBlocked) {
      status = _cutState == _CutStatus.saving || _cutState == _CutStatus.reading
          ? _tr('Proszę czekać…', 'Please wait…')
          : _tr('Sprawdź poprawki w Cięciach', 'Check edits under Cuts');
      statusColor = _cutState == _CutStatus.failedSave
          ? _ReviewInk(context).red : _ReviewInk(context).secondary;
    } else if (missing != null) {
      status = switch (missing) {
        _PipeField.gap => _tr('Wpisz szczelinę na spoinę', 'Enter the gap per weld'),
        _PipeField.diameter => _tr('Wpisz średnicę OD', 'Enter outside diameter'),
        _PipeField.wall => _tr('Wpisz grubość ścianki', 'Enter wall thickness'),
        _PipeField.material => _tr('Wybierz materiał', 'Choose material'),
      };
      statusColor = _ReviewInk(context).red;
    } else if (_requiresRescan) {
      status = _tr('Potrzebny nowy skan', 'New scan required');
      statusColor = _ReviewInk(context).red;
    } else if (projectBlocked > 0) {
      status = _tr('Uzupełnij $projectBlocked ${_gapWord(projectBlocked)}',
          'Fix $projectBlocked blocking item(s)');
      statusColor = _ReviewInk(context).red;
    } else if (_gate.savable.isEmpty) {
      status = _tr('Żadne cięcie nie jest gotowe', 'No cut is ready');
      statusColor = _ReviewInk(context).red;
    } else if (blockedCuts > 0) {
      status = _tr('Zapiszę ${_gate.savable.length} z ${_segments.length} cięć',
          'Saving ${_gate.savable.length} of ${_segments.length} cuts');
      statusColor = _ReviewInk(context).amber;
    } else if (withJournal && _marksBlocked) {
      status = _writingMarks ? _tr('Proszę czekać…', 'Please wait…')
          : _tr('Sprawdź numery spoin', 'Check weld numbers');
      statusColor = _ReviewInk(context).amber;
    } else if (withJournal && pending > 0) {
      status =
          _tr('Spoiny do sprawdzenia · $pending', 'Welds to review · $pending');
      statusColor = _ReviewInk(context).amber;
    } else {
      status = _tr('Gotowe do zapisu', 'Ready to save');
      statusColor = _ReviewInk(context).green;
    }
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _gapMm == null || _diameterMm == null || _wallThicknessMm == null ||
                  _gate.savable.isEmpty
              ? _tr('Brak wyniku CUT', 'CUT unavailable')
              : '${_tr('Suma CUT', 'Total CUT')}: ${_totalCutMm.toStringAsFixed(1)} mm',
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              color: _ReviewInk(context).accent),
        ),
        const SizedBox(height: 2),
        Text(
          status,
          style: TextStyle(
            fontSize: 12,
            color: statusColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
    final summary = missing == null
        ? details
        : Semantics(
            button: true,
            child: Material(
              color: statusColor.withValues(alpha: .07),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                key: const Key('scan-next-field'),
                borderRadius: BorderRadius.circular(12),
                onTap: _goToMissingField,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(children: [
                      Expanded(child: details),
                      Icon(Icons.chevron_right, color: statusColor),
                    ]),
                  ),
                ),
              ),
            ),
          );
    final button = FilledButton.icon(
      style: FilledButton.styleFrom(
          disabledForegroundColor: _ReviewInk(context).secondary),
      onPressed: _canSave && !(withJournal && _marksBlocked)
          ? () => _save(withJournal: withJournal) : null,
      icon: _saving && !_awaitingReview
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(withJournal ? Icons.menu_book : Icons.playlist_add_check),
      label: Text(
          withJournal
              ? _tr('Zapisz ze spoinami', 'Save with welds')
              : _tr('Zapisz projekt', 'Save project'),
          textAlign: TextAlign.center),
    );
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: _ReviewInk(context).card,
          border: Border(top: BorderSide(color: _ReviewInk(context).border)),
        ),
        child: LayoutBuilder(builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final handover = Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: FitterHandoverBar(
              enabled: !_saving,
              onQuote: _handoverQuote,
              onJournal: (!_canSave || _marksBlocked || _welds.isEmpty)
                  ? null
                  : () => _save(withJournal: true, openJournal: true),
            ),
          );
          if (constraints.maxWidth < (withJournal ? 395 : 360) * scale) {
            return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 5,
                children: [handover, summary, button]);
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              handover,
              Row(children: [
                Expanded(child: summary),
                const SizedBox(width: 10),
                Flexible(child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  heightFactor: 1,
                  child: button,
                ))
              ]),
            ],
          );
        }),
      ),
    );
  }

  /// PL plural for "brak / braki / braków".
  String _gapWord(int n) {
    if (n == 1) return 'brak';
    final mod10 = n % 10;
    final mod100 = n % 100;
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return 'braki';
    }
    return 'braków';
  }
}

// ── helpers ────────────────────────────────────────────────────────────────

double? _positive(String raw) {
  final v = parseDecimal(raw);
  if (v == null || !v.isFinite || v <= 0) return null;
  return v;
}

String _fmt(double? v) {
  if (v == null) return '';
  if ((v - v.roundToDouble()).abs() < 0.005) return v.toStringAsFixed(0);
  return v.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
}

/// One entry of the component picker.
///
/// [type] uses the same vocabulary the scanner backend emits, so a choice
/// made here goes back through exactly the classification path an AI-read
/// component takes. `null` is the open end of the spool.
class _TypeChoice {
  final String? type;
  final String? valveType;
  final String pl;
  final String en;

  /// Not a type: "type the take-out / body length by hand".
  final bool typedValue;
  const _TypeChoice(this.type, this.pl, this.en,
      {this.valveType, this.typedValue = false});
}

/// Types the fitter can pick from. Deliberately limited to what
/// [planFromScan] can actually classify — offering a type that resolves to
/// nothing would just move the blockage.
const List<_TypeChoice> _kScanTypeChoices = [
  _TypeChoice(null, 'Otwarty koniec', 'Open end'),
  _TypeChoice('elbow90', 'Kolano 90°', 'Elbow 90°'),
  _TypeChoice('elbow45', 'Kolano 45°', 'Elbow 45°'),
  _TypeChoice('tee', 'Trójnik', 'Tee'),
  _TypeChoice('olet', 'Olet (weldolet / sockolet)', 'Olet (weldolet / sockolet)'),
  _TypeChoice('reducer', 'Redukcja', 'Reducer'),
  _TypeChoice('flange', 'Kołnierz', 'Flange'),
  _TypeChoice('blindFlange', 'Kołnierz ślepy', 'Blind flange'),
  _TypeChoice('cap', 'Zaślepka', 'Cap'),
  _TypeChoice('valve', 'Zawór zasuwowy', 'Gate valve', valveType: 'gate'),
  _TypeChoice('valve', 'Zawór kulowy', 'Ball valve', valveType: 'ball'),
  _TypeChoice('valve', 'Zawór zwrotny', 'Check valve', valveType: 'check'),
  _TypeChoice('valve', 'Zawór grzybkowy', 'Globe valve', valveType: 'globe'),
  _TypeChoice('valve', 'Przepustnica', 'Butterfly valve',
      valveType: 'butterfly'),
  _TypeChoice('weld', 'Spoina', 'Weld'),
  _TypeChoice('fieldWeld', 'Spoina montażowa', 'Field weld'),
  _TypeChoice('support', 'Podpora', 'Support'),
];

class _TypePickerSheet extends StatelessWidget {
  final String title;
  final _TypeChoice? current;
  final String Function(String pl, String en) tr;

  /// Offer "type the take-out / body length by hand" first — for an end
  /// the tables cannot give (an olet, a thread, a class without a table).
  final bool offerTypedValue;
  final String typedValueLabel;

  const _TypePickerSheet({
    required this.title,
    required this.current,
    required this.tr,
    this.offerTypedValue = false,
    this.typedValueLabel = '',
  });

  @override
  Widget build(BuildContext context) {
    final english = context.language == AppLanguage.en;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                title,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w800),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                tr(
                  'Wybierz element z rysunku. Jeśli brakuje wymiaru, wpisz go z karty producenta lub pomiaru.',
                  'Select the fitting shown. Use a measurement or the manufacturer’s data for missing dimensions.',
                ),
                style: TextStyle(fontSize: 12, color: _ReviewInk(context).secondary),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (offerTypedValue)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.edit, size: 20, color: _ReviewInk(context).accent),
                      title: Text(typedValueLabel,
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      onTap: () => Navigator.pop(
                          context,
                          const _TypeChoice(null, '', '', typedValue: true)),
                    ),
                  for (final choice in _kScanTypeChoices)
                    ListTile(
                      key: choice == current ? const Key('scan-current-fitting') : null,
                      selected: choice == current,
                      selectedColor: _ReviewInk(context).accent,
                      trailing: choice == current ? const Icon(Icons.check) : null,
                      dense: true,
                      leading: Icon(
                        choice.type == null
                            ? Icons.horizontal_rule
                            : Icons.settings_input_component,
                        size: 20,
                        color: choice == current ? _ReviewInk(context).accent : _ReviewInk(context).muted,
                      ),
                      title: Text(english ? choice.en : choice.pl),
                      onTap: () => Navigator.pop(context, choice),
                    ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


/// Ręczna korekta wymiaru odczytanego ze zdjęcia.
///
/// To jest miejsce, w którym monter poprawia model: skan bywa nieostry, a wymiar
/// z izometrii bywa zapisany działaniem (`3000+525-80`) albo w calach (`76"`).
/// Dlatego pole przyjmuje CAŁE WYRAŻENIE, a nie samą liczbę, i pokazuje wynik na
/// żywo — monter widzi milimetry, zanim zatwierdzi, i nie musi liczyć w głowie.
class _DimensionDialog extends StatefulWidget {
  /// Numer segmentu na liście — ten sam, który monter widzi na ekranie.
  final int seqNo;

  /// Etykieta odcinka z rysunku (spool/nr), gdy jest.
  final String? label;

  /// Wyrażenie do edycji; puste, gdy AI nie odczytało wymiaru.
  final String initial;

  final String? imagePath;
  final double? readMm;
  final String? projection;
  final double? projectedMm;
  final List<String> endpoints;

  const _DimensionDialog({
    required this.seqNo, this.label, required this.initial, this.imagePath,
    this.readMm, required this.endpoints, this.projection, this.projectedMm,
  });

  @override
  State<_DimensionDialog> createState() => _DimensionDialogState();
}

class _DimensionDialogState extends State<_DimensionDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial);
  double? _mm;
  String? _blad;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _przelicz(_ctrl.text, notify: false);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  /// Liczy na każdym znaku, żeby monter widział wynik od razu. Puste pole nie
  /// jest błędem — to po prostu „jeszcze nie podałem wymiaru”.
  void _przelicz(String tekst, {bool notify = true}) {
    _mm = null;
    _blad = null;
    final t = tekst.trim();
    if (t.isNotEmpty) {
      try {
        final v = (t.length <= 512 ? UnitParser.parseToMm(t) : null) ??
            parseIsoExpression(t);
        if (v.isFinite && v > 0) {
          _mm = v;
        } else {
          _blad = _tr('Wymiar musi być większy od zera.',
              'The dimension must be greater than zero.');
        }
      } on FormatException {
        _blad = _tr('Sprawdź zapis. Przykłady to 3000+525-80 lub 76".',
            'Check the format. Try 3000+525-80 or 76".');
      }
    }
    if (notify) setState(() {});
  }

  void _save() {
    if (_mm == null) return;
    Haptic.saved();
    Navigator.pop(context, (mm: _mm!, expr: _ctrl.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final gotowe = _mm != null;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final height = MediaQuery.sizeOf(context).height - keyboard;
    final compact = keyboard > 0 && height < 480;
    final low = compact && height < 270;
    final title = _tr('Wymiar odcinka ${widget.label ?? widget.seqNo}',
        'Segment ${widget.label ?? widget.seqNo} dimension');
    final read = widget.readMm;
    final changed = gotowe && read != null && read.isFinite &&
        (read - _mm!).abs() > kDimensionTextToleranceMm;
    final content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _ctrl,
            key: const Key('scan-dimension-value'),
            autofocus: widget.imagePath == null,
            // Klawiatura MUSI mieć kropkę: podpowiedź pokazuje wymiar dziesiętny,
            // a iOS na zwykłym `number` kropki nie daje (audyt 2026-08-29).
            // Działania (+ − × ( ) ") dokłada pasek przycisków pod polem —
            // klawiatura dziesiętna iOS ich nie ma. Filtr to ten sam zestaw
            // znaków, który rozumie parser ISO (wcześniej gubił ×, · i /,
            // więc wklejone „5×200" zamieniało się po cichu w 5200).
            keyboardType: numberKeyboard(),
            inputFormatters: isoExpressionInputFormatters(),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            decoration: InputDecoration(
              isDense: low,
              labelText: compact ? _tr('Wymiar', 'Dimension')
                  : _tr('Wymiar z rysunku', 'Dimension from the drawing'),
              hintText: '3000+525-80',
              // Android's numeric keyboard has no inch mark, and the second
              // row of expression keys may be below the fold on a phone.
              suffixIcon: MediaQuery.viewInsetsOf(context).bottom > 0
                  ? IconButton(
                      key: const Key('scan-inch-key'),
                      tooltip: _tr('Wstaw znak cali', 'Insert inch mark'),
                      onPressed: () => _przelicz(insertAtCursor(_ctrl, '"')),
                      icon: const Text('″', style: TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w700)),
                    )
                  : null,
              helperText: low ? null : keyboard > 0
                  ? _tr('Domyślnie mm · " = cale', 'Default mm · " = inches')
                  : _tr('Bez jednostki przyjmuję mm. Znak " oznacza cale dla całego działania.',
                      'Defaults to mm. A final " means inches for the entire expression.'),
              helperMaxLines: 6,
              errorText: _blad,
              errorMaxLines: 6,
            ),
            onChanged: _przelicz,
            onSubmitted: (_) => FocusScope.of(context).unfocus(),
          ),
          if (!low) const SizedBox(height: 8),
          Row(children: [
            if (compact)
              IconButton(
                tooltip: _tr('Pokaż działania', 'Show operators'),
                onPressed: () => FocusManager.instance.primaryFocus?.unfocus(),
                icon: const Icon(Icons.calculate_outlined),
              )
            else
              Icon(Icons.straighten, size: 18, color: _ReviewInk(context).muted),
            const SizedBox(width: 8),
            Expanded(child: Text(
              gotowe ? 'ISO ${_fmt(_mm)} mm' : _tr('Brak wymiaru', 'No dimension'),
              key: const Key('scan-iso-converted'),
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800,
                  color: gotowe ? _ReviewInk(context).green : _ReviewInk(context).muted),
            )),
            if (low && changed)
              Expanded(child: Text(
                _tr('Było ${_fmt(read)} mm. Sprawdź jednostkę.',
                    'Was ${_fmt(read)} mm. Check the unit.'),
                style: TextStyle(color: _ReviewInk(context).amber, fontWeight: FontWeight.w700),
              )),
          ]),
          if (widget.projection case final formula?) ...[
            const SizedBox(height: 8),
            Text(_tr('Z rzutów · $formula mm', 'From projections · $formula mm'),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            if (widget.projectedMm != _mm)
              OutlinedButton(
                key: const Key('scan-use-projection'),
                onPressed: () {
                  final text = isoLengthExpression(widget.projectedMm!);
                  _ctrl.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
                  _przelicz(text);
                },
                child: Text(_tr('Wstaw wynik z rzutów', 'Use projected length')),
              ),
          ],
          if (changed && !low) Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_tr(
              'Poprzednio ${_fmt(read)} mm. Sprawdź jednostkę przed zapisem.',
              'Previously ${_fmt(read)} mm. Check the unit before saving.'),
              style: TextStyle(color: _ReviewInk(context).amber, fontWeight: FontWeight.w700)),
          ),
          if (!compact) const SizedBox(height: 10),
          if (!compact)
            IsoExpressionKeyBar(
              controller: _ctrl,
              onChanged: _przelicz,
              keys: keyboard == 0 ? kIsoExpressionKeys
                  : kIsoExpressionKeys.where((key) => key.insert != '"').toList(),
            ),
          if (widget.imagePath != null)
            for (final side in widget.endpoints)
              Padding(padding: const EdgeInsets.only(top: 10), child: Text(side)),
        ]);
    final actions = [
      TextButton(onPressed: () => Navigator.pop(context),
        child: Text(_tr('Anuluj', 'Cancel'),
            style: TextStyle(color: _ReviewInk(context).secondary))),
      FilledButton(
        key: const Key('scan-save-dimension'),
        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF09695E), foregroundColor: Colors.white),
        onPressed: gotowe ? _save : null,
        child: Text(widget.projection != null && gotowe
            ? _tr('Zapisz ${_fmt(_mm)} mm', 'Save ${_fmt(_mm)} mm')
            : _tr('Zapisz', 'Save')),
      ),
    ];
    if (widget.imagePath case final path?) {
      return ScanPhotoComparison(path: path, title: title, fields: content, actions: actions);
    }
    return AlertDialog(
      scrollable: true,
      insetPadding: EdgeInsets.symmetric(horizontal: 14, vertical: low ? 4 : 18),
      contentPadding: compact ? EdgeInsets.fromLTRB(16, low ? 10 : 14, 16, 4) : null,
      actionsPadding: compact ? const EdgeInsets.fromLTRB(12, 0, 12, 6) : null,
      backgroundColor: _ReviewInk(context).card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: _ReviewInk(context).border)),
      title: low ? null : Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
      content: SizedBox(width: 440, child: content), actions: actions,
    );
  }
}


/// Jedna liczba od montera (take-out, długość korpusu, ścianka) — pole
/// liczbowe z przecinkiem albo kropką, tylko wartość dodatnia.
class _NumberDialog extends StatefulWidget {
  final String title;
  final String help;
  final double? initial;
  final String unit;
  final String Function(String pl, String en) tr;

  final VoidCallback? onClear;

  final double? outsideDiameter;

  const _NumberDialog({
    this.outsideDiameter,
    this.onClear,
    required this.title,
    required this.help,
    required this.initial,
    required this.unit,
    required this.tr,
  });

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: _fmt(widget.initial));

  double? get _value {
    final v = parseDecimal(_ctrl.text);
    if (v == null || !v.isFinite || v <= 0) return null;
    return v;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _value;
    final od = widget.outsideDiameter;
    final invalidWall = value != null && od != null && 2 * value >= od;
    final ok = value != null && !invalidWall;
    return AlertDialog(
      backgroundColor: _ReviewInk(context).card,
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: Text(widget.title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.help,
              style: TextStyle(fontSize: 12.5, color: _ReviewInk(context).secondary)),
          const SizedBox(height: 10),
          TextField(
            controller: _ctrl,
            autofocus: true,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              suffixText: widget.unit,
              errorMaxLines: 4,
              errorText: _ctrl.text.trim().isEmpty || ok
                  ? null
                  : invalidWall
                  ? widget.tr('Ścianka musi być cieńsza niż połowa Ø ${_fmt(od)} mm.',
                      'Wall must be less than half of Ø ${_fmt(od)} mm.')
                  : widget.tr('Wpisz liczbę większą od zera.',
                      'Enter a number greater than zero.'),
            ),
          ),
        ],
      ),
      actions: [
        if (widget.onClear != null)
          TextButton(
            key: const Key('scan-remove-measurement'),
            onPressed: () {
              widget.onClear!();
              Navigator.pop(context);
            },
            child: Text(widget.tr('Usuń ręczny pomiar', 'Remove measurement')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.tr('Anuluj', 'Cancel'),
              style: TextStyle(color: _ReviewInk(context).secondary)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF09695E), foregroundColor: Colors.white),
          onPressed: ok ? () => Navigator.pop(context, _value) : null,
          child: Text(widget.tr('Zapisz', 'Save')),
        ),
      ],
    );
  }
}
