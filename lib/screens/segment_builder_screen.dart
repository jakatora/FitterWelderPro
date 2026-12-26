import '../widgets/workshop_app_bar.dart';
import '../widgets/account_session_popup.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../database/component_library_dao.dart';
import '../i18n/app_language.dart';
import '../models/library_component.dart';
import '../models/segment.dart';
import '../models/iso_fitting.dart';
import '../database/segment_dao.dart' show SegmentEditConflict;
import '../services/cut_list_summary.dart' show segmentLabel;
import '../services/iso_parser.dart';
import '../services/prefab_engine.dart';
import '../utils/haptic.dart';
import '../utils/decimal_input_text.dart';
import '../widgets/component_icon.dart';
import '../widgets/help_button.dart';
import '../widgets/iso_expression_keys.dart';
import '../widgets/number_field.dart';
import '../widgets/reducer_spec_dialog.dart';
import '../theme/app_theme.dart' show kTextMut;

// `splitIsoRef` lives next to the rule that decodes a saved row for the
// gap recompute; re-exported so this screen stays its home for callers.
export '../services/prefab_engine.dart' show splitIsoRef;

// ─── Punkt referencyjny ISO ────────────────────────────────────────────────
// Określa, od/do którego miejsca na komponencie mierzony jest wymiar ISO.
//
//  FACE_NEAR  = czoło bliskie (gdzie wchodzi rura)             → offset = 0
//  AXIS       = oś / punkt przecięcia centerlines (axial only) → offset = axisMm
//  CENTER     = środek komponentu                              → offset = length/2
//  FACE_FAR   = czoło dalekie (przeciwna strona)               → offset = length
//  OPEN       = logiczny (OPEN_END, PIPE)                      → offset = 0
//
enum IsoRefPoint { faceNear, axis, center, faceFar, open }

extension IsoRefPointExt on IsoRefPoint {
  String get code {
    switch (this) {
      case IsoRefPoint.faceNear: return 'FACE_NEAR';
      case IsoRefPoint.axis:     return 'AXIS';
      case IsoRefPoint.center:   return 'CENTER';
      case IsoRefPoint.faceFar:  return 'FACE_FAR';
      case IsoRefPoint.open:     return 'OPEN';
    }
  }

  String label(BuildContext ctx) {
    switch (this) {
      case IsoRefPoint.faceNear: return ctx.tr(pl: 'Czoło bliskie', en: 'Near face');
      case IsoRefPoint.axis:     return ctx.tr(pl: 'Oś', en: 'Axis');
      case IsoRefPoint.center:   return ctx.tr(pl: 'Środek', en: 'Center');
      case IsoRefPoint.faceFar:  return ctx.tr(pl: 'Czoło dalekie', en: 'Far face');
      case IsoRefPoint.open:     return ctx.tr(pl: 'Koniec otwarty', en: 'Open end');
    }
  }

  String shortLabel(BuildContext ctx) {
    switch (this) {
      case IsoRefPoint.faceNear: return ctx.tr(pl: 'czoło bl.', en: 'near face');
      case IsoRefPoint.axis:     return ctx.tr(pl: 'oś', en: 'axis');
      case IsoRefPoint.center:   return ctx.tr(pl: 'środek', en: 'center');
      case IsoRefPoint.faceFar:  return ctx.tr(pl: 'czoło dal.', en: 'far face');
      case IsoRefPoint.open:     return '';
    }
  }
}

// ─── Dostępne punkty dla danego typu komponentu ───────────────────────────
List<IsoRefPoint> _availableRefPoints(LibraryComponent comp) {
  if (comp.isAxial) {
    return [IsoRefPoint.axis, IsoRefPoint.faceNear];
  }
  if (comp.type == 'REDUCER') {
    return [IsoRefPoint.faceNear, IsoRefPoint.faceFar];
  }
  return [IsoRefPoint.faceNear, IsoRefPoint.center, IsoRefPoint.faceFar];
}

/// Reference point the sheet marks as default for [comp] — and the fallback
/// when a saved row's point cannot be recovered.
///
/// * Elbows and tees: the axis — isometrics dimension fittings centre to
///   centre.
/// * FLANGE: the FAR face. An isometric dimension to a flange ends at its
///   sealing face (the raised face / gasket face), and in this sheet that is
///   the face away from the pipe: the pipe is welded to the END of the hub
///   (weld neck) or sits in the bore (slip-on), so the whole flange length L
///   lies inside the dimension and comes off the cut. The ISO notebook counts
///   a weld-neck flange the same way (B16.5 column Y, raised face to hub end,
///   see `isoFlangeAxialLengthMm`). The near face used to be the default, so
///   a DN100 WN flange (L 76 mm) left the pipe 76 mm long.
/// * VALVE (and the rest): the NEAR face. A dimension to a valve ends at the
///   valve's own end face — the one the pipe meets; taking the whole body
///   off (229 mm for a DN100 gate valve) would leave the pipe short.
IsoRefPoint _defaultRefPoint(LibraryComponent comp) {
  if (comp.isAxial) return IsoRefPoint.axis;
  if (comp.type == 'FLANGE') return IsoRefPoint.faceFar;
  return IsoRefPoint.faceNear;
}

/// Public view of the default reference point, for tests and callers.
IsoRefPoint defaultRefPointFor(LibraryComponent comp) => _defaultRefPoint(comp);

/// Offset (mm) the builder takes off for [comp] measured to [ref].
double refPointOffsetMm(LibraryComponent comp, IsoRefPoint ref) =>
    _calcOffset(comp, ref);

/// Reference point of a library anchor restored from a saved row.
///
/// A packed code written by this screen wins. A row from before the packing
/// (`'FACE'`, or an empty END half) names no point, and the component's
/// current default is not a safe stand-in: defaults may change, and the row
/// was cut with whatever point produced its stored [storedValueMm]. So the
/// point whose offset reproduces that stored value is taken first, and only
/// when none does (the library value changed since) the default.
IsoRefPoint restoredRefPoint(
  LibraryComponent comp,
  String code, {
  required double storedValueMm,
}) {
  for (final p in IsoRefPoint.values) {
    if (p.code == code) return p;
  }
  for (final p in _availableRefPoints(comp)) {
    if ((_calcOffset(comp, p) - storedValueMm).abs() < 0.05) return p;
  }
  return _defaultRefPoint(comp);
}

// ─── Obliczenie offsetu ────────────────────────────────────────────────────
double _calcOffset(LibraryComponent comp, IsoRefPoint ref) {
  switch (ref) {
    case IsoRefPoint.open:
    case IsoRefPoint.faceNear:
      return 0;
    case IsoRefPoint.axis:
      return comp.axisMm ?? 0;
    case IsoRefPoint.center:
      if (comp.isAxial) return comp.axisMm ?? 0;
      return (comp.lengthMm ?? 0) / 2.0;
    case IsoRefPoint.faceFar:
      if (comp.isAxial) return comp.axisMm ?? 0;
      return comp.lengthMm ?? 0;
  }
}

// ─── CUT ───────────────────────────────────────────────────────────────────

/// The engine stop-type an ISO reference point stands for.
///
/// The reference point records WHERE on the anchor the tape was hooked, which
/// is exactly what [SideStop] models: near face and open end stop at the pipe
/// face, axis and centre stop on the component's centreline, far face runs
/// through the whole body to the other side of it.
///
/// Goes through [sideStopForRefCode] — the table a saved row is decoded with —
/// so the enum on screen and the code in the database cannot disagree.
SideStop stopForRefPoint(IsoRefPoint ref) => sideStopForRefCode(ref.code)!;

/// CUT length of one builder segment in millimetres, or NaN when the numbers
/// cannot make a cuttable pipe (ISO shorter than what the ends and the weld
/// gaps take off it).
///
/// Goes through [PrefabEngine] instead of doing its own arithmetic, because
/// the engine is the single source of truth for CUT: the builder used to
/// subtract `welds × gap` in a formula the engine did not know existed. The
/// gap now lives in the engine ([PrefabEngine.anchoredCutMm]), and the scan
/// review reads the same rule with the same project gap. The ISO notebook
/// applies the same rule with its sketch's own gap (default 0), which a CUT
/// project created from the sketch inherits (see [PrefabEngine.cutLengthMm]).
///
/// [startOffsetMm] / [endOffsetMm] are the offsets from `_calcOffset` — the
/// distance from the anchor's reference point to the pipe face — handed to
/// the engine as the take-out or the body length according to that side's
/// stop, which is the same number either way.
double builderCutMm({
  required double isoMm,
  required IsoRefPoint startRef,
  required double startOffsetMm,
  required IsoRefPoint endRef,
  required double endOffsetMm,
  required double gapMm,
  required int welds,
}) {
  // Both stops are known exactly here, so the engine is given them outright
  // and needs no DimRef to guess from — which also lets the builder express
  // shapes DimRef cannot name, such as far-face on BOTH anchors.
  return PrefabEngine.anchoredCutMm(
    isoMm: isoMm,
    startStop: stopForRefPoint(startRef),
    startOffsetMm: startOffsetMm,
    endStop: stopForRefPoint(endRef),
    endOffsetMm: endOffsetMm,
    gapMm: gapMm,
    welds: welds,
  );
}

// ─── Label dla typu komponentu ─────────────────────────────────────────────
String _typeLabel(BuildContext ctx, String type) {
  final names = libraryComponentNames[type];
  return names == null ? type : ctx.tr(pl: names.$1, en: names.$2);
}

// ─── Tagi elementów logicznych ────────────────────────────────────────────
// Both strings are also the type codes the palette buttons send into
// `_addFromType`, and are written there as literals — keep them in step.

/// Tag of the pipe that every segment is built around.
const String kPipeTag = 'PIPE';

/// Tag of a logical (library-less) end of a segment.
const String kOpenEndTag = 'OPEN_END';

/// Tag of an anchor restored from a saved row that has no component-library
/// record behind it — the ISO scan review writes every fitting that way (its
/// take-out comes from the ASME tables, not from the library). Never on the
/// palette: such an anchor can only be kept as it was, or removed.
const String kStoredAnchorTag = 'STORED';

/// Number of welds — and so of root gaps — on a builder segment whose anchors
/// carry [startTag] and [endTag]: one per anchor that is not [kOpenEndTag].
///
/// The ONE place the builder decides this. The CUT in `_recalc`, the gap row
/// of the breakdown and the gap label of the diagram all read it, so the
/// number the saw is set to and the arithmetic shown under it cannot drift
/// apart again (they were three inline copies of `START == OPEN_END ? 1 : 2`,
/// which ignored the END — see [PrefabEngine.weldCountForEnds]).
int builderWeldCount(String startTag, String endTag) =>
    PrefabEngine.weldCountForEnds(
      startIsOpenEnd: startTag == kOpenEndTag,
      endIsOpenEnd: endTag == kOpenEndTag,
    );

/// Whether a picked sequence forms one complete, measurable segment.
///
/// A segment is a single length of pipe between two anchors, so the only
/// complete shape is START → PIPE → END: three entries with the pipe in the
/// middle. Anything shorter has nothing to cut; a pipe anywhere but the
/// middle means two components were picked back to back.
///
/// Pulled out of the widget as a pure function over the tag list because this
/// one rule gates three separate things — whether the ISO field is shown,
/// whether CUT is computed at all, and whether a further palette tap is
/// rejected as "segment already complete" — and it can be tested here without
/// pumping a screen or touching the component-library database.
bool isSegmentSequenceComplete(List<String> tags) =>
    tags.length >= 3 && tags[1] == kPipeTag;

/// Decodes one half of a stored `iso_ref` into a reference point.
///
/// Unknown or legacy codes ('FACE', '') resolve to [fallback] — the default
/// point for that component type — never to an arbitrary enum value.
IsoRefPoint isoRefPointFromCode(String code, {required IsoRefPoint fallback}) {
  if (code == socketAxisRef) return IsoRefPoint.axis;
  for (final p in IsoRefPoint.values) {
    if (p.code == code) return p;
  }
  return fallback;
}

/// Reference point of a saved anchor that has no component-library record,
/// or null when that anchor is an OPEN_END.
///
/// Decided by the stored kind, not by the missing library id: only a
/// `'logical'` anchor is an open end. An `'axial'` / `'nonAxial'` anchor is a
/// real fitting whose take-off was stored in `*_value_mm` (the scan review
/// writes them so) and must come back as one — with its point decoded from
/// the stored code. A code that names no point (legacy, garbage) falls back to
/// the point that subtracts exactly the stored value: nothing for a zero,
/// the centreline take-out for an axial fitting, the body for anything else.
IsoRefPoint? restoredStoredAnchor({
  required String kind,
  required double valueMm,
  required String refCode,
}) {
  if (kind == 'logical') return null;
  final IsoRefPoint fallback;
  if (valueMm == 0) {
    fallback = IsoRefPoint.faceNear;
  } else if (kind == 'axial') {
    fallback = IsoRefPoint.axis;
  } else {
    fallback = IsoRefPoint.faceFar;
  }
  final p = isoRefPointFromCode(refCode, fallback: fallback);
  // OPEN is the code of a logical end; on a fitting it can only be a broken
  // row, and it subtracts nothing — same as the fallback for a zero.
  return p == IsoRefPoint.open ? fallback : p;
}

// ─── Picked ────────────────────────────────────────────────────────────────
class _Picked {
  final String tag;
  final LibraryComponent? component;
  final IsoRefPoint refPoint;

  /// For a [kStoredAnchorTag] anchor only: the saved `*_kind` ('axial' /
  /// 'nonAxial') and `*_value_mm` — what the side took off when it was
  /// saved. With no library record there is nothing to recompute it from.
  final List<(IsoFitting, List<String>)> connections;
  IsoFitting? get symbol => connections.singleOrNull?.$1;
  final bool socketWeld;
  String get savedRef => socketWeld && refPoint == IsoRefPoint.axis
      ? socketAxisRef
      : refPoint.code;
  final String? storedKind;
  final double? storedOffsetMm;

  _Picked({required this.tag, required this.component, required this.refPoint})
      : connections = const [],
        socketWeld = false,
        storedKind = null,
        storedOffsetMm = null;

  _Picked.stored({
    required this.socketWeld,
    required String kind,
    required double offsetMm,
    required this.refPoint,
    required this.connections,
  })  : tag = kStoredAnchorTag,
        component = null,
        storedKind = kind,
        storedOffsetMm = offsetMm;

  bool get isStored  => storedKind != null;
  bool get isLogical => component == null && !isStored;
  bool get isAxial   => component?.isAxial ?? (storedKind == 'axial');

  /// Value for `segments.start_kind` / `end_kind`.
  String get kindCode {
    if (isStored) return storedKind!;
    if (isLogical) return 'logical';
    return isAxial ? 'axial' : 'nonAxial';
  }

  double get offsetMm {
    if (isStored) return storedOffsetMm!;
    if (isLogical) return 0;
    return _calcOffset(component!, refPoint);
  }

  String chipLabel(BuildContext ctx) {
    if (tag == 'OPEN_END') return ctx.tr(pl: 'Koniec otwarty', en: 'Open end');
    if (tag == 'PIPE')     return ctx.tr(pl: 'Rura',     en: 'Pipe');
    if (isStored) {
      final name = IsoFitting.labels[symbol?.tool];
      if (socketWeld) {
        final part = name == null
            ? ctx.tr(pl: 'Kształtka', en: 'Fitting')
            : ctx.tr(pl: name.$2, en: name.$3);
        return '$part SW';
      }
      if (name != null) return ctx.tr(pl: name.$2, en: name.$3);
      return isAxial
          ? ctx.tr(pl: 'Kształtka (skan)', en: 'Fitting (scan)')
          : ctx.tr(pl: 'Element (skan)', en: 'Component (scan)');
    }
    return _typeLabel(ctx, component?.type ?? tag);
  }

  String refLabel(BuildContext ctx) {
    if (isLogical) return '';
    return refPoint.shortLabel(ctx);
  }
}

// ─── SegmentBuilderScreen ──────────────────────────────────────────────────
/// The segment being edited was removed before its changes could be saved.
class SegmentNoLongerExists implements Exception {
  const SegmentNoLongerExists();
}

class SegmentBuilderScreen extends StatefulWidget {
  final String materialGroup;
  final double currentDiameter;
  final double wallThickness;
  final double gapMm;

  /// Segment being corrected, or null when a brand-new one is being built.
  ///
  /// Until this existed a saved segment was read-only: a mistyped ISO value
  /// (3450 for 3540) could only be fixed by deleting the segment and
  /// rebuilding the entire sequence — palette, START, pipe, palette, END,
  /// dimension — in gloves, on a scaffold. When set, the screen opens with
  /// the sequence and the ISO expression already restored and the caller
  /// writes the result back with UPDATE instead of INSERT.
  final Segment? existing;
  final List<Segment> projectSegments;

  /// Piece mark offered for a NEW segment — the one after the project's last
  /// (`SP02-03` → `SP02-04`, see `suggestNextSegmentLabel`). Prefilled, so a
  /// fitter numbering a spool just keeps saving; he can clear or retype it.
  /// Ignored when [existing] is set: a correction keeps the segment's own.
  final String? suggestedLabel;

  /// When provided, persist before closing; a failure keeps the editor intact.
  final Future<void> Function(Map<String, dynamic> result)? onSave;

  const SegmentBuilderScreen({
    super.key,
    required this.materialGroup,
    required this.currentDiameter,
    required this.wallThickness,
    required this.gapMm,
    this.existing,
    this.projectSegments = const [],
    this.suggestedLabel,
    this.onSave,
  });

  @override
  State<SegmentBuilderScreen> createState() => _SegmentBuilderScreenState();
}

class _SegmentBuilderScreenState extends State<SegmentBuilderScreen> {
  final _dao = ComponentLibraryDao();
  static const _uuid = Uuid();

  final List<_Picked> _sequence = [];

  List<String> get _tags => [for (final p in _sequence) p.tag];

  bool get hasStart => _sequence.isNotEmpty;
  bool get hasEnd   => _sequence.length >= 3;
  bool get readyForIso => isSegmentSequenceComplete(_tags);

  _Picked? get _startPicked => hasStart ? _sequence[0] : null;
  _Picked? get _endPicked   => hasEnd   ? _sequence[2] : null;

  bool get _isEditing => widget.existing != null;

  /// Welds on the current START/END pair — valid only while [readyForIso].
  int get _welds => PrefabEngine.rootGapCount(
        startKind: _startPicked!.kindCode,
        endKind: _endPicked!.kindCode,
        startRef: _startPicked!.savedRef,
        endRef: _endPicked!.savedRef,
      );

  final _isoController = TextEditingController();

  /// Piece mark (schema v22 `segments.label`), e.g. `SP02-03`; '' = none.
  /// Edited in a dialog ([_editLabel]) so the ISO dimension stays the only
  /// text field on the screen — the one the keyboard opens for.
  late String _label = widget.existing?.label ??
      (widget.existing == null ? (widget.suggestedLabel ?? '') : '');
  double? _isoMm;
  double? _cutMm;
  String? _error;
  bool _saving = false;
  bool _conflict = false;

  /// Signature of the state the screen opened with: empty for a new segment,
  /// the restored segment for a correction. See [_isDirty].
  String _baseline = '';

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  /// Everything a save would write, flattened into one comparable string.
  /// The offsets are derived from component + reference point, so those two
  /// plus the tag fully describe a pick.
  String _signature() => [
        for (final p in _sequence)
          '${p.tag}/${p.component?.id ?? ''}/${p.refPoint.code}'
              '/${p.storedKind ?? ''}/${p.storedOffsetMm ?? ''}',
        _isoController.text.trim(),
        _label,
      ].join('|');

  /// Piece mark dialog. The suggestion (the number after the previous
  /// segment's) is one tap away even after the fitter cleared the field.
  Future<void> _editLabel() async {
    final result = await showOwnerBoundDialog<String>(
      context: context,
      builder: (_) => _PieceMarkDialog(
        initial: _label,
        suggestion: _isEditing ? null : widget.suggestedLabel,
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _label = result.trim());
  }

  // Dirty when the fitter changed something since the screen opened — an
  // accidental swipe-back on a shop-floor phone would silently wipe it.
  //
  // Compared against a baseline rather than asking "is anything filled in?":
  // in edit mode the answer to that is always yes, so merely opening a
  // segment to read it and backing out would raise a "discard?" dialog and
  // train the fitter to dismiss the one prompt that protects real work.
  bool get _isDirty => !_saving && _signature() != _baseline;

  Future<bool> _confirmDiscard() async {
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_conflict
            ? _tr('Wrócić do listy?', 'Return to the list?')
            : _isEditing
            ? _tr('Porzucić poprawki?', 'Discard changes?')
            : _tr('Porzucić segment?', 'Discard segment?')),
        content: Text(_conflict
            ? _tr('Po wyjściu niezapisany pomiar zniknie.', 'Leaving will discard the unsaved measurement.')
            : _isEditing
            ? _tr(
                'Segment zostanie bez zmian — poprawki nie zostaną zapisane.',
                'The segment stays as it was — your changes will be lost.',
              )
            : _tr(
                'Sekwencja i wpisany wymiar ISO zostaną utracone.',
                'The sequence and entered ISO value will be lost.',
              )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_conflict ? _tr('Zostań', 'Stay') : _tr('Wróć do edycji', 'Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_tr('Porzuć', 'Discard')),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  void initState() {
    super.initState();
    // The prefilled piece mark is part of the signature, so the untouched
    // screen is the baseline — not an empty string.
    _baseline = _signature();
    // Post-frame rather than straight from initState: the restore reports
    // problems through ScaffoldMessenger and localises them with `context.tr`
    // (an InheritedWidget lookup), and neither is legal until the element is
    // mounted in the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreExisting());
  }

  @override
  void dispose() {
    _isoController.dispose();
    super.dispose();
  }

  // ── Odtworzenie zapisanego segmentu (tryb edycji) ──────────────────────
  /// Rebuilds the on-screen sequence and ISO expression from a saved segment.
  ///
  /// Only the two anchors are stored (`start_*` / `end_*`); the pipe between
  /// them is implied by the shape of every segment, so it is re-inserted here.
  /// For an anchor with a library record the offset is deliberately NOT taken
  /// from the stored `*_value_mm` column but recomputed from the library
  /// component and reference point, so that a takeout corrected in the
  /// library since (a 76.2 typed as 762) is picked up by this edit instead of
  /// being frozen into the row forever. An anchor with NO library record (the
  /// scan review writes every fitting that way) has nothing to recompute
  /// from, so its stored kind, value and point are restored as they are.
  Future<void> _restoreExisting() async {
    final seg = widget.existing;
    if (seg == null) return;

    List<(IsoFitting, List<String>)> connections(IsoSide side) => [
      for (final part in seg.fittingsAt(side))
        (part, [
          for (final other in widget.projectSegments)
            if (other.id != seg.id && other.projectId == seg.projectId &&
                other.isoFittings.any((f) => f.index == part.index))
              segmentLabel(other),
        ]),
    ];
    final refs = splitIsoRef(seg.isoRef);
    final start = await _restorePick(
      kind: seg.startKind,
      libraryId: seg.startLibraryId,
      valueMm: seg.startValueMm,
      refCode: refs.start,
      connections: connections(IsoSide.start),
    );
    if (!mounted) return;
    final end = start == null
        ? null
        : await _restorePick(
            kind: seg.endKind,
            libraryId: seg.endLibraryId,
            valueMm: seg.endValueMm,
            refCode: refs.end,
            connections: connections(IsoSide.end),
          );
    if (!mounted) return;

    setState(() {
      if (start != null) {
        _sequence
          ..add(start)
          ..add(_Picked(
              tag: kPipeTag, component: null, refPoint: IsoRefPoint.open));
        if (end != null) _sequence.add(end);
      }
      _isoController.text = seg.isoExpr;
      // Inside the same setState as the restore itself: _isDirty is read
      // during build (PopScope.canPop), so a baseline assigned afterwards
      // would leave the screen looking dirty for one frame and pop a
      // "discard changes?" dialog at a fitter who only pressed back.
      _baseline = _signature();
    });
    _recalc();

    // A component can be missing if it was deleted from the library after the
    // segment was welded, and then the sequence cannot be shown complete.
    // Say so plainly instead of leaving a half-built segment unexplained, and
    // carry the saved ISO expression in the message: rebuilding the sequence
    // clears the ISO field by design, so this is the fitter's only chance to
    // see the dimension without walking back to the drawing.
    if (!isSegmentSequenceComplete(_tags) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(_tr(
          'Komponentu z biblioteki już nie ma — wybierz go ponownie. '
              'Zapisany wymiar ISO: ${seg.isoExpr}',
          'A component is gone from the library — pick it again. '
              'Saved ISO dimension: ${seg.isoExpr}',
        )),
      ));
    }
  }

  Future<_Picked?> _restorePick({
    required String kind,
    required String? libraryId,
    required double valueMm,
    required String refCode,
    required List<(IsoFitting, List<String>)> connections,
  }) async {
    if (libraryId == null) {
      final stored = restoredStoredAnchor(
        kind: kind,
        valueMm: valueMm,
        refCode: refCode,
      );
      if (stored == null) {
        // Only a genuinely logical anchor is an OPEN_END — the one logical
        // anchor a segment can start or finish on (PIPE lives strictly in
        // the middle). This used to be assumed for EVERY row without a
        // library id, which turned each scanned elbow into an open end with
        // offset 0: "Save changes" on an untouched scanned segment then
        // rewrote its CUT to the bare ISO dimension.
        return _Picked(
            tag: kOpenEndTag, component: null, refPoint: IsoRefPoint.open);
      }
      return _Picked.stored(
        socketWeld: kind == 'axial' && refCode == socketAxisRef,
        kind: kind,
        offsetMm: valueMm,
        refPoint: stored,
        connections: connections,
      );
    }
    final comp = await _dao.getById(libraryId);
    if (comp == null) return null;
    return _Picked(
      tag: comp.type,
      component: comp,
      refPoint: restoredRefPoint(comp, refCode, storedValueMm: valueMm),
    );
  }

  // ── Obliczenie CUT ─────────────────────────────────────────────────────
  void _recalc() {
    setState(() {
      _error = null;
      _isoMm = null;
      _cutMm = null;
      if (!readyForIso) return;
      try {
        final iso = parseIsoExpression(_isoController.text);
        if (iso <= 0) {
          _error = _tr('ISO musi być > 0', 'ISO must be > 0');
          return;
        }
        // One formula, in PrefabEngine — including the weld gap, which used
        // to be subtracted here and nowhere else, so the same run measured
        // in the ISO notebook came out `welds × gap` longer.
        final cut = builderCutMm(
          isoMm: iso,
          startRef: _startPicked!.refPoint,
          startOffsetMm: _startPicked!.offsetMm,
          endRef: _endPicked!.refPoint,
          endOffsetMm: _endPicked!.offsetMm,
          gapMm: widget.gapMm,
          welds: _welds,
        );
        _isoMm = iso;
        _cutMm = cut;
        // The engine answers NaN — not a negative number — for anything it
        // refuses to hand to the saw, so the guard tests finiteness rather
        // than the sign.
        if (!cut.isFinite || cut <= 0) {
          // The '≤' had been stored double-encoded (UTF-8 bytes re-read as
          // Latin-1), so the one message meant to STOP an impossible cut
          // rendered as three garbage glyphs on site and was ignored.
          _error = _tr('CUT ≤ 0 — sprawdź wymiary', 'CUT ≤ 0 — check dimensions');
        }
      } catch (e) {
        // Not the raw "FormatException: bad number" — say what to do.
        _error = _isoController.text.trim().isEmpty
            ? _tr('Wpisz wymiar ISO', 'Enter the ISO dimension')
            : _tr('Nieczytelny wymiar — użyj cyfr, przecinka i + − × ( )',
                'Unreadable dimension — use digits, a decimal point and + − × ( )');
      }
    });
  }

  int _revision = 0;
  bool get _needsStart => _sequence.isEmpty || _sequence.first.tag == kPipeTag;
  bool get _needsMiddle => _sequence.length == 2 && !_tags.contains(kPipeTag);

  Future<void> _removePick(int index) async {
    final old = _sequence[index];
    // Losing the pipe AND a side could silently turn the remaining ISO
    // end into a start. Replace one item at a time for restored symbols.
    if (!readyForIso && _sequence.any((p) => p.connections.isNotEmpty)) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(_tr(
            'Najpierw uzupełnij brakujący element.',
            'Replace the missing item first.'))));
      return;
    }
    final shared = old.connections.where((entry) => entry.$2.isNotEmpty);
    if (shared.isNotEmpty) {
      final revision = _revision;
      final confirm = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(_tr('Odłączyć kształtkę?', 'Disconnect fitting?')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (part, peers) in shared) ...[
                Text(part.describe(ctx.language == AppLanguage.en),
                    style: Theme.of(ctx).textTheme.titleSmall),
                Text(peers.join(' · ')),
              ],
              const SizedBox(height: 12),
              Text(_tr(
                'Po zapisie kształtka pozostanie na wymienionych odcinkach. Sprawdź połączenie na ISO przed cięciem.',
                'After saving, the fitting stays on the listed segments. Check the joint on the ISO before cutting.')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false),
                child: Text(_tr('Anuluj', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true),
                child: Text(_tr('Odłącz', 'Disconnect'))),
          ],
        ),
      );
      if (!mounted || confirm != true || revision != _revision || _saving) return;
    }
    final expression = _isoController.text;
    final keepDimension = readyForIso;
    final removedAt = ++_revision;
    setState(() {
      _sequence.removeAt(index);
      // Keep the measured span while replacing one side. Neither the old
      // result nor the save button is valid with an incomplete sequence.
      if (!keepDimension) _isoController.clear();
      _isoMm = null;
      _cutMm = null;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(_tr('Element usunięty.', 'Item removed.')),
      duration: const Duration(seconds: 4),
      action: SnackBarAction(
        label: _tr('COFNIJ', 'UNDO'),
        onPressed: () {
          if (!mounted || _saving || removedAt != _revision) return;
          _revision++;
          _sequence.insert(index, old);
          _isoController.text = expression;
          _recalc();
        },
      ),
    ));
  }

  void _insertPick(_Picked item, int revision) {
    if (!mounted || revision != _revision || _saving || _sequence.length >= 3) return;
    _revision++;
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    final index = item.tag == kPipeTag ? 1 : _needsStart ? 0 : _sequence.length;
    _sequence.insert(index, item);
    _recalc();
  }

  // ── Wybór komponentu ───────────────────────────────────────────────────
  Future<void> _addFromType(String typeOrLogical) async {
    if (readyForIso || _sequence.length >= 3) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Ten segment jest kompletny. Zapisz go i dodaj następny.',
            'This segment is complete. Save it and add the next one.')),
      ));
      return;
    }
    final revision = _revision;
    if (typeOrLogical == kPipeTag) {
      if (_tags.contains(kPipeTag)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_tr('Rura już jest. Wybierz brakujący koniec.',
              'The pipe is in place. Choose the missing end.')),
        ));
        return;
      }
      if (_sequence.isEmpty) {
        _sequence.add(_Picked(tag: kOpenEndTag, component: null, refPoint: IsoRefPoint.open));
      }
      _insertPick(_Picked(tag: kPipeTag, component: null, refPoint: IsoRefPoint.open), revision);
      return;
    }
    if (_needsMiddle || (_sequence.length == 1 && !_needsStart)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Dodaj najpierw rurę między elementami.',
            'Add the pipe between components first.')),
      ));
      return;
    }
    if (typeOrLogical == kOpenEndTag) {
      _insertPick(_Picked(tag: kOpenEndTag, component: null, refPoint: IsoRefPoint.open), revision);
      return;
    }

    // Pobierz z biblioteki
    final list = await _dao.listFor(
      materialGroup: widget.materialGroup,
      currentDiameter: widget.currentDiameter,
      wallThickness: widget.wallThickness,
    );
    if (!mounted) return;

    final filtered = list.where((c) => c.type == typeOrLogical).toList();
    LibraryComponent? comp;

    if (filtered.isEmpty) {
      comp = await _createMissingComponent(typeOrLogical);
    } else if (filtered.length == 1) {
      comp = filtered.first;
    } else {
      comp = await showOwnerBoundBottomSheet<LibraryComponent>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _ComponentPickerSheet(type: typeOrLogical, items: filtered),
      );
    }
    if (!mounted || comp == null) return;

    // A reducer saved by an older version with H = 0: "to the far face"
    // would subtract nothing. Ask for H now and correct the library entry,
    // rather than let a zero pass silently into the cut.
    if (comp.type == 'REDUCER' && !((comp.lengthMm ?? 0) > 0)) {
      comp = await _fixReducerLength(comp);
      if (!mounted || comp == null) return;
    }

    // Wybierz punkt referencyjny ISO
    final isStart = _needsStart;
    final refPoint = await showOwnerBoundBottomSheet<IsoRefPoint>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFFFFFFF),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _RefPointSheet(
        component: comp!,
        isStart: isStart,
      ),
    );
    if (!mounted || refPoint == null) return;

    _insertPick(_Picked(tag: comp.type, component: comp, refPoint: refPoint), revision);
  }

  /// Asks for the missing H of library reducer [comp] and writes it back to
  /// the library. Null when the fitter cancels (nothing is added then).
  Future<LibraryComponent?> _fixReducerLength(LibraryComponent comp) async {
    final other = comp.diameterOutMm == null
        ? null
        : ((comp.diameterMm - widget.currentDiameter).abs() <=
                kLibraryMatchToleranceMm + 1e-9
            ? comp.diameterOutMm
            : comp.diameterMm);
    final spec = await showReducerSpecDialog(
      context,
      currentDiameterMm: widget.currentDiameter,
      atStart: _needsStart,
      knownOtherDiameterMm: other,
      lengthOnly: true,
    );
    if (spec == null || !mounted) return null;
    final fixed = comp.copyWith(
      lengthMm: spec.lengthMm,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _dao.update(fixed);
    return fixed;
  }

  Future<LibraryComponent?> _createMissingComponent(String type) async {
    final now = DateTime.now().millisecondsSinceEpoch;

    if (type == 'REDUCER') {
      // Direction, the other end and the length H. It used to ask for the
      // outlet only and save H = 0: "ISO to the end of the reducer" then
      // subtracted nothing and the pipe came out a whole reducer too long
      // (DN100×DN50: 102 mm). A reducer picked as the START was also saved
      // back to front (inlet = the pipe it sits on, i.e. its small end).
      final spec = await showReducerSpecDialog(
        context,
        currentDiameterMm: widget.currentDiameter,
        atStart: _needsStart,
      );
      if (spec == null || !mounted) return null;
      final (large, small) = spec.libraryEnds(widget.currentDiameter);
      final c = LibraryComponent(
        id: _uuid.v4(), materialGroup: widget.materialGroup, type: 'REDUCER',
        diameterMm: large, wallThicknessMm: widget.wallThickness,
        axisMm: null, lengthMm: spec.lengthMm, measurementMode: 'FACE',
        diameterOutMm: small, createdAt: now, updatedAt: now,
      );
      await _dao.insert(c);
      return c;
    }

    if (type == 'ELB90' || type == 'ELB45' || type == 'TEE') {
      final axis = await _askValue(
        '${_typeLabel(context, type)} – ${_tr('wymiar do osi (mm)', 'axis dimension (mm)')}',
        'np. 76.2',
      );
      if (axis == null) return null;
      final c = LibraryComponent(
        id: _uuid.v4(), materialGroup: widget.materialGroup, type: type,
        diameterMm: widget.currentDiameter, wallThicknessMm: widget.wallThickness,
        axisMm: axis, lengthMm: null, measurementMode: null,
        diameterOutMm: null, createdAt: now, updatedAt: now,
      );
      await _dao.insert(c);
      return c;
    }

    // Non-axial: długość całkowita
    final len = await _askValue(
      '${_typeLabel(context, type)} – ${_tr('długość całkowita (mm)', 'total length (mm)')}',
      'np. 150',
    );
    if (len == null) return null;
    final c = LibraryComponent(
      id: _uuid.v4(), materialGroup: widget.materialGroup, type: type,
      diameterMm: widget.currentDiameter, wallThicknessMm: widget.wallThickness,
      axisMm: null, lengthMm: len, measurementMode: 'FACE',
      diameterOutMm: null, createdAt: now, updatedAt: now,
    );
    await _dao.insert(c);
    return c;
  }

  Future<double?> _askValue(String title, String hint) async {
    final c = TextEditingController();
    String? error;
    return showOwnerBoundDialog<double?>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          // Takeouts are decimal millimetres — the hints passed in literally
          // read "np. 76.2" / "np. 48.3" — but the plain number keypad on iOS
          // has NO decimal and NO comma key. The fitter could only enter 762,
          // losing 686 mm into the component library and into every cut
          // computed from it afterwards. The shared keyboard/filter keeps both
          // separators and parseDecimal reads ',' as '.'.
          keyboardType: numberKeyboard(),
          inputFormatters: numberInputFormatters(),
          autofocus: true,
          decoration: InputDecoration(hintText: hint, errorText: error),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: Text(_tr('Anuluj', 'Cancel')),
          ),
          ElevatedButton(
            onPressed: () {
              final v = parseDecimal(c.text);
              if (v == null || !v.isFinite || v <= 0) {
                // It used to close as if cancelled: nothing added and no
                // word why.
                setDialogState(() => error =
                    _tr('Podaj liczbę większą od 0', 'Enter a number above 0'));
                return;
              }
              Navigator.pop(context, v);
            },
            child: Text(_tr('OK', 'OK')),
          ),
        ],
      ),
      ),
    );
  }

  Future<void> _save() async {
    if (_saving || _conflict) return;
    final result = <String, dynamic>{
      'startKind': _startPicked!.kindCode, 'endKind': _endPicked!.kindCode,
      'startValue': _startPicked!.offsetMm, 'endValue': _endPicked!.offsetMm,
      'isoRef': '${_startPicked!.savedRef}|${_endPicked!.savedRef}',
      'isoExpr': _isoController.text.trim(), 'isoMm': _isoMm, 'cutMm': _cutMm,
      'startLibraryId': _startPicked!.component?.id,
      'endLibraryId': _endPicked!.component?.id,
      'label': _label.isEmpty ? null : _label,
    };
    setState(() => _saving = true);
    try {
      await widget.onSave?.call(result);
    } catch (error) {
      debugPrint('SegmentBuilder.save failed (${error.runtimeType})');
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (error is SegmentEditConflict) {
          _conflict = true;
          return;
        }
        _error = error is SegmentNoLongerExists
            ? _tr('Ten odcinek już nie istnieje. Twoje pomiary pozostają tutaj; zanotuj je przed wyjściem.',
                'This segment no longer exists. Your measurements are still here; note them before leaving.')
            : _tr('Nie udało się zapisać odcinka. Twoje pomiary pozostają tutaj. Spróbuj ponownie.',
                'Could not save the segment. Your measurements are still here. Try again.');
      });
      return;
    }
    if (!mounted) return;
    Haptic.saved();
    Navigator.pop(context, result);
  }

  // ── BUILD ──────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final canSave = !_saving && (_cutMm?.isFinite ?? false) && _cutMm! > 0;

    return PopScope(
      canPop: !_saving && !_isDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _saving) return;
        final nav = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (discard && mounted) nav.pop();
      },
      child: Scaffold(
      appBar: workshopAppBar(context, feedbackId: 'cut_list',
        // In edit mode name the segment being corrected: the fitter arrives
        // here from a list of numbered segments and must be able to see he
        // opened the right one before he changes a dimension.
        title: Text(_isEditing
            ? _tr('Popraw segment ${widget.existing!.seqNo}',
                'Edit segment ${widget.existing!.seqNo}')
            : _tr('Nowy segment', 'New segment')),
        actions: [HelpButton(help: kHelpSegmentBuilder)],
      ),
      body: _conflict
          ? WorkspaceBody(maxWidth: 560, child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(_tr(
                      'Dane odcinka zmieniły się. Nie zapisano zmian.',
                      'Segment data changed. Changes were not saved.'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Theme.of(context).colorScheme.error)),
                ),
                const SizedBox(height: 12),
                Text(_tr('Zanotuj swój pomiar i otwórz odcinek ponownie.',
                    'Note your measurement and reopen the segment.')),
                const SizedBox(height: 12),
                SelectableText('ISO · ${decimalDisplayText(_isoMm!)} mm',
                    style: Theme.of(context).textTheme.titleMedium),
                if (parseDecimal(_isoController.text) != _isoMm)
                  SelectableText(_isoController.text.trim()),
                if (_label.isNotEmpty) SelectableText(_label),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(_tr('Wróć do listy', 'Back to list')),
                ),
              ],
            ))
          : WorkspaceBody(maxWidth: 900, child: AbsorbPointer(absorbing: _saving, child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(12, 12, 12, 24 + MediaQuery.viewPaddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Info o trasie
            Card(
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.info_outline, size: 18),
                subtitle: (_startPicked?.socketWeld == true || _endPicked?.socketWeld == true)
                    ? Text(_tr(
                        'Luz w gnieździe SW jest już w odjęciu od osi. Nie odejmujemy tu szczeliny projektu.',
                        'The SW offset already includes socket clearance. No extra project gap applies at that end.'))
                    : null,
                title: Text('Ø${decimalDisplayText(widget.currentDiameter)}  ·  t ${decimalDisplayText(widget.wallThickness)} mm  ·  ${_tr('szczelina', 'gap')} ${decimalDisplayText(widget.gapMm)} mm'),
              ),
            ),
            const SizedBox(height: 10),

            // Sekwencja
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _tr('Sekwencja komponentów', 'Component sequence'),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      readyForIso
                          ? _tr('Usuń jeden element, aby go wymienić.', 'Remove an item to replace it.')
                          : _needsMiddle || (_sequence.length == 1 && !_needsStart)
                              ? _tr('Dodaj rurę między końcami.', 'Insert the pipe between the ends.')
                              : _sequence.isEmpty
                                  ? _tr('Wybierz początek, rurę i koniec.', 'Choose the start, pipe and end.')
                                  : _needsStart
                                      ? _tr('Wybierz nowy początek rury.', 'Choose a new pipe start.')
                                      : _tr('Wybierz koniec rury.', 'Choose the pipe end.'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    if (_sequence.isNotEmpty) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (int i = 0; i < _sequence.length; i++)
                            _SequenceChip(
                              picked: _sequence[i],
                              onRemove: () => _removePick(i),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],

                    _ComponentPalette(onTapType: _addFromType),
                  ],
                ),
              ),
            ),

            // Wizualizacja + ISO input
            if (readyForIso) ...[
              const SizedBox(height: 10),
              _IsoVisualization(
                startPicked: _startPicked!,
                endPicked: _endPicked!,
                gapMm: widget.gapMm,
                welds: _welds,
              ),
              const SizedBox(height: 10),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _tr('Wymiar ISO z rysunku', 'ISO dimension from drawing'),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _tr(
                          'Wyrażenia są dozwolone, np. 3000+525-80',
                          'Expressions allowed, e.g. 3000+525-80',
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        enabled: !_saving,
                        controller: _isoController,
                        // Decimal pad (with the comma) for the numbers; the
                        // operators come from the key bar right below. The
                        // full QWERTY this field used to open made a gloved
                        // fitter hunt for digits on the letters page.
                        keyboardType: numberKeyboard(),
                        inputFormatters: isoExpressionInputFormatters(),
                        decoration: InputDecoration(
                          labelText: _tr('ISO (mm)', 'ISO (mm)'),
                          hintText: _tr(
                              'np. 3000+525-80, 5×200, (1500+200)×2',
                              'e.g. 3000+525-80, 5×200, (1500+200)×2'),
                          // Live evaluation shown right inside the field so a
                          // fitter does not need to look down at the breakdown.
                          suffixText: _isoMm != null
                              ? '= ${_isoMm!.toStringAsFixed(1)} mm'
                              : 'mm',
                          suffixStyle: _isoMm != null
                              ? TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w700)
                              : null,
                        ),
                        onChanged: (_) => _recalc(),
                      ),
                      const SizedBox(height: 8),
                      // + − × ( ) " ⌫ — big keys, inserted at the cursor.
                      IsoExpressionKeyBar(
                        controller: _isoController,
                        onChanged: (_) => _recalc(),
                      ),
                      if (_isoMm != null) ...[
                        const SizedBox(height: 12),
                        // Rozbicie obliczeń
                        _CalcBreakdown(
                          isoMm: _isoMm!,
                          startOffset: _startPicked!.offsetMm,
                          endOffset: _endPicked!.offsetMm,
                          startRefLabel: _startPicked!.refLabel(context),
                          endRefLabel: _endPicked!.refLabel(context),
                          gapMm: widget.gapMm,
                          welds: _welds,
                          cutMm: _cutMm,
                        ),
                      ],
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            _error!,
                            style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 13),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: 16),
            // Piece mark from the drawing — what QC and the foreman find the
            // piece by. Optional; printed next to S01 on the cut list.
            Card(
              child: ListTile(
                key: const ValueKey('segment-label'),
                leading: const Icon(Icons.sell_outlined),
                title: Text(
                  _tr('Oznaczenie odcinka', 'Piece mark (spool/no.)'),
                  style: const TextStyle(fontSize: 13),
                ),
                subtitle: Text(
                  _label.isEmpty
                      ? _tr('brak — dotknij, aby dodać (np. SP02-03)',
                          'none — tap to add (e.g. SP02-03)')
                      : !_isEditing && _label == widget.suggestedLabel
                          ? '$_label  (${_tr('kolejny numer', 'next number')})'
                          : _label,
                  style: TextStyle(
                    fontSize: _label.isEmpty ? 12 : 15,
                    fontWeight:
                        _label.isEmpty ? FontWeight.normal : FontWeight.w700,
                  ),
                ),
                trailing: const Icon(Icons.edit_outlined, size: 18),
                onTap: _editLabel,
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: canSave
                  ? _save
                  : null,
              icon: const Icon(Icons.check),
              label: Text(_saving ? _tr('Zapisywanie…', 'Saving…') : _isEditing
                  ? _tr('Zapisz zmiany', 'Save changes')
                  : _tr('Zapisz segment', 'Save segment')),
            ),
          ],
        ),
      ),
      )),
      ),
    );
  }
}

// ─── Chip w sekwencji ─────────────────────────────────────────────────────
class _SequenceChip extends StatelessWidget {
  final _Picked picked;
  final VoidCallback onRemove;
  const _SequenceChip({required this.picked, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = picked.chipLabel(context);
    final refLbl = picked.refLabel(context);

    return Container(
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (picked.component != null)
            ComponentIcon(type: picked.component!.type, size: 16)
          else if (picked.isStored)
            Icon(Icons.document_scanner_outlined,
                size: 16, color: colors.onSecondaryContainer)
          else
            Icon(Icons.open_in_new, size: 16, color: colors.onSecondaryContainer),
          const SizedBox(width: 6),
          Flexible(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: colors.onSecondaryContainer)),
              for (final (_, peers) in picked.connections)
                if (peers.isNotEmpty)
                  Text(context.tr(pl: 'Łączy z ${peers.join(' · ')}', en: 'Connects to ${peers.join(' · ')}'),
                      style: TextStyle(fontSize: 12, color: colors.onSecondaryContainer)),
              if (refLbl.isNotEmpty)
                Text(refLbl,
                    style: TextStyle(fontSize: 12, color: colors.onSecondaryContainer)),
            ],
          )),
          const SizedBox(width: 6),
          // 48 dp target (it was a 14 px icon under a bare GestureDetector —
          // hard to hit in gloves, and a miss hit the chip next to it).
          IconButton(
            tooltip: context.tr(pl: 'Usuń element', en: 'Remove item'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            padding: EdgeInsets.zero,
            onPressed: onRemove,
            icon: Icon(Icons.close, size: 22, color: colors.onSecondaryContainer),
          ),
        ],
      ),
    );
  }
}

// ─── Wizualizacja schematu ISO ────────────────────────────────────────────
class _IsoVisualization extends StatelessWidget {
  final _Picked startPicked;
  final _Picked endPicked;
  final double gapMm;

  /// From [builderWeldCount] — the same number the CUT was computed with.
  final int welds;
  const _IsoVisualization({
    required this.startPicked,
    required this.endPicked,
    required this.gapMm,
    required this.welds,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget side(_Picked picked, bool start) {
      final ref = picked.refLabel(context);
      final mm = decimalDisplayText(picked.offsetMm);
      final title = start
          ? context.tr(pl: 'Początek', en: 'Start')
          : context.tr(pl: 'Koniec', en: 'End');
      return Padding(
        key: Key(start ? 'iso-pick-start' : 'iso-pick-end'),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: colors.primary)),
          Text(picked.chipLabel(context), style: Theme.of(context).textTheme.titleSmall),
          for (final (part, peers) in picked.connections) ...[
            Text([
              if (picked.connections.length > 1)
                context.tr(pl: IsoFitting.labels[part.tool]!.$2, en: IsoFitting.labels[part.tool]!.$3),
              part.dn == null ? context.tr(pl: 'Sprawdź DN', en: 'Check DN') : 'DN${part.dn}',
              if (part.dnOut != null) '× DN${part.dnOut}',
            ].join(' ')),
            if (peers.isNotEmpty)
              Text(context.tr(pl: 'Łączy z ${peers.join(' · ')}', en: 'Connects to ${peers.join(' · ')}'),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.primary)),
          ],
          Text([if (ref.isNotEmpty) ref, picked.offsetMm > 0 ? '− $mm mm' : '0 mm'].join(' · '),
              style: Theme.of(context).textTheme.bodyMedium),
        ]),
      );
    }
    final pipe = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: colors.secondaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Text(context.tr(pl: 'RURA', en: 'PIPE'),
          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: colors.onSecondaryContainer)),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.tr(pl: 'Schemat pomiaru ISO', en: 'ISO measurement diagram'),
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, box) {
            if (box.maxWidth < MediaQuery.textScalerOf(context).scale(440)) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                side(startPicked, true),
                Row(children: [const Expanded(child: Divider()), pipe, const Expanded(child: Divider())]),
                side(endPicked, false),
              ]);
            }
            return Row(children: [
              Expanded(child: side(startPicked, true)),
              const SizedBox(width: 10), pipe, const SizedBox(width: 16),
              Expanded(child: side(endPicked, false)),
            ]);
          }),
          if (gapMm > 0 && welds > 0)
            Text(context.tr(
              pl: 'Szczelina · $welds × ${decimalDisplayText(gapMm)} mm',
              en: 'Root gap · $welds × ${decimalDisplayText(gapMm)} mm',
            ), style: Theme.of(context).textTheme.bodyMedium),
        ]),
      ),
    );
  }
}

// ─── Rozbicie obliczeń CUT ────────────────────────────────────────────────
class _CalcBreakdown extends StatelessWidget {
  final double isoMm;
  final double startOffset;
  final double endOffset;
  final String startRefLabel;
  final String endRefLabel;
  final double gapMm;
  final int welds;
  final double? cutMm;

  const _CalcBreakdown({
    required this.isoMm,
    required this.startOffset,
    required this.endOffset,
    required this.startRefLabel,
    required this.endRefLabel,
    required this.gapMm,
    required this.welds,
    required this.cutMm,
  });

  @override
  Widget build(BuildContext context) {
    final gapTotal = gapMm * welds;
    final colors = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Row(label: 'ISO', value: '${isoMm.toStringAsFixed(1)} mm'),
          if (startOffset > 0)
            _Row(
              label: context.tr(pl: 'Początek ($startRefLabel)', en: '− start offset ($startRefLabel)'),
              value: '− ${startOffset.toStringAsFixed(1)} mm',
              dimmed: true,
            ),
          if (endOffset > 0)
            _Row(
              label: context.tr(pl: 'Koniec ($endRefLabel)', en: '− end offset ($endRefLabel)'),
              value: '− ${endOffset.toStringAsFixed(1)} mm',
              dimmed: true,
            ),
          if (gapTotal > 0)
            _Row(
              label: context.tr(
                  pl: 'Szczelina ($welds × ${decimalDisplayText(gapMm)} mm)',
                  en: '− gap ($welds × ${decimalDisplayText(gapMm)} mm)'),
              value: '− ${decimalDisplayText(gapTotal)} mm',
              dimmed: true,
            ),
          Divider(height: 14, color: colors.outlineVariant),
          if (cutMm != null)
            Center(
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(
                // The engine reports "not a cuttable length" as NaN, and
                // 'CUT = NaN mm' is a number-shaped thing a tired fitter can
                // mistake for one. A dash says plainly there is nothing to
                // cut; the red stop message below the breakdown says why.
                cutMm!.isFinite
                    ? 'CUT = ${cutMm!.toStringAsFixed(1)} mm'
                    : 'CUT = —',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: (cutMm!.isFinite && cutMm! > 0)
                      ? colors.primary
                      : colors.error,
                  letterSpacing: -0.5,
                ),
              )),
            ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final String label;
  final String value;
  final bool dimmed;
  const _Row({required this.label, required this.value, this.dimmed = false});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = dimmed ? colors.onSurfaceVariant : colors.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: color))),
          Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }
}

// ─── Bottom sheet: wybór punktu referencyjnego ────────────────────────────
class _RefPointSheet extends StatelessWidget {
  final LibraryComponent component;
  final bool isStart;
  const _RefPointSheet({required this.component, required this.isStart});

  @override
  Widget build(BuildContext context) {
    final available  = _availableRefPoints(component);
    final defaultRef = _defaultRefPoint(component);
    final compLen    = component.isAxial ? component.axisMm : component.lengthMm;

    final titleKey = isStart
        ? context.tr(pl: 'Gdzie ZACZYNA się wymiar ISO?', en: 'Where does the ISO START?')
        : context.tr(pl: 'Gdzie KOŃCZY się wymiar ISO?',  en: 'Where does the ISO END?');

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 20, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Komponent
            Row(
              children: [
                ComponentIcon(type: component.type, size: 22),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _typeLabel(context, component.type),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF203039)),
                    ),
                    Text(
                      'Ø${decimalDisplayText(component.diameterMm)}  t${decimalDisplayText(component.wallThicknessMm)}'
                      '${compLen != null ? "  L=${compLen.toStringAsFixed(1)} mm" : ""}',
                      style: const TextStyle(fontSize: 12, color: Color(0xFF41594F)),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Pytanie
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF09695E).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF09695E).withValues(alpha: 0.3)),
              ),
              child: Text(
                titleKey,
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF09695E)),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 14),

            // Diagram
            _RefDiagram(component: component, available: available, defaultRef: defaultRef),
            const SizedBox(height: 14),

            // Przyciski
            ...available.map((ref) {
              final offset    = _calcOffset(component, ref);
              final isDefault = ref == defaultRef;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _RefOption(
                  ref: ref,
                  offset: offset,
                  component: component,
                  compLen: compLen,
                  isDefault: isDefault,
                  onTap: () => Navigator.pop(context, ref),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _RefOption extends StatelessWidget {
  final IsoRefPoint ref;
  final double offset;
  final LibraryComponent component;
  final double? compLen;
  final bool isDefault;
  final VoidCallback onTap;

  const _RefOption({
    required this.ref, required this.offset, required this.component,
    required this.compLen, required this.isDefault, required this.onTap,
  });

  String _desc(BuildContext ctx) {
    // A flange's two faces are not interchangeable the way a valve's are: the
    // pipe side is the end of the hub, the far side is the sealing face the
    // drawing is dimensioned to. Say which is which in the fitter's words.
    if (component.type == 'FLANGE') {
      switch (ref) {
        case IsoRefPoint.faceNear:
          return ctx.tr(
            pl: 'Do końca szyjki (spoina z rurą) → offset = 0 mm. '
                'Rzadko na izometrii.',
            en: 'To the end of the hub (the weld to the pipe) → offset = 0 mm. '
                'Rare on isometrics.',
          );
        case IsoRefPoint.faceFar:
          return ctx.tr(
            pl: 'Do czoła uszczelnienia (przylgi) — standard izometrii; '
                'odejmuje całą długość kołnierza (${offset.toStringAsFixed(1)} mm)',
            en: 'To the sealing (gasket) face — the isometric standard; '
                'subtracts the whole flange length (${offset.toStringAsFixed(1)} mm)',
          );
        default:
          break;
      }
    }
    switch (ref) {
      case IsoRefPoint.faceNear:
        return ctx.tr(
          pl: 'Wymiar ISO od/do czoła komponentu przy rurze → offset = 0 mm',
          en: 'ISO from/to the component face at the pipe → offset = 0 mm',
        );
      case IsoRefPoint.axis:
        return ctx.tr(
          pl: 'Standard ISO dla kolan/trójników — od/do osi → offset = ${offset.toStringAsFixed(1)} mm',
          en: 'Standard ISO for elbows/tees — from/to axis → offset = ${offset.toStringAsFixed(1)} mm',
        );
      case IsoRefPoint.center:
        return ctx.tr(
          pl: 'Do środka komponentu (L/2 = ${offset.toStringAsFixed(1)} mm) → offset = ${offset.toStringAsFixed(1)} mm',
          en: 'To the component center (L/2 = ${offset.toStringAsFixed(1)} mm) → offset = ${offset.toStringAsFixed(1)} mm',
        );
      case IsoRefPoint.faceFar:
        return ctx.tr(
          pl: 'Wymiar ISO do dalekiego czoła — odejmuje całą długość (${offset.toStringAsFixed(1)} mm)',
          en: 'ISO to the far face — subtracts full length (${offset.toStringAsFixed(1)} mm)',
        );
      case IsoRefPoint.open:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    // InkWell, not a bare GestureDetector: the ripple confirms the hit in
    // gloves.
    return Material(
      color: Colors.transparent,
      child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isDefault
              ? const Color(0xFF09695E).withValues(alpha: 0.07)
              : const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDefault
                ? const Color(0xFF09695E).withValues(alpha: 0.5)
                : const Color(0xFFD8E3DD),
            width: isDefault ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 10, height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isDefault ? const Color(0xFF09695E) : kTextMut,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        ref.label(context),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: isDefault ? const Color(0xFF09695E) : const Color(0xFF203039),
                        ),
                      ),
                      if (isDefault) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: const Color(0xFF09695E).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(context.tr(pl: 'domyślny', en: 'default'),
                              style: const TextStyle(fontSize: 12, color: Color(0xFF09695E))),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(_desc(context),
                      style: const TextStyle(fontSize: 12, color: Color(0xFF41594F))),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

// ─── Diagram komponentu z zaznaczonymi punktami ref ───────────────────────
class _RefDiagram extends StatelessWidget {
  final LibraryComponent component;
  final List<IsoRefPoint> available;
  final IsoRefPoint defaultRef;

  const _RefDiagram({
    required this.component, required this.available, required this.defaultRef});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 72,
      decoration: BoxDecoration(
        color: const Color(0xFFFFFFFF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFD8E3DD)),
      ),
      child: Stack(
        children: [
          // Kształt komponentu
          Positioned(
            left: 36, right: 36, top: 10, bottom: 10,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFFEDF3EF),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: const Color(0xFFD8E3DD)),
              ),
              child: Center(child: ComponentIcon(type: component.type, size: 22)),
            ),
          ),
          // Lewa: FACE_NEAR
          if (available.contains(IsoRefPoint.faceNear))
            Positioned(
              left: 6, top: 0, bottom: 0,
              child: _DiagramDot(
                label: context.tr(pl: 'czoło\nbliskie', en: 'near\nface'),
                isDefault: defaultRef == IsoRefPoint.faceNear,
              ),
            ),
          // Środek: AXIS lub CENTER
          if (available.contains(IsoRefPoint.axis) || available.contains(IsoRefPoint.center))
            Positioned(
              left: 0, right: 0, top: 0, bottom: 0,
              child: Center(
                child: _DiagramDot(
                  label: component.isAxial
                      ? context.tr(pl: 'oś', en: 'axis')
                      : context.tr(pl: 'środek', en: 'center'),
                  isDefault: defaultRef == IsoRefPoint.axis || defaultRef == IsoRefPoint.center,
                ),
              ),
            ),
          // Prawa: FACE_FAR
          if (available.contains(IsoRefPoint.faceFar))
            Positioned(
              right: 6, top: 0, bottom: 0,
              child: _DiagramDot(
                label: context.tr(pl: 'czoło\ndalekie', en: 'far\nface'),
                isDefault: defaultRef == IsoRefPoint.faceFar,
              ),
            ),
        ],
      ),
    );
  }
}

class _DiagramDot extends StatelessWidget {
  final String label;
  final bool isDefault;
  const _DiagramDot({required this.label, required this.isDefault});

  @override
  Widget build(BuildContext context) {
    final color = isDefault ? const Color(0xFF09695E) : const Color(0xFF316781);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 10, height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle, color: color,
            boxShadow: isDefault ? [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 6)] : null,
          ),
        ),
        const SizedBox(height: 2),
        Text(label,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: color, height: 1.1)),
      ],
    );
  }
}

// ─── Paleta komponentów ───────────────────────────────────────────────────
class _ComponentPalette extends StatelessWidget {
  final void Function(String) onTapType;
  const _ComponentPalette({required this.onTapType});

  Widget _btn(BuildContext ctx, String type, String label, bool axial) {
    final colors = Theme.of(ctx).colorScheme;
    return InkWell(
      onTap: () => onTapType(type),
      borderRadius: BorderRadius.circular(18),
      child: Container(
        // ≥ 48 dp tall: the buttons were ~34 dp, below the glove target.
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: axial ? colors.surfaceContainerHigh : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: colors.outlineVariant,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (type == 'OPEN_END')
              Icon(Icons.open_in_new, size: 18, color: colors.onSurface)
            else
              ComponentIcon(type: type, size: 18),
            const SizedBox(width: 6),
            Flexible(child: Text(label, style: TextStyle(fontSize: 14, color: colors.onSurface))),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(spacing: 8, runSpacing: 8, children: [
      _btn(context, 'ELB90',    context.tr(pl: 'Kolano 90', en: 'Elbow 90'), true),
      _btn(context, 'ELB45',    context.tr(pl: 'Kolano 45', en: 'Elbow 45'), true),
      _btn(context, 'TEE',      context.tr(pl: 'Trójnik',   en: 'Tee'),      true),
      _btn(context, 'PIPE',     context.tr(pl: 'Rura',      en: 'Pipe'),     true),
      _btn(context, 'REDUCER',  context.tr(pl: 'Redukcja',  en: 'Reducer'),  false),
      _btn(context, 'FLANGE',   context.tr(pl: 'Kołnierz',  en: 'Flange'),   false),
      _btn(context, 'VALVE',    context.tr(pl: 'Zawór',     en: 'Valve'),    false),
      _btn(context, 'OTHER',    context.tr(pl: 'Inne',      en: 'Other'),    false),
      _btn(context, 'OPEN_END', context.tr(pl: 'Koniec otwarty', en: 'Open end'),                                  false),
    ]);
  }
}

// ─── Picker komponentu z biblioteki ──────────────────────────────────────
class _ComponentPickerSheet extends StatelessWidget {
  final String type;
  final List<LibraryComponent> items;
  const _ComponentPickerSheet({required this.type, required this.items});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        builder: (ctx, scroll) => Material(
          child: ListView(
            controller: scroll,
            padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
            children: [
              Text(
                '${context.tr(pl: 'Wybierz', en: 'Select')}: ${_typeLabel(context, type)}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              ...items.map((c) => ListTile(
                    leading: ComponentIcon(type: c.type),
                    title: Text(c.displayLabel()),
                    onTap: () => Navigator.pop(context, c),
                  )),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Oznaczenie sztuki (spool/nr) ──────────────────────────────────────────
/// Edits the piece mark of a segment. Pops the typed text (possibly empty =
/// no mark), or null on cancel. A widget of its own so the controller lives
/// exactly as long as the dialog, exit animation included.
class _PieceMarkDialog extends StatefulWidget {
  final String initial;

  /// Next number after the previous segment's mark, offered as a chip.
  final String? suggestion;

  const _PieceMarkDialog({required this.initial, required this.suggestion});

  @override
  State<_PieceMarkDialog> createState() => _PieceMarkDialogState();
}

class _PieceMarkDialogState extends State<_PieceMarkDialog> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = widget.suggestion;
    return AlertDialog(
      title: Text(context.tr(
          pl: 'Oznaczenie (spool/nr)', en: 'Piece mark (spool/no.)')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const ValueKey('segment-label-field'),
            controller: _c,
            autofocus: true,
            maxLength: 40,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
            ],
            onSubmitted: (_) => Navigator.pop(context, _c.text),
            decoration: InputDecoration(
              counterText: '',
              hintText: context.tr(pl: 'np. SP02-03', en: 'e.g. SP02-03'),
              helperText: context.tr(
                pl: 'Numer z rysunku — trafi na listę cięć obok S01.',
                en: 'Number from the drawing — printed next to S01.',
              ),
            ),
          ),
          if (suggestion != null) ...[
            const SizedBox(height: 8),
            ActionChip(
              avatar: const Icon(Icons.skip_next, size: 18),
              label: Text(context.tr(
                  pl: 'Kolejny: $suggestion', en: 'Next: $suggestion')),
              onPressed: () => setState(() => _c.text = suggestion),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, _c.text),
          child: const Text('OK'),
        ),
      ],
    );
  }
}
