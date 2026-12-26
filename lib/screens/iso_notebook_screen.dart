
import '../services/account_service.dart';
import 'iso_site_photo.dart';
import '../database/local_record_owner.dart';
import '../database/project_dao.dart';
import '../services/iso_cut_progress.dart';
import '../widgets/work_tab_scope.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show PictureRecorder, ImageByteFormat, ClipOp;
import '../theme/app_theme.dart' show kWorkshopFontFamily, kGold;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/account_session_popup.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/elbow_takeouts.dart';
import '../database/iso_drawing_dao.dart';
import '../database/iso_scan_dao.dart' show IsoScanDao;
import 'iso_scan_length_picker.dart';
import '../i18n/app_language.dart';
import '../services/iso_parser.dart';
import '../services/iso_pdf_export.dart';
import '../services/takeout_catalog.dart';
import '../utils/haptic.dart';
import '../widgets/help_button.dart';
import '../widgets/field_pair.dart';
import '../models/prefab/dim_ref.dart';
import '../services/prefab_engine.dart' as prefab;
import '../services/prefab_engine.dart' show SideStop;
import '../models/prefab/end_connection.dart';
import '../services/component_classification.dart';
import '../widgets/iso_expression_keys.dart';
import '../widgets/number_field.dart';
import '../domain/iso_notebook/sketch_cut.dart';
import '../domain/iso_notebook/iso_length_text.dart';
import '../domain/iso_notebook/spatial_route.dart' show isoSpatialGridTurnDegrees, IsoSpatialVector, IsoSpatialElbow, IsoSpatialTee;
import '../domain/iso_notebook/sketch_to_project.dart';
import '../services/iso_sketch_project_writer.dart';
import 'fitter_screen.dart';
import 'fitter_route_handover.dart';
import 'iso_notebook_project_dialogs.dart';
import 'iso_notebook_name_dialog.dart';
import '../domain/iso_notebook/sketch_settings.dart';
import '../domain/iso_notebook/sketch_summary.dart';
import '../domain/iso3d/notebook_pipe_scene.dart';
import '../domain/iso3d/pipe_scene.dart' show PipeScene, PipeSceneVec, PipeSceneFrame, PipeSceneFittingKind, SceneConnection, directionLabelOf;
import '../domain/iso3d/iso_north_mapping.dart' show IsoNorthMapping;
import '../services/scan_to_project.dart' show PlannedSegment;
import 'iso3d_preview_screen.dart';

// The shared deduct-label table moved to the domain layer with the CUT rule;
// re-exported so existing callers keep importing it from here.
export '../domain/iso_notebook/sketch_cut.dart' show isoManualDeductAliases;

// Autosave: the drawing <-> JSON codec and the "saved sketches" sheet live
// next door because they need the private model classes below.
part 'iso_notebook_saved_sketches.dart';
part 'iso_notebook_sketch_codec.dart';
part 'iso_notebook_scan_import.dart';
// Native drawing, animation and undo for the sketch editor.
part 'iso_notebook_controller.dart';
part 'iso_notebook_pipe_locator.dart';

/// Native fitting sizes accepted by the editor and drawing controller.
const List<int> kIsoNotebookDnChoices = [
  15, 20, 25, 32, 40, 50, 65, 80, 100, 150, 200, 250, 300,
];

// ═══════════════════════════════════════════════════════════════════════════
// ISO NOTEBOOK — full piping isometric sketch pad with a built-in cut
// calculator. A fitter draws the run, types the ISO (face-to-face) dimension
// for each segment, lists the take-outs of the components on its ends
// (elbow centre-to-face, flange thickness, valve width…), and the app gives
// back the length of pipe to actually saw:
//
//   CUT = ISO − Σ (component take-outs)
// ═══════════════════════════════════════════════════════════════════════════

enum _Tool {
  // Lines
  pipe, thin, dashed,
  // Fittings & components — drawn on grid points, rotatable
  elbow90, elbow45, tee, olet, reducer, flange, blindFlange, cap,
  gateValve, ballValve, checkValve, globeValve, butterflyValve,
  weld, fieldWeld, support, instrument, spoolBreak,
  // Annotations
  northArrow, flowArrow, text,
}

extension _ToolX on _Tool {
  bool get isLine => index <= _Tool.dashed.index;
  bool get isText => this == _Tool.text;
  bool get isComp => !isLine && !isText;
  bool get isWeld => this == _Tool.weld || this == _Tool.fieldWeld;
}

abstract class _Item {}

/// Undo is chronological across geometry and editable sheet metadata.
class _SketchUndo {
  _SketchUndo(Iterable<_Item> items, this.name, this.gapMm)
      : items = List<_Item>.from(items);
  final List<_Item> items;
  final String name;
  final double gapMm;
}

/// One component whose take-out is subtracted from the ISO dimension to
/// arrive at the cut length.
class _Deduct implements SketchDeduct {
  @override
  final String name;   // human label, e.g. "Elbow 90°", "Flange"
  @override
  final String value;  // expression in mm
  const _Deduct(this.name, this.value);
}

/// Full cut calculation for a pipe segment: ISO − Σ deducts.
/// When [deducts] is empty the segment carries a plain dimension; when it is
/// non-empty the on-drawing label shows the resolved CUT in an accent colour.
class _CutCalc implements SketchDimension {
  @override
  final String iso;
  @override
  final List<_Deduct> deducts;

  /// How the on-drawing ISO dimension was measured. Consumed by
  /// [_IsoState._resolvedCut] via [prefab.PrefabEngine].
  @override
  final DimRef ref;

  /// Where the dimension stops at the pipe's end `a` / `b`, picked per end in
  /// the dimension window (both or neither — null on a dimension typed before
  /// the window asked, which [ref] then describes).
  @override
  final SideStop? stopA;
  @override
  final SideStop? stopB;

  @override
  final bool needsCheck;

  const _CutCalc(this.iso,
      {this.needsCheck = false,
      this.deducts = const [],
      this.ref = DimRef.centreToCentre,
      this.stopA,
      this.stopB});

  bool get hasDeducts => deducts.isNotEmpty;

  bool get hasStops => stopA != null && stopB != null;

  /// Parenthesised ISO — "(1500)" — is a REFERENCE dimension: printed on the
  /// drawing, never sawn. Kept as a flag rather than a second cut formula so
  /// the exclusion happens in one place ([_IsoState._resolvedCut]).
  @override
  bool get isReference {
    final t = iso.trim();
    return !needsCheck && t.startsWith('(') && t.endsWith(')');
  }

  // NOTE: there is deliberately no `cutMm` getter here any more. It computed
  // ISO minus hand-typed deducts ONLY — no DimRef, no automatic take-outs, no
  // valve/flange bodies — and the drawing, the title block and the clipboard
  // summary all rendered it while the cut list underneath rendered the engine
  // result. A 2000 mm run between two DN100 elbows printed 2000 on the sheet
  // and 1696 in the table. [_IsoState._resolvedCut] is now the only formula.
}

/// Dialog return value: distinguishes "set new value", "remove", "cancel".
/// Carries an optional slope tag for off-axis (drain / vent) segments and
/// the insulation flag for cladded pipe.
class _CalcResult {
  final _CutCalc? calc;
  final String slope;
  final bool insulated;
  final DimRef ref;
  final bool remove;
  const _CalcResult.set(this.calc,
      {this.slope = '',
      this.insulated = false,
      this.ref = DimRef.centreToCentre})
      : remove = false;
  const _CalcResult.removed()
      : calc = null,
        slope = '',
        insulated = false,
        ref = DimRef.centreToCentre,
        remove = true;
}

class _Seg implements _Item, SketchPipe, SketchSpatialPipe, SketchSizedPipe, SketchReviewedPipe {
  @override
  final Offset a, b;
  final _Tool t;
  final _CutCalc? calc;
  /// Free-text slope annotation: "1:100", "FALL 25mm", "FALL 5°" etc.
  /// Surfaces on the segment as a small chip; only set when the line was
  /// drawn off-axis (drain falls, vents) — axis-locked lines are level.
  final String slope;
  /// `true` when the pipe is insulated — renders thin dashed lines flanking
  /// the centreline so the iso reads the same way a real shop drawing does
  /// (insulation lines run parallel to the carrier pipe).
  final bool insulated;
  /// A spatial ray is stored explicitly; paper directions alone are ambiguous.
  @override
  final IsoSpatialVector? spatialDirection;
  @override
  final int? pipeDn;
  // Stable original marker. R numbers still follow the editable sketch.
  @override
  final SketchScanWall? scanWall;
  final int? photoNumber;
  String get sourceTag => photoNumber == null ? '' : ' · #$photoNumber';
  const _Seg(this.a, this.b, this.t,
      {this.scanWall, this.photoNumber, this.pipeDn, this.calc, this.slope = '', this.insulated = false, this.spatialDirection});
  _Seg withCalc(_CutCalc? c) =>
      _Seg(a, b, t, scanWall: scanWall, photoNumber: photoNumber, pipeDn: pipeDn, calc: c, slope: slope, insulated: insulated, spatialDirection: spatialDirection);
  _Seg withSlope(String s) =>
      _Seg(a, b, t, scanWall: scanWall, photoNumber: photoNumber, pipeDn: pipeDn, calc: calc, slope: s, insulated: insulated, spatialDirection: spatialDirection);
  _Seg withInsulated(bool v) =>
      _Seg(a, b, t, scanWall: scanWall, photoNumber: photoNumber, pipeDn: pipeDn, calc: calc, slope: slope, insulated: v, spatialDirection: spatialDirection);
  bool get hasDim => calc != null;
  bool get hasSlope => slope.isNotEmpty;

  @override
  SketchDimension? get dimension => calc;
}

/// Pipe size + elbow type stored on an elbow component. Drives both the on-
/// drawing label ("DN50 · 2" 90° LR") and the auto CTE subtraction in the
/// CUT-list math: a pipe segment that touches an elbow at either endpoint
/// has that elbow's `cteMm` deducted from the ISO before showing CUT.
typedef _CheckedPipe = ({SketchPlanNote? issue, SketchCutBreakdown? breakdown});

enum _CutListAction { edit, locate, find, dimensions, reducer, project, existing, quote, journal }

enum _ElbowSubtype { lr90, sr90, lr45, sr45 }

extension _ElbowSubtypeX on _ElbowSubtype {
  _Tool get tool => switch (this) {
    _ElbowSubtype.lr45 || _ElbowSubtype.sr45 => _Tool.elbow45,
    _ElbowSubtype.lr90 || _ElbowSubtype.sr90 => _Tool.elbow90,
  };

  String get label => switch (this) {
        _ElbowSubtype.lr90 => '90° LR',
        _ElbowSubtype.sr90 => '90° SR',
        _ElbowSubtype.lr45 => '45° LR',
        // ASME B16.9 makes no 45° short radius elbow — the label says so, and
        // [isoStandardElbowCteMm] gives it no standard CTE.
        _ElbowSubtype.sr45 => '45° SR (≠ B16.9)',
      };
}

/// Standard CTE (mm) of an elbow of nominal size [dn] and subtype [subtype]
/// (`'lr90' | 'sr90' | 'lr45' | 'sr45'`), from [kElbowTakeouts]
/// (ASME B16.9-2018 Tab. 6.1-1 / 6.1-4).
///
/// Returns 0 = "no standard value, type it in" when B16.9 has no such
/// fitting: short radius below NPS 1 (DN15/DN20) and any 45° short radius
/// elbow. It used to hand SR 45° the LR 45° number as if it were normative.
/// A 0 CTE is never auto-deducted — the take-out pass reports it missing.
///
/// Public + string-keyed so it can be unit-tested without the private enum.
int isoStandardElbowCteMm(int dn, String subtype) {
  final row = elbowTakeoutForDn(dn);
  if (row == null) return 0;
  return switch (subtype) {
    'lr90' => row.lr90,
    'sr90' => row.sr90 ?? 0,
    'lr45' => row.lr45,
    _ => 0,
  };
}

/// Standard CTE for the given DN + elbow subtype — see
/// [isoStandardElbowCteMm]; 0 means "no B16.9 value".
int _stdCte(int dn, _ElbowSubtype t) => isoStandardElbowCteMm(dn, t.name);

/// `true` when [t] is dimensioned to its CENTRELINE (elbow / tee / olet) —
/// [sketchIsAxialTool], which never throws on an unclassifiable tool.
bool _isAxialTool(_Tool t) => sketchIsAxialTool(t.name);

/// Centre-to-end take-out of an axial component, or null — see
/// [sketchAxialTakeoutOf].
int? _axialTakeoutOf(_Comp c) => sketchAxialTakeoutOf(c);

/// The DimRef naming the stop pair ([a], [b]) in either order, or null when
/// none does (through the body at both ends).
DimRef? _dimRefForStops(SideStop a, SideStop b) {
  const pairs = <DimRef, (SideStop, SideStop)>{
    DimRef.centreToCentre: (SideStop.centre, SideStop.centre),
    DimRef.centreToFace: (SideStop.centre, SideStop.face),
    DimRef.faceToFace: (SideStop.face, SideStop.face),
    DimRef.faceToEnd: (SideStop.face, SideStop.end),
    DimRef.centreToEnd: (SideStop.centre, SideStop.end),
  };
  for (final e in pairs.entries) {
    final (x, y) = e.value;
    if ((x == a && y == b) || (x == b && y == a)) return e.key;
  }
  return null;
}

/// One end of the stop picker in the dimension window.
class _StopPickerEnd {
  final String title;
  final List<({SideStop stop, ({String pl, String en}) words, double cutMm})>
      options;
  final SideStop selected;
  final ValueChanged<SideStop> onSelected;
  const _StopPickerEnd({
    required this.title,
    required this.options,
    required this.selected,
    required this.onSelected,
  });
}

/// "Where does the dimension stop?" — per end, in words, each choice with
/// the CUT it gives. Rows are ≥ 48 dp for gloved fingers.
class _StopPicker extends StatelessWidget {
  final String Function(String pl, String en) tr;
  final bool legacyUnconfirmed;
  final List<_StopPickerEnd> ends;
  const _StopPicker({
    required this.tr,
    required this.legacyUnconfirmed,
    required this.ends,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('iso-stop-picker'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: legacyUnconfirmed ? cs.error : cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Dokąd biegnie wymiar z rysunku?',
                'Where does the drawing dimension run to?'),
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: cs.onSurface),
          ),
          if (legacyUnconfirmed)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                tr(
                    'Ten wymiar nie miał wybranego punktu odniesienia. '
                        'Sprawdź na rysunku i zatwierdź OK — do tego czasu '
                        'rura nie trafi do projektu.',
                    'This dimension had no reference point picked. Check '
                        'the drawing and confirm with OK — until then the '
                        'pipe stays out of a project.'),
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: cs.error),
              ),
            ),
          for (final end in ends) ...[
            const SizedBox(height: 8),
            Text(end.title,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurfaceVariant)),
            for (final o in end.options)
              InkWell(
                onTap: () => end.onSelected(o.stop),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Icon(
                        o.stop == end.selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: o.stop == end.selected
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          tr(o.words.pl, o.words.en),
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: o.stop == end.selected
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                              color: cs.onSurface),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        o.cutMm.isFinite
                            ? 'CUT ${o.cutMm.toStringAsFixed(1)}'
                            : 'CUT —',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: cs.primary),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// The take-out, weld and CUT rules themselves live in
// `lib/domain/iso_notebook/sketch_cut.dart` (tested there): the CUT project
// created from a sketch must store exactly the number this screen shows, and
// one shared formula is the only way to guarantee that.

class _Comp implements _Item, SketchComponent, SketchSpatialTee, SketchReducerAxis {
  @override
  IsoSpatialVector? get reducerAxis => t != _Tool.reducer ? null :
      spatialDirection ?? (dir >= 0 && dir < 6 ? IsoSpatialVector.gridHeading(dir) : null);

  @override
  final Offset pos;
  final _Tool t;
  final int dir;
  /// Second leg direction for elbows / tees / reducers. Allows the symbol to
  /// follow the real iso axes of the attached pipes instead of using a fixed
  /// 90° template — an "elbow 90°" in iso paper space sits between any two
  /// of the 6 iso headings (e.g. +I and +II is the 60°-on-paper / 90°-in-3D
  /// elbow that maps to a real horizontal-to-vertical turn).
  /// `null` = single-axis component (valve, flange, weld, etc.) — render
  /// rotates the legacy fixed symbol by `dir * 60°` as before.
  final int? dir2;
  final String label;
  // Link to the review sheet. Keep it separate from the workshop description:
  // a reference must not affect reducer orientation or any take-out.
  final String scanRef;

  /// Elbow specification — only set on elbow90 / elbow45 components.
  /// `dn` is nominal diameter in mm (15..600); `cteMm` is the centre-to-end
  /// dimension subtracted from any pipe touching this elbow during CUT-list
  /// computation. When `dn` is null the elbow contributes 0 to the deduct
  /// (user hasn't told us the size yet).
  @override
  final int? dn;
  final _ElbowSubtype? elbowSubtype;
  _Tool get dimensionTool => isElbow ? elbowSubtype?.tool ?? t : t;
  bool get hasScanTag => scanRef.isNotEmpty && (dn ?? 0) > 0 &&
      (isElbow || t == _Tool.tee || t == _Tool.reducer);
  bool get hasElbowDimension => isElbow && (cteMm ?? 0) > 0;
  bool get shortRadius => elbowSubtype == _ElbowSubtype.sr90 || elbowSubtype == _ElbowSubtype.sr45;
  @override
  final int? cteMm;

  /// Physical face-to-face / face-to-end length in mm for non-axial components.
  /// Null for axial components. For reducer = inlet-face to outlet-face length.
  /// For valve = ASME B16.10 face-to-face. For flange = face thickness from
  /// the welded face to the flange face. For cap = face length.
  @override
  final int? physicalLengthMm;

  /// Outlet DN — only set for diameter-change components (reducer). When non-null,
  /// pipes downstream of this component carry this DN instead of the project default.
  @override
  final int? dnOut;

  /// Joint type at each end. Drives the Phase 3 auto-weld pass. Null = default (buttWeld).
  @override
  final EndConnection? endA;
  @override
  final EndConnection? endB;

  @override
  final IsoSpatialTee? spatialTee;
  final IsoSpatialElbow? spatialBend;
  final IsoSpatialVector? spatialDirection;
  // Only markers created by a reducer may follow its edits.
  final bool reducerWeld;

  const _Comp(
    this.pos,
    this.t, {
    this.dir = 0,
    this.dir2,
    this.label = '',
    this.scanRef = '',
    this.dn,
    this.elbowSubtype,
    this.cteMm,
    this.physicalLengthMm,
    this.dnOut,
    this.endA,
    this.endB,
    this.spatialTee,
    this.spatialBend,
    this.spatialDirection,
    this.reducerWeld = false,
  });

  // Rotating the symbol is a manual orientation edit. Invalidate its spatial
  // linkage; the undo snapshot still contains the original geometry.
  _Comp rotate() => _Comp(pos, t,
      dir: (dir + 1) % 6,
      dir2: dir2 == null ? null : (dir2! + 1) % 6,
      label: label,
      scanRef: scanRef,
      dn: dn,
      elbowSubtype: elbowSubtype,
      cteMm: cteMm,
      physicalLengthMm: physicalLengthMm,
      dnOut: dnOut,
      endA: endA,
      endB: endB);

  _Comp withElbowSpec({int? dn, _ElbowSubtype? subtype, int? cte}) => _Comp(
        pos,
        subtype?.tool ?? t,
        dir: dir,
        dir2: dir2,
        label: label,
        scanRef: scanRef,
        dn: dn,
        elbowSubtype: subtype,
        cteMm: cte,
        physicalLengthMm: physicalLengthMm,
        dnOut: dnOut,
        endA: endA,
        endB: endB,
        spatialTee: spatialTee,
        spatialDirection: spatialDirection,
        spatialBend: subtype == null || spatialBend == null ||
            (spatialBend!.degrees - ((subtype == _ElbowSubtype.lr45 || subtype == _ElbowSubtype.sr45) ? 45 : 90)).abs() < 1e-7 ? spatialBend : null,
      );

  /// Persist the DN + centre-to-end take-out of a NON-elbow axial fitting
  /// (tee, olet). Separate from [withElbowSpec] because `elbowSubtype` is
  /// meaningless here and must stay null — a tee carrying "90° LR" would
  /// print a nonsense spec label on the drawing.
  _Comp withAxialSpec({required int? dn, int? cte, String? label}) => _Comp(
        pos,
        t,
        dir: dir,
        dir2: dir2,
        label: label ?? this.label,
        scanRef: scanRef,
        dn: dn,
        elbowSubtype: null,
        cteMm: cte,
        physicalLengthMm: physicalLengthMm,
        dnOut: dnOut,
        endA: endA,
        endB: endB,
        spatialTee: spatialTee,
        spatialDirection: spatialDirection,
        spatialBend: spatialBend,
      );

  /// Tee spec: run DN, branch DN (null or equal = equal tee) and the run
  /// take-out C the fitter confirmed (null = B16.9 table).
  _Comp withTeeSpec({required int dn, int? dnBranch, int? cte}) => _Comp(
        pos,
        t,
        dir: dir,
        dir2: dir2,
        label: label,
        scanRef: scanRef,
        dn: dn,
        elbowSubtype: null,
        cteMm: cte,
        physicalLengthMm: physicalLengthMm,
        dnOut: (dnBranch == null || dnBranch == dn) ? null : dnBranch,
        endA: endA,
        endB: endB,
        spatialTee: spatialTee,
        spatialDirection: spatialDirection,
        spatialBend: spatialBend,
      );

  _Comp withTeeDirections({required int branch, required int run}) =>
      _Comp(pos, t,
          dir: branch,
          dir2: run,
          label: label,
          scanRef: scanRef,
          dn: dn,
          dnOut: dnOut,
          cteMm: cteMm,
          elbowSubtype: elbowSubtype,
          physicalLengthMm: physicalLengthMm,
          endA: endA,
          endB: endB,

        spatialDirection: spatialDirection,
          spatialBend: spatialBend);

  /// Persist physical-length / outlet-DN / end-connection spec captured by
  /// the reducer / valve / flange / cap spec sheets. Mirrors [withElbowSpec]
  /// for axial components — copies pos/t/dir/dir2/label/cte from `this` and
  /// takes the physical fields purely from the named args (so calling with
  /// no args would clear them — caller is responsible for passing the full
  /// captured spec).
  _Comp withPhysicalSpec({
    String? label,
    required int? dn,
    int? dnOut,
    int? physicalLengthMm,
    EndConnection? endA,
    EndConnection? endB,
  }) =>
      _Comp(
        pos,
        t,
        dir: dir,
        dir2: dir2,
        label: label ?? this.label,
        scanRef: scanRef,
        dn: dn,
        elbowSubtype: elbowSubtype,
        cteMm: cteMm,
        physicalLengthMm: physicalLengthMm,
        dnOut: dnOut,
        endA: endA,
        endB: endB,
        spatialTee: spatialTee,
        spatialDirection: spatialDirection,
        spatialBend: spatialBend,
      );

  _Comp withSpatialTee(IsoSpatialTee geometry) => _Comp(pos, t,
      dir: dir,
      dir2: dir2,
      label: label,
      scanRef: scanRef,
      dn: dn,
      elbowSubtype: elbowSubtype,
      cteMm: cteMm,
      physicalLengthMm: physicalLengthMm,
      dnOut: dnOut,
      endA: endA,
      endB: endB,
      spatialTee: geometry);

  bool get isElbow => t == _Tool.elbow90 || t == _Tool.elbow45;

  @override
  String get toolName => t.name;
}

class _Note implements _Item {
  final Offset pos;
  final String text;
  const _Note(this.pos, this.text);
  _Note withText(String t) => _Note(pos, t);
}

// ─── Isometric axes ────────────────────────────────────────────────────────────
//
// A piping isometric uses three primary axes 60° apart on paper. This canvas
// uses a triangular grid (rows horizontal, dy = s·√3/2), so the three on-axis
// directions for any line are:
//
//   I   →  0°   (along grid rows)                  — one horizontal real-world axis
//   II  →  60°  (down-right / up-left in screen)   — other horizontal real-world axis
//   III →  120° (down-left / up-right in screen)   — vertical real-world axis (Up/Dn)
//
// The mapping I/II/III ↔ N/E/Up is set by the user via the on-canvas compass
// (see [_AxisMapping]); by default III is vertical because that's how rotated
// 30°-iso paper reads to most pipefitters. Lines that don't fall within ~10°
// of any of these axes are tagged off-axis (sloped lines, drain falls, etc.).

enum _Axis { i, ii, iii, off }

extension _AxisX on _Axis {
  Color ink(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return switch (this) {
      _Axis.i => dark ? const Color(0xFF4A9EFF) : const Color(0xFF2469AE),
      _Axis.ii => dark ? const Color(0xFF2ECC71) : const Color(0xFF11784D),
      _Axis.iii => dark ? const Color(0xFFE8C14B) : const Color(0xFF916300),
      _Axis.off => dark ? Colors.white : Colors.black,
    };
  }

  String get label => switch (this) {
        _Axis.i => 'I',
        _Axis.ii => 'II',
        _Axis.iii => 'III',
        _Axis.off => '∼',
      };
}

/// Returns the iso axis a line lies on (or [_Axis.off] for sloped lines).
/// Tolerance of 6° around each primary direction — looser than that would
/// false-positive on near-axis sloped lines that the monter draws on purpose.
_Axis _classifyAxis(Offset a, Offset b) {
  final dx = b.dx - a.dx;
  final dy = b.dy - a.dy;
  if (dx.abs() < 0.5 && dy.abs() < 0.5) return _Axis.off;
  final deg = (math.atan2(dy, dx) * 180 / math.pi + 360) % 180;
  bool near(double t) => (deg - t).abs() <= 6;
  if (near(0) || near(180)) return _Axis.i;
  if (near(60)) return _Axis.ii;
  if (near(120)) return _Axis.iii;
  return _Axis.off;
}

/// The axis tag painted on a pipe A→B: with an N-arrow placed, the
/// directional label (N/S/E/W/↑/↓); without one, the anonymous Roman numeral;
/// '!' for an off-axis line. The workshop font has no warning triangle.
String _axisTagText(Offset a, Offset b, _AxisMapping? mapping) {
  final axis = _classifyAxis(a, b);
  if (axis == _Axis.off) return '!';
  final dirLabel = mapping?.labelForLine(a, b) ?? '';
  return dirLabel.isNotEmpty ? dirLabel : axis.label;
}

bool _hasSpatialSlope(_Seg seg) {
  final v=seg.spatialDirection;
  return v!=null && [v.i,v.ii,v.iii].where((n)=>n.abs()>1e-8).length>1;
}
String _pipeAxisTagText(_Seg seg, _AxisMapping? mapping, {required bool reversed}) {
  if (_hasSpatialSlope(seg)) {
    if (mapping == null) return '3D';
    final axes = IsoNorthMapping.fromNorthDir(_isoHeadings.indexOf(mapping.northVec));
    if (axes == null) return '3D';
    final ray = axes.toGeographic(seg.spatialDirection!);
    return directionLabelOf(reversed ? -ray : ray, PipeSceneFrame.geographic);
  }
  return reversed
      ? _axisTagText(seg.b, seg.a, mapping)
      : _axisTagText(seg.a, seg.b, mapping);
}

/// 6 iso headings as unit vectors. Index = N arrow `dir` after the symbol
/// refactor (dir=0 is +I = right). Cycling `dir` by 60° walks around the
/// hex; pairs that share an axis differ by 3.
const List<Offset> _isoHeadings = [
  Offset(1, 0),                                  // dir=0 → +I (right)
  Offset(0.5, -0.8660254037844387),              // dir=1 → −III (up-right)
  Offset(-0.5, -0.8660254037844387),             // dir=2 → −II (up-left)
  Offset(-1, 0),                                 // dir=3 → −I (left)
  Offset(-0.5, 0.8660254037844387),              // dir=4 → +III (down-left)
  Offset(0.5, 0.8660254037844387),               // dir=5 → +II (down-right)
];

/// Iso axis for each `dir` of a N-arrow component.
const List<_Axis> _isoAxisByDir = [
  _Axis.i, _Axis.iii, _Axis.ii, _Axis.i, _Axis.iii, _Axis.ii,
];

/// ASME B16.5 column C — thickness of the flange disc, Class 150 RF.
///
/// This is ONLY the plate, measured from the raised face to the back of the
/// disc. It is the right number for a SLIP-ON / socket / threaded flange,
/// where the pipe is pushed through the disc and the run loses just that
/// plate.
///
/// It is the WRONG number for a weld neck — see [_flangeWnLengthThruHub].
const Map<int, int> _flangeFaceDefault = {
  15: 11, 20: 12, 25: 14, 32: 16, 40: 17, 50: 19, 65: 22, 80: 24,
  100: 24, 150: 25, 200: 28, 250: 30, 300: 32,
};

/// ASME B16.5 column Y — "length through hub" of a WELD NECK flange,
/// Class 150 RF, rounded to whole millimetres (component lengths are stored
/// as `int` mm; the exact table value follows each entry as a comment).
///
/// WHY THIS EXISTS: the notebook used to subtract column C (disc thickness)
/// for every flange, weld neck included. A DN100 WN flange is 76.2 mm from
/// the raised face to the butt-weld end of its hub, but column C says 24 mm
/// — so the pipe came out 52 mm TOO LONG on every WN joint. The pipe is
/// welded to the far end of the hub, not to the back of the disc, so Y is
/// the dimension that actually leaves the pipe run.
const Map<int, int> _flangeWnLengthThruHub = {
  15: 48,   // 47.8
  20: 52,   // 52.3
  25: 56,   // 55.6
  32: 57,   // 57.2
  40: 62,   // 62.0
  50: 64,   // 63.5
  65: 70,   // 69.9
  80: 70,   // 69.9
  100: 76,  // 76.2
  150: 89,  // 88.9
  200: 102, // 101.6
  250: 102, // 101.6 — NPS 10 = NPS 8 = 4.00 in. (was 108 until 2026-09)
  300: 114, // 114.3
};

/// Axial length (mm) that a flange of nominal size [dn] takes out of the run.
///
/// Weld neck → ASME B16.5 column Y (length through hub), because the pipe is
/// butt-welded to the END of the hub. Every other end type (slip-on, socket,
/// threaded, lap joint) → column C, because the pipe passes through the disc
/// and only the plate thickness is lost.
///
/// Returns `null` when the DN is outside the Class 150 tables — the caller
/// must then ask the fitter instead of inventing a number.
///
/// Public + free-standing so it can be unit-tested without pumping the
/// screen; see `test/screens/iso_notebook_takeouts_test.dart`.
int? isoFlangeAxialLengthMm({
  required int dn,
  required EndConnection type,
}) =>
    type == EndConnection.weldNeck
        ? _flangeWnLengthThruHub[dn]
        : _flangeFaceDefault[dn];

/// Face-to-face body length (mm) of a wafer-style butterfly valve, Class 150.
///
/// WHY THIS EXISTS: a butterfly valve is a disc clamped BETWEEN two flanges —
/// its body is a few centimetres thick, not the length of a gate valve. The
/// notebook used to subtract the gate number for it: 229 mm instead of ~52 mm
/// at DN100, i.e. a pipe 177 mm short. That length cannot be welded back on
/// — it is scrap.
const Map<int, int> _butterflyWafer150 = {
  50: 43, 65: 46, 80: 46, 100: 52, 150: 56, 200: 60, 250: 68, 300: 78,
};

/// Default face-to-face length (mm) for a valve, keyed by `_Tool.name`.
///
/// WHY PER TYPE: a single B16.10 gate-valve table used to back all five valve
/// kinds on the palette. Butterfly is wafer (much shorter) and globe / check
/// sit in B16.10's OTHER Class 150 column (DN100 = 292, not 229), so one
/// table meant a wrong deduct on three kinds out of five.
///
/// Takes the tool NAME rather than the private `_Tool` enum so the lookup is
/// a pure function that tests can call, mirroring
/// [ComponentClassification.behaviourOfToolName].
///
/// Returns `null` when the type/DN pair is not covered — the caller must
/// leave the field empty and let the fitter type the value off the datasheet
/// rather than pre-filling a wrong number.
int? isoValveFaceToFaceMm(String toolName, int dn) {
  switch (toolName) {
    case 'gateValve':
      return TakeoutCatalog.gateValve150[dn];
    case 'ballValve':
      return TakeoutCatalog.ballValve150[dn];
    case 'checkValve':
      return TakeoutCatalog.checkValve150[dn];
    case 'globeValve':
      // B16.10 Class 150 tabulates globe, lift check and swing check in ONE
      // column, except that swing check NPS 6 is shorter (356 vs 406) — so
      // globe has its own catalog row.
      return TakeoutCatalog.globeValve150[dn];
    case 'butterflyValve':
      return _butterflyWafer150[dn];
    default:
      return null;
  }
}

/// Reading derived from an on-canvas North arrow. With no arrow on the
/// drawing, axes stay anonymous (I/II/III); with one, lines get N/E/Up
/// labels and direction (N vs S, E vs W, ↑ vs ↓) computed against the
/// arrow's heading.
class _AxisMapping {
  /// Which iso axis the N-S line lies on, and the unit vector of "+N".
  final _Axis nsAxis;
  final Offset northVec;

  /// The other two axes get default roles: the axis whose "+end" has the
  /// smaller |dx| (i.e. closest to vertical-ish on screen) is treated as
  /// Up-Dn, with +Up pointing toward smaller screen-y. The remaining axis
  /// becomes E-W with +E pointing toward larger screen-x. These defaults
  /// match the common "iso paper with N to upper-left" reading; the user
  /// can override later (planned: long-press compass to swap E/Up).
  final _Axis ewAxis;
  final Offset eastVec;

  final _Axis upAxis;
  final Offset upVec;

  const _AxisMapping({
    required this.nsAxis,
    required this.northVec,
    required this.ewAxis,
    required this.eastVec,
    required this.upAxis,
    required this.upVec,
  });

  /// Build a mapping from a N-arrow `dir` (0..5). Returns null for invalid
  /// dirs (defensive — should never happen).
  static _AxisMapping? fromNorthDir(int dir) {
    if (dir < 0 || dir > 5) return null;
    final nsAxis = _isoAxisByDir[dir];
    final northVec = _isoHeadings[dir];

    // Pick the remaining two axes. For each, pick whichever heading sits in
    // the +x / -y quadrant as the "positive" direction.
    final remaining = <_Axis>[_Axis.i, _Axis.ii, _Axis.iii]
        .where((a) => a != nsAxis)
        .toList();
    Offset positiveHeading(_Axis a) {
      // Find a heading vector that lies on this axis with x ≥ 0; if tied, pick
      // the one with the more-negative y (upward).
      Offset best = _isoHeadings[0];
      double bestScore = -double.infinity;
      for (int i = 0; i < 6; i++) {
        if (_isoAxisByDir[i] != a) continue;
        final v = _isoHeadings[i];
        final score = v.dx * 1.0 + (-v.dy) * 0.001;
        if (score > bestScore) {
          bestScore = score;
          best = v;
        }
      }
      return best;
    }

    // Up = axis with the "more vertical" heading (smaller |dx|).
    final h0 = positiveHeading(remaining[0]);
    final h1 = positiveHeading(remaining[1]);
    final upAxis = (h0.dx.abs() < h1.dx.abs()) ? remaining[0] : remaining[1];
    final ewAxis = upAxis == remaining[0] ? remaining[1] : remaining[0];
    final upVec = upAxis == remaining[0] ? h0 : h1;
    final eastVec = ewAxis == remaining[0] ? h0 : h1;

    // For Up: flip vector so it points up on screen (smaller y).
    final upFinal = upVec.dy <= 0 ? upVec : -upVec;

    return _AxisMapping(
      nsAxis: nsAxis,
      northVec: northVec,
      ewAxis: ewAxis,
      eastVec: eastVec,
      upAxis: upAxis,
      upVec: upFinal,
    );
  }

  /// Returns the role-label (N/S, E/W, ↑/↓) for a directed line A→B if it
  /// lies on one of the mapped axes. Returns empty string for off-axis lines.
  String labelForLine(Offset a, Offset b) {
    final axis = _classifyAxis(a, b);
    if (axis == _Axis.off) return '';
    final v = b - a;
    final len = v.distance;
    if (len < 0.5) return '';
    final unit = Offset(v.dx / len, v.dy / len);

    if (axis == nsAxis) {
      final dot = unit.dx * northVec.dx + unit.dy * northVec.dy;
      return dot >= 0 ? 'N' : 'S';
    }
    if (axis == ewAxis) {
      final dot = unit.dx * eastVec.dx + unit.dy * eastVec.dy;
      return dot >= 0 ? 'E' : 'W';
    }
    if (axis == upAxis) {
      final dot = unit.dx * upVec.dx + unit.dy * upVec.dy;
      return dot >= 0 ? '↑' : '↓';
    }
    return '';
  }

  /// What role does this iso axis play under this mapping? Returns 'N',
  /// 'E', or 'U' for use in the compass legend.
  String roleFor(_Axis a) {
    if (a == nsAxis) return 'N';
    if (a == ewAxis) return 'E';
    if (a == upAxis) return 'U';
    return '';
  }
}

// ─── Screen ───────────────────────────────────────────────────────────────────

class IsoNotebookScreen extends StatelessWidget {
  const IsoNotebookScreen({super.key, this.drawingId});
  final String? drawingId;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: AccountService.instance,
      builder: (context, _) => _IsoNotebookContent(
          drawingId: drawingId,
          key: ValueKey((AccountService.instance.sessionRevision, drawingId))));
}

class _IsoNotebookContent extends StatefulWidget {
  const _IsoNotebookContent({super.key, this.drawingId});
  final String? drawingId;
  @override
  State<_IsoNotebookContent> createState() => _IsoState();
}

class _IsoState extends State<_IsoNotebookContent> {

  bool _copyPending = false;

  static const double _s = 32.0;
  static const String _kHintHiddenPref = 'iso_notebook_hint_hidden';
  static const String _kAxisCompassPref = 'iso_notebook_show_axis_compass';
  static const String _kStatusBoxPref = 'iso_notebook_show_status_box';
  static const String _kPaperModePref = 'iso_notebook_paper_mode';
  static const String _kAxisLockPref = 'iso_notebook_axis_lock';
  // P2-04: persistent fullscreen + color-legend toggles. Stable prefix keeps
  // them grouped with the other ISO notebook view preferences.
  static const String _kFullscreenPref = 'iso_notebook_fullscreen';
  static const String _kColorLegendPref = 'iso_notebook_show_color_legend';
  // P2-04: once the canvas has 10+ segments the color legend auto-hides
  // because the welder is past the discovery stage and the legend just eats
  // canvas real estate. The user toggle in "Widok" still wins.
  static const int _kColorLegendAutoHideThreshold = 10;

  final List<_Item> _items = [];
  final List<_SketchUndo> _undo = [];
  int _version = 0; // bumped on every mutation → forces a repaint

  /// `true` while the drawing on screen has changes the database does not
  /// have yet (the autosave debounce is pending, a write is in flight, or the
  /// last write failed). Guards the [PopScope] in [build]: leaving first
  /// flushes the save, and only a FAILED save asks the fitter anything.
  bool _dirty = false;
  int _sessionFreezeDepth = 0;
  bool get _sessionFrozen => _sessionFreezeDepth > 0;
  late final AccountService _sessionAccount = AccountService.instance;
  late final Future<VoidCallback> Function() _sessionPreparer = _prepareSessionChange;

  Future<VoidCallback> _prepareSessionChange() async {
    if (!mounted) return () {};
    final revision = _sessionAccount.sessionRevision;
    _sketchController._finishNow();
    _sessionFreezeDepth++;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      if (mounted && _sessionAccount.sessionRevision == revision &&
          identical(_sessionAccount, AccountService.instance)) {
        _sessionFreezeDepth--;
      }
    }
    try {
      if (!await _flushSave()) {
        throw AccountException(
            'Nie udało się zapisać rysunku ISO. Konto nie zostało zmienione; wróć do rysunku i ponów zapis. / Could not save the ISO drawing. The account was not changed; return to the drawing and retry saving.');
      }
    } catch (_) {
      release();
      rethrow;
    }
    return release;
  }

  // ── autosave state (see "autosave" section below) ──────────────────────────
  final Future<LocalRecordOwner> _drawingOwner = LocalRecordOwner.capture();
  late final IsoDrawingDao _drawingDao = IsoDrawingDao(owner: () => _drawingOwner);

  /// Row id of the sketch on screen. Fresh until a stored sketch is loaded.
  String _drawingId = const Uuid().v4();
  int _drawingCreatedAt = DateTime.now().millisecondsSinceEpoch;

  /// True once this sketch has a row in `iso_drawings` (loaded from it or
  /// written to it). An untouched empty sheet is never written.
  bool _drawingStored = false;
  IsoDrawingRecord? _savedDrawing;
  bool _hasCutBatch = false;
  bool _hasSitePhoto = false;
  bool _openingSite = false;
  IsoPipeProgress? _locatedProgress;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!WorkTabScope.activeOf(context)) _locatedProgress = null;
  }

  /// Bumped on every change; [_savedSeq] is the value the database holds.
  int _editSeq = 0;
  int _savedSeq = 0;
  Timer? _saveTimer;
  Future<void> _saveChain = Future<void>.value();
  AppLifecycleListener? _lifecycle;

  Offset? _dragA, _dragB;
  _Tool _tool = _Tool.pipe;
  String _projectName = '';

  // ── voice drawing (iso_notebook_controller.dart) ──────────────────────────

  late final IsoNotebookController _sketchController = IsoNotebookController._(this);

  /// Animation preview of a pipe the voice controller is about to add (A, B).
  /// Kept apart from [_dragA]/[_dragB] so a finger and a command never share
  /// it, and painted by its own layer ([_GhostPainter]) listening to this
  /// notifier — a preview step repaints that layer only, never rebuilds the
  /// screen (whose build resolves the CUT of every dimensioned pipe).
  final ValueNotifier<(Offset, Offset)?> _ghost =
      ValueNotifier<(Offset, Offset)?>(null);

  /// Number of [build] calls — lets a test prove the preview does not
  /// rebuild the screen.
  int _debugBuilds = 0;

  /// When the drawing on screen last changed (from the row when opened).
  DateTime? _lastEditedAt;

  /// Root gap per weld (mm) of this sketch — stored with it, 0 by default.
  /// Taken off once per welded pipe end, the segment builder's rule, so the
  /// sketch and a project with the same gap cut the same pipe.
  double _gapMm = 0;

  /// "3" / "1.5" — a millimetre value without a trailing ".0".
  static String _fmtMm(double v) {
    final r = v.roundToDouble();
    return (v - r).abs() < 1e-9 ? r.toStringAsFixed(0) : v.toStringAsFixed(1);
  }

  /// User-dismissable empty-state hint. Persisted across sessions via
  /// SharedPreferences so it doesn't reappear on every app start. The app
  /// bar has a Help button to bring it back when needed.
  bool _hintHidden = false;
  bool _hintLoaded = false;

  /// Overlay toggles + canvas mode. Default to old behaviour (compass +
  /// status box visible, dark canvas) so existing users see no change.
  /// All three flags persist independently — a fitter who hides the axis
  /// legend on the prefab job site keeps it hidden across sessions.
  bool _showAxisCompass = true;
  bool _showStatusBox = true;
  bool _paperMode = false;

  /// P2-04: collapses the toolbar + summary into a thin 40 dp strip when on,
  /// giving the canvas the full screen for dimensioning a busy iso. Toggled
  /// from the AppBar fullscreen IconButton.
  bool _fullscreen = false;

  /// P2-04: user-controlled color legend toggle. Default true so first-time
  /// users see the color key; auto-hidden by [_legendAutoHidden] once the
  /// canvas has [_kColorLegendAutoHideThreshold]+ segments.
  bool _showColorLegend = true;

  /// Canvas viewport — pan offset and zoom scale applied uniformly to every
  /// world-space draw call AND inversely to every incoming gesture position
  /// so the fitter can scroll a long iso past the screen edge and pinch in
  /// for detailed dimensioning. Saved drawings open framed to the current
  /// canvas, even when they were created on a larger screen.
  Offset _viewOffset = Offset.zero;
  _Seg? _locatedPipe;
  double _viewScale = 1.0;

  // The outer scaffold consumes keyboard insets. Follow the actual canvas
  // while the camera remains at its fitted position. Editing a fitting
  // does not change the camera. Pan, zoom and locating a pipe take priority.
  ({Size size, double scale, Offset offset, _Seg? pipe})? _autoFrame;

  _Seg? get _framedPipe {
    final frame = _autoFrame;
    if (frame == null || frame.scale != _viewScale || frame.offset != _viewOffset ||
        !identical(frame.pipe, _locatedPipe)) {
      return null;
    }
    return frame.pipe;
  }

  void _fitOnLayout(Size size) {
    final frame = _autoFrame;
    if (frame == null || frame.size == size || size.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing || _autoFrame != frame) return;
      if (_viewScale != frame.scale ||
          _viewOffset != frame.offset || _dragA != null || _pinching ||
          !identical(_locatedPipe, frame.pipe) || _canvasPointerStarts.isNotEmpty) {
        _autoFrame = null;
        return;
      }
      // A focused run follows the available area after rotation or a
      // toolbar resize, unless the fitter has moved the view manually.
      if (frame.pipe case final pipe?) {
        _locatePipe(pipe, _locatedProgress);
      } else {
        _fitDrawing();
      }
    });
  }

  bool _panMode = false;

  /// Convert a raw localPosition (screen coords) to canvas world coords so
  /// every gesture handler that snaps to grid / hit-tests items can stay
  /// scale-agnostic.
  Offset _toWorld(Offset raw) =>
      Offset((raw.dx - _viewOffset.dx) / _viewScale,
          (raw.dy - _viewOffset.dy) / _viewScale);

  /// Zoom around the centre of the canvas (or [focal] when supplied) so
  /// "+" / "-" buttons feel natural — content under the cursor stays under
  /// the cursor.
  void _zoomBy(double factor, {Offset? focal}) {
    final ctx = _canvasKey.currentContext;
    final renderObj = ctx?.findRenderObject();
    if (renderObj is! RenderBox) return;
    final size = renderObj.size;
    final pivot = focal ?? Offset(size.width / 2, size.height / 2);
    final newScale = (_viewScale * factor).clamp(math.min(_viewScale, 0.25), 6.0).toDouble();
    final ratio = newScale / _viewScale;
    setState(() {
      _viewOffset = pivot - (pivot - _viewOffset) * ratio;
      _viewScale = newScale;
    });
  }

  @override
  void initState() {
    super.initState();
    _sessionAccount.addSessionPreparer(_sessionPreparer);
    _sketchController._attach();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _sketchController._awaitFirstLayout());
    _loadPrefs();
    // Going to the background is the last reliable moment to write: the OS
    // may kill a backgrounded app without another callback.
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.inactive ||
          state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        unawaited(_flushSave());
      }
    });
    unawaited(_loadLastSketch());
  }

  @override
  void dispose() {
    _disposing = true;
    _sessionAccount.removeSessionPreparer(_sessionPreparer);
    // A voice command still animating lands in full before the flush below.
    _sketchController._detach();
    _lifecycle?.dispose();
    // The route is gone, the drawing must not be: write whatever the pending
    // debounce would have written. _flushSave snapshots synchronously and
    // never touches widget state once unmounted.
    if (_editSeq != _savedSeq) unawaited(_flushSave());
    _saveTimer?.cancel();
    _ghost.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _hintHidden = prefs.getBool(_kHintHiddenPref) ?? false;
        _showAxisCompass = prefs.getBool(_kAxisCompassPref) ?? true;
        _showStatusBox = prefs.getBool(_kStatusBoxPref) ?? true;
        _paperMode = prefs.getBool(_kPaperModePref) ?? false;
        _axisLock = prefs.getBool(_kAxisLockPref) ?? true;
        _fullscreen = prefs.getBool(_kFullscreenPref) ?? false;
        _showColorLegend = prefs.getBool(_kColorLegendPref) ?? true;
        _hintLoaded = true;
      });
    } finally {
      _sketchController._markPrefsLoaded();
    }
  }

  /// P0r-12: shared persist-with-rollback helper for the five view toggles.
  /// Without this each persister flipped the in-memory flag, awaited an
  /// uncaught `setBool`, and on locked/full storage left the UI showing a
  /// new state that quietly resets next cold-start. We now roll back the
  /// optimistic mutation on failure and surface a Retry SnackBar so the
  /// welder knows the preference didn't stick.
  Future<void> _persistBool({
    required String key,
    required bool value,
    required bool previous,
    required void Function(bool) apply,
  }) async {
    apply(value);
    if (!mounted) return;
    setState(() {});
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (e) {
      debugPrint('ISO toggle persist error for $key: $e');
      apply(previous);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
          'Nie zapisano ustawienia — spróbuj ponownie.',
          'Setting not saved — try again.',
        )),
        action: SnackBarAction(
          label: _tr('Ponów', 'Retry'),
          onPressed: () => _persistBool(
            key: key,
            value: value,
            previous: previous,
            apply: apply,
          ),
        ),
      ));
    }
  }

  Future<void> _setHintHidden(bool v) => _persistBool(
        key: _kHintHiddenPref,
        value: v,
        previous: _hintHidden,
        apply: (b) => _hintHidden = b,
      );

  Future<void> _setShowAxisCompass(bool v) => _persistBool(
        key: _kAxisCompassPref,
        value: v,
        previous: _showAxisCompass,
        apply: (b) => _showAxisCompass = b,
      );

  Future<void> _setShowStatusBox(bool v) => _persistBool(
        key: _kStatusBoxPref,
        value: v,
        previous: _showStatusBox,
        apply: (b) => _showStatusBox = b,
      );

  Future<void> _setPaperMode(bool v) => _persistBool(
        key: _kPaperModePref,
        value: v,
        previous: _paperMode,
        apply: (b) => _paperMode = b,
      );

  /// A welder doing mostly sloped drain falls turns axis-lock off once and
  /// expects it to stay off — persist across launches.
  Future<void> _setAxisLock(bool v) => _persistBool(
        key: _kAxisLockPref,
        value: v,
        previous: _axisLock,
        apply: (b) => _axisLock = b,
      );

  /// P2-04: fullscreen toggle persists so a fitter who prefers the slim
  /// canvas keeps it across sessions.
  Future<void> _setFullscreen(bool v) => _persistBool(
        key: _kFullscreenPref,
        value: v,
        previous: _fullscreen,
        apply: (b) => _fullscreen = b,
      );

  /// P2-04: color-legend toggle persists; auto-hide above
  /// [_kColorLegendAutoHideThreshold] segments is computed in build() and
  /// does NOT overwrite the persisted preference.
  Future<void> _setShowColorLegend(bool v) => _persistBool(
        key: _kColorLegendPref,
        value: v,
        previous: _showColorLegend,
        apply: (b) => _showColorLegend = b,
      );

  /// When true (default), pipes get axis-locked to the nearest iso axis from
  /// the start point. This is how real iso drafting works — every pipe runs
  /// along one of the 3 primary 3D axes. Sloped lines (drain falls, vents)
  /// are the exception; the user can switch the toggle off to draw those.
  bool _axisLock = true;

  /// Tracks the editor viewport independently of the print surface.
  final GlobalKey _canvasKey = GlobalKey();

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  /// First North arrow on the canvas (if any) drives the axis-to-direction
  /// mapping. We re-derive on every paint via [_currentMapping] rather than
  /// caching, because items are mutated by setState and the cost is trivial.
  _AxisMapping? get _currentMapping {
    for (final it in _items) {
      if (it is _Comp && it.t == _Tool.northArrow) {
        return _AxisMapping.fromNorthDir(it.dir);
      }
    }
    return null;
  }

  void _mutate(VoidCallback f) {
    if (_sessionFrozen) return;
    if (_disposing || !mounted) {
      // Only a voice command finishing while the route goes away gets here
      // (see IsoNotebookController._detach): no rebuild, and dispose()
      // flushes the save right after.
      f();
      _version++;
      _markEdited();
      return;
    }
    setState(() {
      f();
      _version++;
      _locatedProgress = null;
      // Every drawing change funnels through here, so this is the one place
      // that has to remember there is unsaved work — and schedule its save.
      _markEdited();
    });
    _scheduleSave();
    _sketchController._changed();
  }

  /// Records that the drawing (or its name) changed. Call inside setState.
  void _markEdited() {
    _dirty = true;
    _editSeq++;
    _lastEditedAt = DateTime.now();
  }

  // ── autosave ────────────────────────────────────────────────────────────────
  //
  // The drawing used to live only in `_items`: a back gesture, a phone call
  // that got the app killed or a flat battery threw away an afternoon of
  // dimensioning, and the leave dialog could only say so. Now every change
  // is written to `iso_drawings` (schema v18, so the backup carries it):
  //   * each change bumps [_editSeq] and restarts a 500 ms debounce;
  //   * going to the background, leaving the screen and disposing flush
  //     immediately;
  //   * writes are chained, so an older snapshot can never land after a
  //     newer one;
  //   * opening the notebook puts the most recently saved sketch back.
  // What exactly is stored: see iso_notebook_sketch_codec.dart.

  static const Duration _kAutosaveDelay = Duration(milliseconds: 500);

  bool _disposing = false;
  bool _leaving = false;
  bool _saveFailureShown = false;

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(_kAutosaveDelay, () {
      _saveTimer = null;
      unawaited(_flushSave());
    });
  }

  /// The drawing as a row, snapshotted NOW (the model objects are immutable,
  /// so later edits cannot leak into a write that is still queued).
  IsoDrawingRecord _snapshotRecord() => IsoDrawingRecord(
        id: _drawingId,
        name: _projectName,
        json: jsonEncode(_encodeIsoSketch(_IsoSketch(
          name: _projectName,
          items: _items,
          gapMm: _gapMm,
          takeoutByDn: _compDimCache,
          lastDnByTool: _lastDnByTool,
        ))),
        createdAt: _drawingCreatedAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );

  void _markClean() {
    if (!_dirty) return;
    if (mounted && !_disposing) {
      setState(() => _dirty = false);
    } else {
      _dirty = false;
    }
  }

  /// Writes the drawing if it changed since the last successful write.
  ///
  /// Returns true when the database holds exactly what is on screen. Never
  /// throws: a failed write is logged, reported once, and retried by the
  /// next change or the next flush.
  Future<bool> _flushSave() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final seq = _editSeq;
    if (seq == _savedSeq) return true;
    if (!_drawingStored && _sheetIsBlank) {
      // An empty sheet that was never stored (drawn and undone before its
      // first save) is not worth a row.
      _savedSeq = seq;
      _markClean();
      return true;
    }
    final IsoDrawingRecord record;
    try {
      record = _snapshotRecord();
    } catch (e) {
      debugPrint('ISO autosave: encoding failed: $e');
      _reportSaveFailure();
      return false;
    }
    _drawingStored = true;
    final write = _saveChain.then((_) => _drawingDao.upsert(record));
    _saveChain = write.then((_) {}, onError: (Object _) {});
    try {
      await write;
    } catch (e) {
      debugPrint('ISO autosave: write failed: $e');
      _reportSaveFailure();
      return false;
    }
    _saveFailureShown = false;
    if (seq > _savedSeq && record.id == _drawingId) {
      _savedSeq = seq;
      _savedDrawing = record;
    }
    final clean = _savedSeq == _editSeq;
    if (clean) _markClean();
    return clean;
  }

  void _reportSaveFailure() {
    if (_saveFailureShown || !mounted || _disposing) return;
    _saveFailureShown = true;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr(
        'Nie udało się zapisać szkicu w telefonie. Spróbuję ponownie przy '
            'następnej zmianie.',
        'Could not save the sketch on the phone. Will retry on the next '
            'change.',
      )),
      duration: const Duration(seconds: 6),
      action: SnackBarAction(
        label: _tr('Ponów', 'Retry'),
        onPressed: () => unawaited(_flushSave()),
      ),
    ));
  }

  /// [PopScope] handler: leaving is safe once the save lands; only a write
  /// that FAILED asks the fitter anything.
  Future<void> _handleLeave() async {
    if (_leaving) return;
    _leaving = true;
    _sketchController._finishNow();
    try {
      final nav = Navigator.of(context);
      if (await _flushSave()) {
        if (mounted) nav.pop();
        return;
      }
      if (!mounted) return;
      if (await _confirmLeaveUnsaved() && mounted) nav.pop();
    } finally {
      _leaving = false;
    }
  }

  /// Shown only when the autosave could not write the latest changes.
  Future<bool> _confirmLeaveUnsaved() async {
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(_tr('Nie udało się zapisać szkicu',
            'The sketch could not be saved')),
        content: Text(_tr(
          'Szkic zapisuje się sam, ale ostatnich zmian nie udało się zapisać '
          'w telefonie (np. brak wolnego miejsca). Jeśli wyjdziesz teraz, te '
          'zmiany przepadną. Możesz wrócić i spróbować jeszcze raz, skopiować '
          'zestawienie albo wyeksportować PDF.',
          'The sketch saves itself, but the latest changes could not be '
          'written to the phone (e.g. storage is full). Leaving now discards '
          'them. You can go back and try again, copy the summary or export '
          'the PDF.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(_tr('Wróć do rysunku', 'Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(_tr('Wyjdź bez zapisu', 'Leave without saving')),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// Opening the notebook: the most recently saved sketch comes back.
  Future<void> _loadLastSketch() async {
    try {
      IsoDrawingRecord? record;
      try {
        final id = widget.drawingId;
        record = id == null ? await _drawingDao.latest() : await _drawingDao.getById(id);
      } catch (e) {
        debugPrint('ISO notebook: reading the last sketch failed: $e');
      }
      if (!mounted) return;
      if (record == null) {
        if (widget.drawingId != null) {
          _snack(_tr('Nie udało się otworzyć tego szkicu.', 'Could not open this sketch.'));
        }
        return;
      }
      // The fitter started drawing before the read came back: the fresh work
      // wins; the stored sketch stays untouched under "Saved sketches".
      if (_editSeq > 0) return;
      _openRecord(record);
    } finally {
      _sketchController._markSketchLoaded();
    }
  }

  /// Puts [record] on screen. Returns false (and says why) when this build
  /// cannot open it — the stored row is then left exactly as it is.
  bool _openRecord(IsoDrawingRecord record) {
    _sketchController._finishNow();
    final label = record.name.isEmpty ? _tr('bez nazwy', 'untitled') : record.name;
    _IsoSketch sketch;
    try {
      sketch = _decodeIsoSketch(jsonDecode(record.json));
    } catch (e) {
      debugPrint('ISO notebook: sketch ${record.id} unreadable: $e');
      final tooNew = e is IsoSketchFormatException && e.tooNew;
      _snack(tooNew
          ? _tr('Szkic „$label” zapisała nowsza wersja aplikacji — zaktualizuj '
                'ją, żeby go otworzyć. Zapis zostaje nietknięty.',
              'Sketch “$label” was saved by a newer app version — update the '
                'app to open it. The saved copy is left untouched.')
          : _tr('Nie udało się odczytać szkicu „$label”. Zapis zostaje '
                'nietknięty.',
              'Could not read sketch “$label”. The saved copy is left '
                'untouched.'));
      return false;
    }
    // Elements from a newer build cannot be shown; saving over the original
    // would delete them. Work on a copy instead.
    final forked = sketch.skippedItems > 0;
    setState(() {
      _items
        ..clear()
        ..addAll(sketch.items);
      _undo.clear();
      _projectName = sketch.name;
      _gapMm = sketch.gapMm;
      _compDimCache
        ..clear()
        ..addAll(sketch.takeoutByDn);
      _lastDnByTool
        ..clear()
        ..addAll(sketch.lastDnByTool);
      _savedDrawing = forked ? null : record;
      _hasCutBatch = !forked && record.hasCutBatch;
      _hasSitePhoto = !forked && record.sitePhotoPath != null;
      _locatedProgress = null;
      if (forked) {
        _drawingId = const Uuid().v4();
        _drawingCreatedAt = DateTime.now().millisecondsSinceEpoch;
        _drawingStored = false;
      } else {
        _drawingId = record.id;
        _drawingCreatedAt = record.createdAt;
        _drawingStored = true;
      }
      _lastEditedAt = DateTime.fromMillisecondsSinceEpoch(record.updatedAt);
      _version++;
      _editSeq++;
      _savedSeq = _editSeq;
      _dirty = false;
    });
    _autoFrame = null;
    final openedId = _drawingId;
    final openedVersion = _version;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _drawingId == openedId && _version == openedVersion) {
        final size = _canvasSize;
        final drawing = _drawingBounds();
        if (size == null || drawing == null) return;
        // An existing North marker can orient a new route on an otherwise
        // empty sheet. Keep drawing space around its current origin.
        if (_items.whereType<_Seg>().isEmpty &&
            _visibleWorld?.deflate(16).contains(drawing.center) == true) {
          return;
        }
        _fitDrawing();
      }
    });
    _sketchController._changed();
    if (forked) {
      _snack(_tr(
        'Części elementów (${sketch.skippedItems}) ta wersja aplikacji nie '
            'umie pokazać. Pracujesz na kopii — oryginał zostaje zapisany.',
        'This app version cannot show ${sketch.skippedItems} element(s). '
            'You are working on a copy — the original stays saved.',
      ));
    }
    return true;
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 6),
      ));
  }

  bool get _sheetIsBlank => !_hasSitePhoto && _items.isEmpty && _projectName.isEmpty && _gapMm == 0;

  /// A stored sketch the fitter emptied and never named is not worth
  /// keeping once they move on to another one.
  Future<void> _dropCurrentIfBlank() async {
    if (!_drawingStored || !_sheetIsBlank) return;
    try {
      await _drawingDao.deleteById(_drawingId, onlyWithoutPhoto: true);
    } catch (e) {
      debugPrint('ISO notebook: dropping blank sketch failed: $e');
    }
  }

  /// A fresh, empty sheet with a new id. With [persist] it is written right
  /// away, so reopening the notebook shows it instead of the previous one.
  void _startBlankSketch({required bool persist}) {
    _sketchController._finishNow();
    setState(() {
      _items.clear();
      _undo.clear();
      _viewOffset = Offset.zero;
      _viewScale = 1;
      _projectName = '';
      _gapMm = 0;
      _compDimCache.clear();
      _lastDnByTool.clear();
      _drawingId = const Uuid().v4();
      _drawingCreatedAt = DateTime.now().millisecondsSinceEpoch;
      _drawingStored = persist;
      _savedDrawing = null;
      _hasCutBatch = false;
      _hasSitePhoto = false;
      _locatedProgress = null;
      _lastEditedAt = null;
      _version++;
      _editSeq++;
      _savedSeq = persist ? _savedSeq : _editSeq;
      _dirty = persist;
    });
    _sketchController._changed();
    if (persist) unawaited(_flushSave());
  }

  /// "Nowy szkic": the current sketch is saved (and stays reachable from
  /// "Saved sketches"), the sheet is cleared — after a confirmation.
  Future<void> _newSketch() async {
    // A voice command still animating belongs to the CURRENT sketch: land it
    // before anything is saved or cleared (again below — one may have
    // started while the dialog was open).
    _sketchController._finishNow();
    if (_sheetIsBlank) {
      _snack(_tr('Arkusz jest już pusty.', 'The sheet is already empty.'));
      return;
    }
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(_tr('Zacząć nowy szkic?', 'Start a new sketch?')),
        content: Text(_tr(
          'Arkusz zostanie wyczyszczony. Bieżący szkic zostaje zapisany '
          'w telefonie — otworzysz go z listy „Zapisane szkice”.',
          'The sheet will be cleared. The current sketch stays saved on the '
          'phone — open it again from “Saved sketches”.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(_tr('Anuluj', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(_tr('Nowy szkic', 'New sketch')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _sketchController._finishNow();
    if (!await _flushSave()) {
      _snack(_tr(
        'Nie udało się zapisać bieżącego szkicu — nowy nie został rozpoczęty.',
        'Could not save the current sketch — a new one was not started.',
      ));
      return;
    }
    if (!mounted) return;
    _startBlankSketch(persist: true);
  }

  /// "Zapisane szkice": list, open or delete stored sketches.
  Future<void> _openSavedSketches() async {
    // Land a voice command still animating before the sketch is saved — its
    // tail would otherwise be committed after the save and wiped by the
    // sketch that gets opened.
    _sketchController._finishNow();
    if (!await _flushSave()) {
      _snack(_tr(
        'Nie udało się zapisać bieżącego szkicu — spróbuj ponownie.',
        'Could not save the current sketch — try again.',
      ));
      return;
    }
    List<IsoDrawingSummary> entries;
    try {
      entries = await _drawingDao.listAll();
    } catch (e) {
      debugPrint('ISO notebook: listing sketches failed: $e');
      _snack(_tr('Nie udało się odczytać listy szkiców.',
          'Could not read the list of sketches.'));
      return;
    }
    if (!mounted) return;
    final chosen = await showOwnerBoundBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SavedSketchesSheet(
        entries: entries,
        currentId: _drawingId,
        tr: _tr,
        onDelete: (id) async {
          await _drawingDao.deleteById(id);
          if (id == _drawingId && mounted) _startBlankSketch(persist: false);
        },
      ),
    );
    if (chosen == null || chosen == _drawingId || !mounted) return;
    IsoDrawingRecord? record;
    try {
      record = await _drawingDao.getById(chosen);
    } catch (e) {
      debugPrint('ISO notebook: opening sketch $chosen failed: $e');
    }
    if (record == null || !mounted) return;
    // Whatever landed while the list was open (a voice command finishing)
    // is saved before the other sketch replaces it on screen.
    _sketchController._finishNow();
    if (!await _flushSave()) {
      _snack(_tr(
        'Nie udało się zapisać bieżącego szkicu — spróbuj ponownie.',
        'Could not save the current sketch — try again.',
      ));
      return;
    }
    if (!mounted) return;
    await _dropCurrentIfBlank();
    if (!mounted) return;
    _openRecord(record);
  }

  // ── isometric snap ──────────────────────────────────────────────────────────
  Offset _snap(Offset raw) {
    final dy = _s * math.sqrt(3) / 2.0;
    Offset best = Offset.zero;
    double bestD = double.infinity;
    for (int dr = -3; dr <= 3; dr++) {
      final row = (raw.dy / dy).round() + dr;
      if (row < 0) continue;
      final y = row * dy;
      final xOff = (row % 2 == 0) ? 0.0 : _s / 2.0;
      for (int dc = -3; dc <= 3; dc++) {
        final col = ((raw.dx - xOff) / _s).round() + dc;
        final pt = Offset(col * _s + xOff, y);
        final d = (raw - pt).distance;
        if (d < bestD) {
          bestD = d;
          best = pt;
        }
      }
    }
    return best;
  }

  Offset _snapPipeStart(Offset raw) {
    Offset? nearest;
    var distance = _s * .25;
    for (final item in _items) {
      final points = item is _Seg && item.t == _Tool.pipe
          ? [item.a, item.b]
          : item is _Comp
              ? [item.pos]
              : <Offset>[];
      for (final point in points) {
        final delta = (point - raw).distance;
        if (delta < distance) {
          distance = delta;
          nearest = point;
        }
      }
    }
    return nearest ?? _snap(raw);
  }

  double _distToSeg(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final l2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (l2 == 0) return (p - a).distance;
    var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / l2;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  // ── viewport helpers for the voice controller ───────────────────────────────

  /// Moves the preview — repaints the preview layer, no setState.
  void _setGhost(Offset? a, Offset? b) =>
      _ghost.value = a == null || b == null ? null : (a, b);

  Size? get _canvasSize {
    final box = _canvasKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size : null;
  }

  /// The part of the drawing (world coordinates) the canvas shows now.
  Rect? get _visibleWorld {
    final size = _canvasSize;
    if (size == null) return null;
    return Rect.fromLTWH(
      -_viewOffset.dx / _viewScale,
      -_viewOffset.dy / _viewScale,
      size.width / _viewScale,
      size.height / _viewScale,
    );
  }

  /// World bounds of everything on the sheet, or null for an empty one.
  Rect? _drawingBounds() {
    Rect? r;
    void add(Offset p) {
      final pr = Rect.fromLTRB(p.dx, p.dy, p.dx, p.dy);
      r = r == null ? pr : r!.expandToInclude(pr);
    }

    for (final it in _items) {
      if (it is _Seg) {
        add(it.a);
        add(it.b);
      } else if (it is _Comp) {
        add(it.pos);
      } else if (it is _Note) {
        add(it.pos);
      }
    }
    return r;
  }

  /// Frames the geometry while leaving room for dimension labels and the
  /// fixed overlays. The editing grid remains in the drawing coordinates.
  void _fitDrawing() {
    final size = _canvasSize;
    final bounds = _drawingBounds();
    if (bounds == null || _disposing || !mounted) return;
    if (size == null || size.isEmpty) {
      _autoFrame = (size: Size.zero, scale: _viewScale, offset: _viewOffset, pipe: null);
      return;
    }
    final canvas = Offset.zero & size;
    final horizontalInset = math.min(24.0, size.width * .05);
    final verticalInset = math.min(76.0, size.height * .12);
    final area = Rect.fromLTRB(
      canvas.left + horizontalInset,
      canvas.top + verticalInset,
      canvas.right - horizontalInset,
      canvas.bottom - verticalInset,
    );
    final compact = _pipes.any((p) => (p.b - p.a).distance <= _s * 2.01);
    final drawing = bounds.inflate(compact ? 90 : 42);
    final scale = math.min(2.0, math.min(area.width / drawing.width, area.height / drawing.height));
    if (!scale.isFinite || scale <= 0) return;
    setState(() {
      _viewScale = scale;
      _viewOffset = area.center - drawing.center * scale;
      _autoFrame = (size: size, scale: scale, offset: _viewOffset, pipe: null);
    });
  }

  void _locatePipe(_Seg pipe, IsoPipeProgress? progress) {
    final size = _canvasSize;
    if (size == null || size.isEmpty || !_items.contains(pipe)) return;
    final bounds = Rect.fromPoints(pipe.a, pipe.b).inflate(26);
    final scale = math.min(3.0, math.min(size.width * .84 / bounds.width,
        size.height * .62 / bounds.height));
    setState(() {
      _locatedPipe = pipe;
      _locatedProgress = progress;
      _viewScale = scale;
      _viewOffset = size.center(Offset.zero) - bounds.center * scale;
      _autoFrame = (size: size, scale: scale, offset: _viewOffset, pipe: pipe);
    });
  }

  /// Pans (and zooms out, never in) so [rect] is on screen with a margin.
  /// When even the smallest zoom cannot show [rect], [fallback] (the part
  /// just drawn) is shown instead. Nothing moves when [rect] is visible.
  void _showWorldRect(Rect rect, {Rect? fallback}) {
    final size = _canvasSize;
    final visible = _visibleWorld;
    if (size == null || visible == null || _disposing || !mounted) return;
    // A CUT and the ISO caption are painted in drawing coordinates. A
    // fixed 40 dp inset alone could hide the lower line after auto-zoom.
    const screenMargin = 40.0;
    const labelMargin = 52.0;
    final inner = visible.deflate(math.max(screenMargin / _viewScale, labelMargin));
    bool shows(Rect r) =>
        r.left >= inner.left &&
        r.top >= inner.top &&
        r.right <= inner.right &&
        r.bottom <= inner.bottom;
    if (shows(rect)) return;
    double fitAxis(double extent, double span) => math.min(
          math.max(extent - 2 * screenMargin, 1) / math.max(span, 1),
          extent / (span + 2 * labelMargin),
        );
    double fit(Rect r) => math.min(
          fitAxis(size.width, r.width),
          fitAxis(size.height, r.height),
        );
    var target = rect;
    var scale = math.min(_viewScale, fit(rect));
    if (scale < 0.25 && fallback != null) {
      target = fallback;
      scale = math.min(_viewScale, fit(fallback));
    }
    scale = scale.clamp(0.25, 6.0);
    setState(() {
      _viewScale = scale;
      _viewOffset =
          Offset(size.width / 2, size.height / 2) - target.center * scale;
    });
  }

  // ── two-finger pinch / pan ──────────────────────────────────────────────────
  // One finger draws (or scrolls in pan mode) exactly as before; a second
  // finger turns the gesture into zoom + scroll, in any mode, and abandons a
  // line that was being drawn. Zoom used to live only in the "View" menu:
  // two or three taps per step on a 360 dp phone in gloves.
  final Map<int, Offset> _canvasPointerStarts = {};
  bool _pinching = false;
  double _pinchLastScale = 1.0;

  void _beginPinch() {
    _pinching = true;
    _pinchLastScale = 1.0;
    if (_dragA != null || _dragB != null) {
      setState(() {
        _dragA = null;
        _dragB = null;
      });
    }
  }

  void _scaleStart(ScaleStartDetails d) {
    // A finger on the canvas ends a voice animation at once (the command
    // lands in full) — the gesture then works on a settled drawing.
    _sketchController._finishNow();
    if (_pinching) {
      // Reconfigured (a finger joined or left): the scale restarts at 1.
      _pinchLastScale = 1.0;
      return;
    }
    if (d.pointerCount >= 2) {
      _beginPinch();
      return;
    }
    _panStart(DragStartDetails(
      globalPosition: d.focalPoint,
      localPosition: _canvasPointerStarts.length == 1
          ? _canvasPointerStarts.values.single : d.localFocalPoint,
    ));
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (!_pinching && d.pointerCount >= 2) _beginPinch();
    if (_pinching) {
      if (d.pointerCount < 2) return;
      final factor = d.scale / _pinchLastScale;
      _pinchLastScale = d.scale;
      setState(() => _viewOffset += d.focalPointDelta);
      if ((factor - 1).abs() > 1e-4) _zoomBy(factor, focal: d.localFocalPoint);
      return;
    }
    _panUpdate(DragUpdateDetails(
      globalPosition: d.focalPoint,
      localPosition: d.localFocalPoint,
      delta: d.focalPointDelta,
    ));
  }

  void _scaleEnd(ScaleEndDetails d) {
    if (_pinching) {
      // Stay in pinch mode until the last finger is up, so the finger that
      // stays down does not start drawing a line.
      if (d.pointerCount == 0) _pinching = false;
      return;
    }
    if (d.pointerCount >= 2) {
      // A second finger joined a line being drawn: that is a pinch, not the
      // end of the line.
      _beginPinch();
      return;
    }
    _panEnd(DragEndDetails(velocity: d.velocity));
  }

  // ── line drawing (pan) ──────────────────────────────────────────────────────
  void _panStart(DragStartDetails d) {
    if (_panMode) {
      // Pan mode: drag scrolls the canvas instead of drawing. Store the raw
      // starting position so subsequent updates can compute a delta.
      return;
    }
    if (!_tool.isLine) return;
    setState(() {
      final raw=_toWorld(d.localPosition);
      _dragA = _tool==_Tool.pipe ? _snapPipeStart(raw) : _snap(raw);
      _dragB = _dragA;
    });
  }

  void _panUpdate(DragUpdateDetails d) {
    if (_panMode) {
      setState(() => _viewOffset += d.delta);
      return;
    }
    if (!_tool.isLine) return;
    final raw = _toWorld(d.localPosition);
    final next = (_axisLock && _tool == _Tool.pipe && _dragA != null)
        ? _axisSnap(_dragA!, raw)
        : _snap(raw);
    // Snap-tick: each time the snapped endpoint jumps to a different grid
    // intersection, fire a light haptic pulse. Mobile has no hover, so this
    // is the tactile equivalent of a "snap latched" visual tick — the user
    // feels each grid step lock in while dragging, even with gloves on.
    final prev = _dragB;
    if (prev != null && next != prev) {
      unawaited(Haptic.tap());
    }
    setState(() => _dragB = next);
  }

  /// Snap a target point to the closest grid point that lies on one of the
  /// three iso axes through [from]. Picks whichever of the 6 primary
  /// headings is closest in direction to the user's drag, then walks the
  /// integer number of grid steps along that heading to land near [target].
  Offset _axisSnap(Offset from, Offset target) {
    final delta = target - from;
    if (delta.distance < _s * 0.25) return from;
    // Six primary heading unit vectors (length = one grid step _s).
    final dy = _s * math.sqrt(3) / 2;
    final headings = <Offset>[
      Offset(_s, 0),       // +I
      Offset(-_s, 0),      // -I
      Offset(_s / 2, dy),  // +II (down-right)
      Offset(-_s / 2, -dy),// -II (up-left)
      Offset(-_s / 2, dy), // +III (down-left)
      Offset(_s / 2, -dy), // -III (up-right)
    ];
    Offset best = from;
    double bestD = double.infinity;
    for (final h in headings) {
      // Projection of delta onto this heading (positive only — we want the
      // user's drag direction).
      final t = (delta.dx * h.dx + delta.dy * h.dy) / (h.distance * h.distance);
      if (t <= 0) continue;
      final k = math.max(1, t.round());
      final candidate = from + h * k.toDouble();
      final d = (candidate - target).distance;
      if (d < bestD) {
        bestD = d;
        best = candidate;
      }
    }
    return best;
  }

  Future<void> _panEnd(DragEndDetails _) async {
    if (!_tool.isLine || _dragA == null || _dragB == null) return;
    final a = _dragA!, b = _dragB!;
    final tool = _tool;
    setState(() {
      _dragA = null;
      _dragB = null;
    });
    if ((b - a).distance <= _s * 0.25) return;

    if (tool == _Tool.pipe) {
      for (final end in [a, b]) {
        final outlet = _terminalOutlet(end);
        if (outlet != null && _closestIsoHeading((end == a ? b : a) - end) != outlet) {
          _snack(_tr('Poprowadź rurę zgodnie z wylotem kolana.',
              'Draw the pipe along the elbow outlet.'));
          return;
        }
      }
    }
    _push();
    final seg = _Seg(a, b, tool);
    _mutate(() => _items.add(seg));

    // Glove-friendly confirmation: fitters often can't see the screen at the
    // moment the finger lifts (phone in chest bracket, sun glare). A medium
    // impact on commit confirms the segment landed.
    unawaited(Haptic.saved());

    // Dimensions are entered at the end of the route via the "Wymiary"
    // button in the app bar (or by tapping an individual segment to edit).
    // Auto-insert a 90° elbow at the junction if this pipe meets another
    // pipe at a corner — orientation derived from the bisector angle in
    // isometric screen space, then snapped to the nearest 60° step that
    // _Comp.rotate() understands (dir = 0..5).
    if (tool == _Tool.pipe) {
      _maybeInsertElbows(seg);
      _keepPipeAboveSummary(seg);
    }
  }

  // Reserve the same space in the dimension painter as in the widget layer.
  // Collapse the key to its arrows before giving up the corner entirely.
  static const _compactCompassSize = Size(88, 88);

  Rect? _compassArea(Size size) {
    for (final panel in const [Size(185, 182), _compactCompassSize]) {
      if (panel.width > size.width || panel.height > size.height) continue;
      final area = Offset(size.width - panel.width, 0) & panel;
      final world = ((area.topLeft - _viewOffset) / _viewScale) &
          (area.size / _viewScale);
      final blocked = _items.any((item) {
        if (item is _Seg) {
          return Rect.fromPoints(item.a, item.b).inflate(16).overlaps(world);
        }
        if (item is _Comp) {
          // A specified elbow has a three-line callout above its symbol.
          // Keep the compass off that area on a shallow phone canvas.
          if (item.isElbow && item.cteMm != null &&
              Rect.fromCenter(center: item.pos - const Offset(0, 42),
                  width: 100, height: 46).overlaps(world)) {
            return true;
          }
          return world.inflate(24).contains(item.pos);
        }
        if (item is _Note) return world.inflate(16).contains(item.pos);
        return false;
      });
      if (!blocked) return area;
    }
    return null;
  }

  // The summary gains rows on the first pipe and can wrap again when the
  // total changes. Measure the actual canvas after layout. Moving the view
  // keeps dimensions, snap points, zoom and undo history intact.
  void _keepPipeAboveSummary(_Seg pipe) {
    if (_fullscreen) return;
    final originalOffset = _viewOffset;
    final scale = _viewScale;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing || _sessionFrozen || _fullscreen ||
          _dragA != null || _pinching || _viewOffset != originalOffset ||
          _viewScale != scale || !_items.contains(pipe)) {
        return;
      }
      final size = _canvasSize;
      if (size == null || size.isEmpty) return;
      final top = math.min(pipe.a.dy, pipe.b.dy) * scale + originalOffset.dy;
      final bottom = math.max(pipe.a.dy, pipe.b.dy) * scale + originalOffset.dy;
      // Reserve space for the dimension line, CUT and optional ISO caption.
      final room = math.min(56.0 * scale, size.height / 3);
      final overflow = bottom + room - size.height;
      if (overflow <= 0) return;
      // Keep both ends visible when possible. For an oversized run only
      // move if its midpoint (the dimension anchor) would be hidden too.
      final span = bottom - top;
      final shift = span <= size.height
          ? math.min(overflow, top - math.min(8.0, (size.height - span) / 2))
          : (top + bottom) / 2 + room - size.height;
      if (shift > 0) {
        setState(() => _viewOffset = originalOffset - Offset(0, shift));
      }
    });
  }

  // ── auto-elbow detection ────────────────────────────────────────────────────
  /// When a freshly-placed pipe shares an endpoint with another pipe and the
  /// angle between them is "corner-like" (not straight, not a sharp reversal),
  /// insert an elbow component at the junction with the orientation that
  /// best matches the bisector of the two segments. Picks elbow90 vs elbow45
  /// based on how sharp the on-paper turn is. Drops two weld dots (one per
  /// leg) so the iso reads the same way as a fabrication drawing. Skips if a
  /// component already sits at the junction so the user can still rotate
  /// manually.
  void _maybeInsertElbows(_Seg newSeg, {int? requestedDn}) {
    for (final endpoint in [newSeg.a, newSeg.b]) {
      // Collect EVERY pipe touching this endpoint (incl. the new one). 2 pipes
      // → elbow, 3 pipes → tee. Four-way junctions are ambiguous in real iso
      // fabrication and we don't try — the user can place that manually.
      final touching = <_Seg>[];
      for (final it in _items) {
        if (it is! _Seg || it.t != _Tool.pipe) continue;
        if ((it.a - endpoint).distance < _s * 0.25 ||
            (it.b - endpoint).distance < _s * 0.25) {
          touching.add(it);
        }
      }
      if (!touching.contains(newSeg)) touching.add(newSeg);
      final count = touching.length;
      if (count < 2 || count > 3) continue;
      if (touching.any((p) => p.spatialDirection != null)) {
        _maybeInsertSpatialElbow(endpoint, touching);
        continue;
      }

      // Outgoing iso-heading per pipe — index into `_isoHeadings`.
      final legs = <int>[];
      for (final p in touching) {
        final v = _outgoing(p, endpoint);
        if (v.distance < 0.01) continue;
        legs.add(_closestIsoHeading(v));
      }
      if (legs.length != count) continue;
      // Drop any duplicate / overlapping pipes (same heading would mean two
      // pipes drawn on top of each other).
      if (legs.toSet().length != legs.length) continue;

      // Existing component at the junction. We REPLACE an existing elbow when
      // the user is upgrading a 2-way junction to a 3-way (drew a branch off
      // an existing corner). A manual component stays untouched.
      final existingIdx = _items.indexWhere((it) =>
          it is _Comp && !it.t.isWeld && (it.pos - endpoint).distance < _s * 0.45);
      final existing =
          existingIdx >= 0 ? _items[existingIdx] as _Comp : null;
      final hasExisting = existing != null;
      final canReplaceElbow = existing != null && existing.isElbow;

      if (count == 2) {
        if (existing != null) {
          // A previously open elbow now has a pipe on its outlet as well.
          if (existing.t == _Tool.elbow90 &&
              legs.contains(existing.dir) && legs.contains(existing.dir2)) {
            _mutate(() => _addAutoWeldsAt(endpoint, legs));
          }
          continue;
        }
        // Robust rule (2026-06-04): every iso-axis CHANGE at a 2-pipe
        // junction is a 90° elbow in the real world, no matter the on-paper
        // pixel angle. The legs are already snapped to one of the 6 hex iso
        // headings; the only "no elbow" case is when the two headings are
        // opposite (|diff| == 3), meaning the pipe runs straight through.
        // Same heading on both pipes (overlap) was already filtered out by
        // the duplicate-leg check above. 45° elbows are NOT auto-detected —
        // they require a slope decision and stay manual.
        final diff = (legs[0] - legs[1]).abs();
        if (diff == 3) continue;
        _mutate(() {
          var newElbow = _Comp(endpoint, _Tool.elbow90,
              dir: legs[0], dir2: legs[1]);
          // Apply the last-known DN+CTE for elbow90 so a prefab job with
          // a single DN gets every auto-inserted elbow already specced.
          final dn = requestedDn ?? _lastDnByTool[_Tool.elbow90];
          if (dn != null) {
            newElbow = newElbow.withElbowSpec(
              dn: dn,
              subtype: _ElbowSubtype.lr90,
              cte: _recallCompDim(_Tool.elbow90, dn),
            );
          }
          _items.add(newElbow);
          _addAutoWeldsAt(endpoint, [legs[0], legs[1]]);
        });
      } else {
        // Three-pipe junction. Look for the colinear pair (legs differing by
        // 3 mod 6) — those are the run; the remaining leg is the branch. If
        // no colinear pair, the geometry is non-standard (e.g. lateral or
        // free-angle) and we let the user place the fitting manually.
        int? runA, runB, branch;
        for (int i = 0; i < 3 && runA == null; i++) {
          for (int j = i + 1; j < 3 && runA == null; j++) {
            if ((legs[i] - legs[j]).abs() == 3) {
              runA = legs[i];
              runB = legs[j];
              branch = legs.firstWhere((l) => l != runA && l != runB);
            }
          }
        }
        if (runA == null || branch == null) continue;
        if (hasExisting && !canReplaceElbow) continue;
        _mutate(() {
          if (canReplaceElbow) _items.removeAt(existingIdx);
          _items.add(_Comp(endpoint, _Tool.tee, dir: branch!, dir2: runA));
          _addAutoWeldsAt(endpoint, [runA!, runB!, branch]);
        });
      }
    }
  }

  /// Drop a weld dot one half-grid step out along each [dirs] heading from
  /// [junction] so the iso reads with a kropka on every weldable joint. No-op
  /// for headings that already have a weld within tolerance — keeps undo /
  /// redo idempotent and prevents stacking when the user redraws over a
  /// junction. Each weld gets the next global W-NNN number via [_nextWeldNo].
  void _addAutoWeldsAt(Offset junction, List<int> dirs, {bool reducer = false}) {
    for (final dir in dirs) {
      if (dir < 0 || dir >= _isoHeadings.length) continue;
      final h = _isoHeadings[dir];
      final pos = Offset(
        junction.dx + h.dx * _s * 0.55,
        junction.dy + h.dy * _s * 0.55,
      );
      final exists = _items.any((it) =>
          it is _Comp && it.t.isWeld && (it.pos - pos).distance < _s * 0.3);
      if (exists) continue;
      _items.add(
        _Comp(pos, _Tool.weld, dir: dir, label: '${_nextWeldNo()}', reducerWeld: reducer),
      );
    }
  }

  IsoSpatialVector? _spatialOutgoing(_Seg pipe, Offset junction) {
    if (pipe.spatialDirection case final ray?) {
      return (pipe.a - junction).distance <= (pipe.b - junction).distance
          ? ray
          : ray * -1;
    }
    final outward = _outgoing(pipe, junction);
    if (outward.distance < .01) return null;
    final heading = _closestIsoHeading(outward);
    if ((outward / outward.distance - _isoHeadings[heading]).distance > 1e-8) {
      return null;
    }
    return IsoSpatialVector.gridHeading(heading);
  }

  /// A manual axis-aligned pipe can join an assistant's oblique ray.
  /// Never infer its physical angle from the projected hex-grid headings.
  void _maybeInsertSpatialElbow(Offset junction, List<_Seg> pipes) {
    if(pipes.length==3) { _maybeUpdateSpatialTee(junction,pipes);return; }
    if (pipes.length != 2 ||
        _items.any((it) =>
            it is _Comp &&
            !it.t.isWeld &&
            (it.pos - junction).distance < _s * .45)) {
      return;
    }
    final rays = <IsoSpatialVector>[];
    for (final pipe in pipes) {
      final outward = _outgoing(pipe, junction);
      final spatial = pipe.spatialDirection;
      if (spatial != null) {
        rays.add((pipe.a - junction).distance <= (pipe.b - junction).distance
            ? spatial
            : spatial * -1);
      } else {
        if (outward.distance < .01) return;
        final heading = _closestIsoHeading(outward);
        if ((outward / outward.distance - _isoHeadings[heading]).distance >
            1e-8) {
          return;
        }
        rays.add(IsoSpatialVector.gridHeading(heading));
      }
    }
    final angle = (rays[0] * -1).angleTo(rays[1]);
    final is45 = (angle - 45).abs() < 1e-7;
    if (!is45 && (angle - 90).abs() > 1e-7) return;
    final tool = is45 ? _Tool.elbow45 : _Tool.elbow90;
    final subtype = is45 ? _ElbowSubtype.lr45 : _ElbowSubtype.lr90;
    final cached = _autoFillFor(tool);
    final bend = IsoSpatialElbow(incoming: rays[0] * -1, outgoing: rays[1]);
    _mutate(() {
      _items.add(_Comp(junction, tool,
          dir: _closestIsoHeading(_outgoing(pipes[0], junction)),
          dn: cached?.dn,
          cteMm: cached?.value,
          elbowSubtype: subtype,
          spatialBend: bend));
      _addSpatialWeldsAt(junction, rays);
    });
  }

  void _maybeUpdateSpatialTee(Offset junction, List<_Seg> pipes) {
    final index = _items.indexWhere((it) =>
        it is _Comp && !it.t.isWeld && (it.pos - junction).distance < _s * .45);
    final existing = index < 0 ? null : _items[index] as _Comp;
    if (existing != null && existing.t != _Tool.tee && !existing.isElbow) {
      return;
    }
    final rays = pipes.map((p) => _spatialOutgoing(p, junction)).toList();
    if (rays.any((r) => r == null)) return;
    for (var i = 0; i < 3; i++) {
      for (var j = i + 1; j < 3; j++) {
        if (rays[i]!.dot(rays[j]!) > -1 + 1e-8) continue;
        final run = existing?.spatialTee?.run ?? rays[i]!;
        if (run.dot(rays[i]!).abs() < 1 - 1e-8) continue;
        final branch = rays[3 - i - j]!;
        IsoSpatialTee tee;
        try {
          tee = IsoSpatialTee(run: run, branch: branch);
        } on ArgumentError {
          continue;
        }
        _mutate(() {
          if (existing?.t == _Tool.tee) {
            _items[index] = existing!.withSpatialTee(tee);
          } else {
            final dn = existing?.dn ?? _lastDnByTool[_Tool.tee];
            final comp = _Comp(junction, _Tool.tee,
                dn: dn,
                cteMm: dn == null ? null : TakeoutCatalog.tee[dn],
                spatialTee: tee);
            if (index < 0) {
              _items.add(comp);
            } else {
              _items[index] = comp;
            }
          }
          _addSpatialWeldsAt(junction, [run, run * -1, branch]);
        });
        return;
      }
    }
  }

  /// Weld markers follow actual projected flow rays, including oblique pipes.
  void _addSpatialWeldsAt(Offset junction, List<IsoSpatialVector> rays) {
    for (final ray in rays) {
      final p = ray.projected;
      final v = Offset(p.x, p.y);
      final pos = junction + v / v.distance * (_s * .55);
      if (_items.any((it) {
        if(it is! _Comp || !it.t.isWeld || (it.pos-pos).distance>=_s*.3) return false;
        final actual=it.spatialDirection??(it.dir>=0 && it.dir<6 ? IsoSpatialVector.gridHeading(it.dir) : null);
        // Two perpendicular physical legs can share a paper position. Keep
        // their weld records distinct even when their projected dots overlap.
        return actual!=null && actual.dot(ray)>1-1e-8;
      })) {
        continue;
      }
      _items.add(_Comp(pos, _Tool.weld,
          dir: _closestIsoHeading(v),
          label: '${_nextWeldNo()}',
          spatialDirection: ray));
    }
  }

  /// True iff a pipe touches [point] within tolerance — used to gate auto-
  /// weld placement when a physical component is dropped: if there's no pipe
  /// on a given side yet, there's nothing to weld TO, so the weld is held
  /// back until the user draws the pipe.
  bool _pipeTouches(Offset point) {
    final tol = _s * 0.45;
    for (final it in _items) {
      if (it is! _Seg || it.t != _Tool.pipe) continue;
      if ((it.a - point).distance < tol) return true;
      if ((it.b - point).distance < tol) return true;
    }
    return false;
  }

  /// Drop auto-welds on the producesWeld ends of a freshly-placed physical
  /// component. The component sits at [pos] with orientation [dir]; endA is
  /// on the −heading side, endB on the +heading side. Both ends use the same
  /// half-step offset as elbow welds for visual consistency.
  void _addPhysicalCompWelds({
    required Offset pos,
    required int dir,
    required EndConnection endA,
    required EndConnection endB,
    bool reducer = false,
  }) {
    final back = (dir + 3) % 6;
    if (endA.producesWeld && _pipeTouches(pos)) {
      _addAutoWeldsAt(pos, [back], reducer: reducer);
    }
    if (endB.producesWeld && _pipeTouches(pos)) {
      _addAutoWeldsAt(pos, [dir], reducer: reducer);
    }
  }

  /// Size at the connected port, independent of the order of pipe points.
  int? _inferredDnFor(_Seg seg) =>
      sketchInferredDn(seg, _comps, _s * 0.45, pipes: _pipes);

  /// Return 0..5 — the index into [_isoHeadings] whose unit vector best
  /// aligns with [v]. Used to convert a free vector (the pipe's outgoing
  /// direction) into one of the 6 iso ends.
  int _closestIsoHeading(Offset v) => symbolHeading(v);

  static int symbolHeading(Offset v) {
    final len = v.distance;
    if (len < 0.01) return 0;
    final u = Offset(v.dx / len, v.dy / len);
    int best = 0;
    double bestDot = -double.infinity;
    for (int i = 0; i < 6; i++) {
      final h = _isoHeadings[i];
      // Headings are unit-length here, so the dot product = cosine of angle.
      final hDot = h.dx * u.dx + h.dy * u.dy;
      if (hDot > bestDot) {
        bestDot = hDot;
        best = i;
      }
    }
    return best;
  }

  /// Vector pointing from [junction] outward along [seg].
  Offset _outgoing(_Seg seg, Offset junction) {
    final fromA = (seg.a - junction).distance;
    final fromB = (seg.b - junction).distance;
    if (fromA <= fromB) {
      return seg.b - seg.a; // junction is near a → outgoing is a→b
    } else {
      return seg.a - seg.b; // junction is near b → outgoing is b→a
    }
  }

  // ── next weld number ────────────────────────────────────────────────────────
  int _nextWeldNo() {
    int best = 0;
    for (final it in _items) {
      if (it is _Comp && it.t.isWeld) {
        final n = int.tryParse(it.label) ?? 0;
        if (n > best) best = n;
      }
    }
    return best + 1;
  }

  Future<void> _editPipeDimension(_Seg seg, {bool newPipe = false, String? pipeLabel}) async {
    final res = await _askCalc(seg.calc,
        pipeLabel: pipeLabel, slope: seg.slope, insulated: seg.insulated, segA: seg.a, segB: seg.b, newPipe: newPipe);
    if (res == null || !mounted || _sessionFrozen) return;
    final index = _items.indexOf(seg);
    if (index < 0) return;
    final keepFocus = identical(_framedPipe, seg);
    _push();
    final updated = res.remove
        ? seg.withCalc(null).withSlope('').withInsulated(false)
        : seg.withCalc(res.calc).withSlope(res.slope).withInsulated(res.insulated);
    _mutate(() {
      _items[index] = updated;
      if (identical(_locatedPipe, seg)) _locatedPipe = updated;
    });
    if (keepFocus) {
      // The corrected run has a new identity but still owns the close-up.
      _locatePipe(updated, null);
    } else if (updated.calc != null) {
      _keepPipeAboveSummary(updated);
    }
  }

  // Only a single, axial pipe has an unambiguous inlet at this point.
  _Seg? _endPipe(Offset point) {
    final touching = _pipes.where(
      (p) => (p.a - point).distance < _s * .25 || (p.b - point).distance < _s * .25,
    );
    final pipe = touching.singleOrNull;
    if (pipe == null || pipe.spatialDirection != null) return null;
    final leg = _outgoing(pipe, point);
    if (leg.distance < .01 ||
        (leg / leg.distance - _isoHeadings[_closestIsoHeading(leg)]).distance > 1e-6) {
      return null;
    }
    return pipe;
  }

  _Comp? _endComponent(Offset point) =>
      _comps.where((c) => !c.t.isWeld && (c.pos - point).distance < _s * .45).firstOrNull;

  int? _terminalOutlet(Offset point) {
    final elbow = _endComponent(point);
    if (elbow == null ||
        elbow.t != _Tool.elbow90 ||
        elbow.dir2 == null ||
        elbow.elbowSubtype == _ElbowSubtype.lr45 ||
        elbow.elbowSubtype == _ElbowSubtype.sr45) {
      return null;
    }
    final pipe = _endPipe(point);
    if (pipe == null) return null;
    final inlet = _closestIsoHeading(_outgoing(pipe, point));
    final outlet = elbow.dir == inlet
        ? elbow.dir2
        : elbow.dir2 == inlet
        ? elbow.dir
        : null;
    return outlet != null && outlet % 3 != inlet % 3 ? outlet : null;
  }

  _Comp _endElbowFor(_Seg pipe, Offset point, int outlet) {
    final inlet = _closestIsoHeading(_outgoing(pipe, point));
    final other = _endComponent((pipe.a - point).distance < _s * .25 ? pipe.b : pipe.a);
    // Copy only the matching elbow on this pipe, never a remembered size
    // from another line. An unknown size stays unconfirmed in CUT.
    final source =
        other?.t == _Tool.elbow90 &&
            other?.elbowSubtype != _ElbowSubtype.lr45 &&
            other?.elbowSubtype != _ElbowSubtype.sr45
        ? other
        : null;
    final dn = _inferredDnFor(pipe);
    final subtype = source?.elbowSubtype ?? _ElbowSubtype.lr90;
    final cte = source?.cteMm ?? (dn == null ? null : _stdCte(dn, subtype));
    return _Comp(
      point,
      _Tool.elbow90,
      dir: inlet,
      dir2: outlet,
      dn: dn,
      elbowSubtype: subtype,
      cteMm: cte != null && cte > 0 ? cte : null,
    );
  }

  void _placeEndElbow(_Seg pipe, Offset point, int outlet) {
    final elbow = _endElbowFor(pipe, point, outlet);
    if (elbow.dir % 3 == outlet % 3 || _endComponent(point) != null) return;
    _push();
    _mutate(() {
      _items.add(elbow);
      _addAutoWeldsAt(point, [elbow.dir]);
    });
  }

  Widget _endCutPreview(_Seg pipe, Offset point, int number, int inlet) {
    // All four legal outlets have the same deduction on the incoming pipe.
    // Use the cut list's checks, including explicit stops, weld gaps and manual rows.
    final elbow = _endElbowFor(pipe, point, (inlet + 1) % 6);
    final after = _checkPipe(pipe, [..._comps, elbow], _pipes);
    final before = _resolvedCut(pipe);
    final issue = after.issue;
    final colors = Theme.of(context).colorScheme;
    final valid = issue == null;
    final caption = valid
        ? 'R$number · ${_fmtMm(after.breakdown!.cutMm)} mm'
        : _tr('R$number · Sprawdź wymiary', 'R$number · Check dimensions');
    final details = [
      if (elbow.dn != null) 'DN${elbow.dn}',
      if (elbow.cteMm != null) 'CTE ${elbow.cteMm} mm',
      if (_gapMm > 0) _tr('Szczelina ${sketchGapText(_gapMm)} mm', 'Gap ${sketchGapText(_gapMm)} mm'),
    ];
    return Container(
      key: const ValueKey('iso-end-preview'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: valid ? colors.primaryContainer : colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(
          color: valid ? colors.onPrimaryContainer : colors.onErrorContainer,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_tr('Do cięcia po dodaniu kolana', 'Cut length with elbow')),
          Text(caption, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
          if (valid && before.isFinite)
            Text(_tr('Przed zmianą ${_fmtMm(before)} mm', 'Before ${_fmtMm(before)} mm')),
          if (details.isNotEmpty) Text(details.join(' · ')),
          if (issue != null)
            Text(elbow.cteMm == null
                ? _tr('Uzupełnij wymiar kolana przed cięciem.', 'Enter the elbow take-out before cutting.')
                : _tr(issue.pl, issue.en)),
        ]),
      ),
    );
  }

  Future<void> _addGuidedPipe({Offset? elbowEnd}) async {
    await _sketchController.ready;
    if (!mounted || _sessionFrozen || ModalRoute.of(context)?.isCurrent != true) return;
    final owner = await _drawingOwner;
    if (!mounted || !owner.isCurrent || ModalRoute.of(context)?.isCurrent != true) return;
    final revision = _version;
    final pipesBefore = _pipes;
    final next = pipesBefore.length + 1;
    final point = elbowEnd ?? IsoNotebookController._cursor(this)?.point;
    final pipe = point == null ? null : _endPipe(point);
    final canFinish = pipe != null && point != null && _endComponent(point) == null;
    if (elbowEnd != null && !canFinish) return;
    final inlet = canFinish ? _closestIsoHeading(_outgoing(pipe, point)) : null;
    final outlet = point == null ? null : _terminalOutlet(point);
    var finish = elbowEnd != null;
    final number = pipe == null ? next - 1 : pipesBefore.indexOf(pipe) + 1;
    bool enabled(IsoDir d) {
      final heading = _gridDirOf(d, _currentMapping);
      if (finish) return heading % 3 != inlet! % 3;
      if (outlet != null) return heading == outlet;
      return heading != inlet;
    }

    final dir = await showOwnerBoundBottomSheet<IsoDir>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  finish
                      ? _tr('Wylot kolana 90° · R$number', '90° elbow outlet · R$number')
                      : _tr('Kierunek rury R$next', 'Direction of pipe R$next'),
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  finish
                      ? _tr(
                          'Wybierz kierunek wylotu. Wymiar ISO się nie zmieni.',
                          'Choose the outlet. The ISO dimension stays the same.',
                        )
                      : outlet != null
                      ? _tr('Dalej zgodnie z wylotem kolana.', 'Follow the elbow outlet.')
                      : next == 1
                      ? _tr(
                          'Wybierz kierunek, potem podaj wymiar.',
                          'Choose a direction, then enter the measurement.',
                        )
                      : _tr('Od końca rury R${next - 1}.', 'From the end of pipe R${next - 1}.'),
                ),
                if (finish && canFinish) ...[
                  const SizedBox(height: 10),
                  _endCutPreview(pipe, point, number, inlet!),
                ],
                const SizedBox(height: 12),
                for (final pair in const [
                  [IsoDir.left, IsoDir.right],
                  [IsoDir.up, IsoDir.down],
                  [IsoDir.forward, IsoDir.back],
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        for (final direction in pair) ...[
                          if (direction == pair.last) const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              key: ValueKey('iso-direction-${direction.name}'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 48),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                              ),
                              icon: Transform.rotate(
                                angle: -_gridDirOf(direction, _currentMapping) * math.pi / 3,
                                child: const Icon(Icons.arrow_forward, size: 20),
                              ),
                              label: Text(_tr(_dirPl(direction), _dirEn(direction))),
                              onPressed: enabled(direction) ? () => Navigator.pop(ctx, direction) : null,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (canFinish && elbowEnd == null)
                  FilledButton.tonalIcon(
                    key: const ValueKey('iso-end-elbow'),
                    icon: Icon(finish ? Icons.arrow_back : Icons.turn_right),
                    label: Text(
                      finish
                          ? _tr('Wróć do dodawania rury', 'Back to adding a pipe')
                          : _tr('Zakończ R$number kolanem 90°', 'End R$number with a 90° elbow'),
                    ),
                    onPressed: () => refresh(() => finish = !finish),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (dir == null || !mounted || !owner.isCurrent || revision != _version || _sessionFrozen) return;
    if (finish && canFinish) {
      _placeEndElbow(pipe, point, _gridDirOf(dir, _currentMapping));
      return;
    }
    final report = await _sketchController.draw([IsoPipe(dir: dir)], stepDelay: Duration.zero);
    if (!mounted || !owner.isCurrent) return;
    if (report.problem != null) {
      final (pl, en) = _problemText(report.problem!);
      _snack(
        report.problem == IsoDrawProblem.reversal
            ? _tr(
                'Wybierz inny kierunek. Ten prowadzi z powrotem po ostatniej rurze.',
                'Choose another direction. This one goes back along the last pipe.',
              )
            : _tr(report.problemPl ?? pl, report.problemEn ?? en),
      );
      return;
    }
    final pipes = _pipes;
    if (pipes.length != next) return;
    await _editPipeDimension(pipes.last, newPipe: true);
    if (!mounted || !owner.isCurrent || _sessionFrozen || next != 1) return;
    // The first measured pipe adds rows to the footer while the numeric
    // keyboard disappears. Frame once the first non-empty layout is ready.
    final version = _version;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_sessionFrozen && _version == version &&
          _dragA == null && !_pinching && _canvasPointerStarts.isEmpty) {
        _fitDrawing();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ── tap ─────────────────────────────────────────────────────────────────────
  Future<void> _tapUp(TapUpDetails d) async {
    _sketchController._finishNow();
    if (_panMode) return;
    final raw = _toWorld(d.localPosition);

    if (_tool.isLine) {
      final hit = _nearestSeg(raw);
      if (hit >= 0) await _editPipeDimension(_items[hit] as _Seg);
      return;
    }

    if (_tool.isText) {
      final hitNote = _items.indexWhere(
        (it) => it is _Note && (it.pos - raw).distance < _s * 1.2,
      );
      if (hitNote >= 0) {
        final note = _items[hitNote] as _Note;
        final txt = await _askText(note.text);
        if (txt != null && mounted) {
          _push();
          _mutate(() {
            if (txt.isEmpty) {
              _items.removeAt(hitNote);
            } else {
              _items[hitNote] = note.withText(txt);
            }
          });
        }
      } else {
        final txt = await _askText('');
        if (txt != null && txt.isNotEmpty && mounted) {
          _push();
          _mutate(() => _items.add(_Note(_snap(raw), txt)));
        }
      }
      return;
    }

    final pt = _snap(raw);
    final idx = _items.indexWhere(
      (it) => it is _Comp && (it.pos - pt).distance < _s * 0.45,
    );
    if (idx >= 0) {
      final comp = _items[idx] as _Comp;
      if (comp.t == _Tool.reducer) {
        final spec = await _askReducerSpec(existing: comp);
        if (!mounted || spec == null || _sessionFrozen ||
            idx >= _items.length || !identical(comp, _items[idx])) {
          return;
        }
        final changed = comp.withPhysicalSpec(
          label: spec.label,
          dn: spec.dnIn,
          dnOut: spec.dnOut,
          physicalLengthMm: spec.physicalLengthMm,
          endA: comp.endA,
          endB: comp.endB,
        );
        _push();
        _mutate(() {
          _items[idx] = spec.rotate ? changed.rotate() : changed;
          if (spec.rotate) _updateReducerWelds(comp, rotate: true);
        });
        return;
      }
      if (comp.isElbow) {
        await _editElbowSpec(idx);
        return;
      }
      if (comp.t == _Tool.tee) {
        // A tee has two take-outs once its branch is smaller: C on the run,
        // M on the branch (B16.9 Tab. 6.1-7). The sheet is where the branch
        // size is set; rotating moved into it.
        await _editTeeSpec(idx);
        return;
      }
      _push();
      _mutate(() => _items[idx] = comp.rotate());
      return;
    }

    if (_tool == _Tool.elbow90 && _endPipe(pt) != null) {
      await _addGuidedPipe(elbowEnd: pt);
      return;
    }

    if (_tool == _Tool.instrument) {
      final tag = await _askText('', instrument: true);
      if (tag == null || !mounted) return;
      _push();
      _mutate(() => _items.add(_Comp(pt, _tool, label: tag)));
      return;
    }

    if (_tool == _Tool.reducer) {
      await _addReducerAt(pt);
      return;
    }

    if (_tool == _Tool.flange || _tool == _Tool.blindFlange) {
      final spec = await _askFlangeSpec(kind: _tool);
      if (spec == null || !mounted) return;
      _push();
      _mutate(() {
        _items.add(
          _Comp(pt, _tool, label: 'DN${spec.dn} · ${spec.type.code}')
              .withPhysicalSpec(
            dn: spec.dn,
            physicalLengthMm: spec.physicalLengthMm,
            endA: spec.type,
            endB: EndConnection.none,
          ),
        );
        _addPhysicalCompWelds(
          pos: pt,
          dir: 0,
          endA: spec.type,
          endB: EndConnection.none,
        );
      });
      return;
    }

    if (_tool == _Tool.cap) {
      final spec = await _askCapSpec();
      if (spec == null || !mounted) return;
      _push();
      _mutate(() {
        _items.add(
          _Comp(pt, _tool, label: 'DN${spec.dn}').withPhysicalSpec(
            dn: spec.dn,
            physicalLengthMm: spec.physicalLengthMm,
            endA: EndConnection.buttWeld,
            endB: EndConnection.none,
          ),
        );
        _addPhysicalCompWelds(
          pos: pt,
          dir: 0,
          endA: EndConnection.buttWeld,
          endB: EndConnection.none,
        );
      });
      return;
    }

    if (_tool == _Tool.gateValve ||
        _tool == _Tool.ballValve ||
        _tool == _Tool.checkValve ||
        _tool == _Tool.globeValve ||
        _tool == _Tool.butterflyValve) {
      final spec = await _askValveSpec(kind: _tool);
      if (spec == null || !mounted) return;
      _push();
      _mutate(() {
        _items.add(
          _Comp(pt, _tool, label: 'DN${spec.dn}').withPhysicalSpec(
            dn: spec.dn,
            physicalLengthMm: spec.physicalLengthMm,
            endA: spec.endA,
            endB: spec.endB,
          ),
        );
        _addPhysicalCompWelds(
          pos: pt,
          dir: 0,
          endA: spec.endA,
          endB: spec.endB,
        );
      });
      return;
    }

    _push();
    _mutate(() {
      final label = _tool.isWeld ? '${_nextWeldNo()}' : '';
      _items.add(_Comp(pt, _tool, label: label));
    });
  }

  int _nearestSeg(Offset raw) {
    int best = -1;
    double bestD = _s * 0.5;
    for (int i = 0; i < _items.length; i++) {
      final it = _items[i];
      if (it is _Seg) {
        final dist = _distToSeg(raw, it.a, it.b);
        if (dist < bestD) {
          bestD = dist;
          best = i;
        }
      }
    }
    return best;
  }

  Future<bool> _addReducerAt(Offset pt) async {
    final joint = sketchBareTransition(pt, _comps, _s * .45, _pipes);
    final version = _version;
    final pipes = _pipes;
    String label(SketchPipe pipe) =>
        sketchPipeLabel(pipes.indexWhere((item) => identical(item, pipe)) + 1);
    final spec = await _askReducerSpec(
      large: joint?.large,
      small: joint?.small,
      inletLabel: joint == null ? null : label(joint.largePipe),
      outletLabel: joint == null ? null : label(joint.smallPipe),
    );
    if (spec == null || !mounted || version != _version || _sessionFrozen) {
      return false;
    }
    final dir = joint == null ? 0 : _closestIsoHeading(joint.outlet);
    _push();
    _mutate(() {
      _items.add(
        _Comp(pt, _Tool.reducer, dir: dir, label: spec.label).withPhysicalSpec(
          dn: spec.dnIn,
          dnOut: spec.dnOut,
          physicalLengthMm: spec.physicalLengthMm,
          endA: EndConnection.buttWeld,
          endB: EndConnection.buttWeld,
        ),
      );
      _addPhysicalCompWelds(
        pos: pt,
        dir: dir,
        reducer: true,
        endA: EndConnection.buttWeld,
        endB: EndConnection.buttWeld,
      );
    });
    return true;
  }

  void _updateReducerWelds(_Comp reducer, {required bool rotate}) {
    for (var i = _items.length - 1; i >= 0; i--) {
      final w = _items[i];
      if (w is! _Comp || !w.reducerWeld || w.t != _Tool.weld ||
          w.dir % 3 != reducer.dir % 3) {
        continue;
      }
      final anchor = w.pos - _isoHeadings[w.dir] * (_s * .55);
      if ((anchor - reducer.pos).distance > .01) continue;
      if (rotate) {
        final dir = (w.dir + 1) % 6;
        final pos = reducer.pos + _isoHeadings[dir] * (_s * .55);
        // A handwritten inspection tag or another fitting's marker owns
        // its position. Never move or duplicate it with the reducer.
        if (_items.any((other) => other is _Comp && other.t.isWeld &&
            !identical(other, w) && (other.pos - pos).distance < _s * .3)) {
          _items.removeAt(i);
        } else {
          _items[i] = _Comp(pos, _Tool.weld, dir: dir,
              label: w.label, reducerWeld: true);
        }
      } else {
        _items.removeAt(i);
      }
    }
    // When the reducer rotates away from a shared position, supply the
    // missing marker again. The regular insertion path checks both ends.
    if (rotate) {
      _addPhysicalCompWelds(
        pos: reducer.pos,
        dir: (reducer.dir + 1) % 6,
        endA: reducer.endA ?? EndConnection.buttWeld,
        endB: reducer.endB ?? EndConnection.buttWeld,
        reducer: true,
      );
    }
  }

  void _longPress(LongPressStartDetails d) {
    _sketchController._finishNow();
    if (_panMode) return;
    final raw = _toWorld(d.localPosition);
    // Weld markers sit between grid points. Snapping the finger before
    // hit-testing can erase a nearby annotation instead of the fitting.
    var compIdx = -1;
    var nearest = _s * .6;
    for (var i = 0; i < _items.length; i++) {
      final item = _items[i];
      if (item is! _Comp) continue;
      final distance = (item.pos - raw).distance;
      if (distance < nearest) {
        nearest = distance;
        compIdx = i;
      }
    }
    if (compIdx >= 0) {
      _push();
      var review = false;
      _mutate(() {
        final removed = _items.removeAt(compIdx) as _Comp;
        if (removed.t != _Tool.reducer) return;
        _updateReducerWelds(removed, rotate: false);
        // The two face measurements do not become free-end measurements
        // just because the physical reducer disappeared. Keep the numbers
        // for review and restore both the part and its dimensions on undo.
        final tol = _s * .45;
        final remaining = _items.whereType<_Comp>().toList(growable: false);
        for (var i = 0; i < _items.length; i++) {
          final seg = _items[i];
          if (seg is! _Seg || seg.t != _Tool.pipe) continue;
          final calc = seg.calc;
          if (calc == null || calc.isReference) continue;
          final atA = (seg.a - removed.pos).distance < tol;
          final atB = (seg.b - removed.pos).distance < tol;
          if (!atA && !atB &&
              sketchMidPhysicals(seg, [removed], tol).isEmpty) {
            continue;
          }
          final stops = sketchDefaultStops(seg, remaining, tol);
          final a = atA ? stops.a : calc.stopA ?? stops.a;
          final b = atB ? stops.b : calc.stopB ?? stops.b;
          _items[i] = seg.withCalc(_CutCalc(calc.iso,
              needsCheck: true,
              deducts: calc.deducts,
              ref: _dimRefForStops(a, b) ?? calc.ref,
              stopA: a,
              stopB: b));
          review = true;
        }
      });
      _toastDeleted(review
          ? _tr('Usunięto redukcję. Sprawdź wymiary sąsiednich rur.',
              'Reducer removed. Check the adjacent pipe dimensions.')
          : _tr('Komponent usunięty', 'Component deleted'));
      return;
    }
    final noteIdx = _items.indexWhere(
      (it) => it is _Note && (it.pos - raw).distance < _s * 1.4,
    );
    if (noteIdx >= 0) {
      _push();
      _mutate(() => _items.removeAt(noteIdx));
      _toastDeleted(_tr('Notatka usunięta', 'Note deleted'));
      return;
    }
    final segIdx = _nearestSeg(raw);
    if (segIdx >= 0) {
      _push();
      _mutate(() => _items.removeAt(segIdx));
      _toastDeleted(_tr('Segment usunięty', 'Segment deleted'));
    }
  }

  // Long-press silently removes whichever element sits under the finger —
  // easy to trigger by accident with gloves on. Surface a brief SnackBar
  // with an Undo action so the gesture isn't a silent data loss.
  void _toastDeleted(String label) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(label),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: _tr('Cofnij', 'Undo'),
          onPressed: _undoAction,
        ),
      ));
  }

  // ── dimension + cut-calc dialog ─────────────────────────────────────────────
  Future<_CalcResult?> _askCalc(_CutCalc? current,
      {String? pipeLabel,
      String slope = '',
      bool insulated = false,
      required Offset segA,
      required Offset segB,
      bool newPipe = false}) async {
    final isoCtrl = TextEditingController(text: current?.iso ?? '');
    var needsCheck = current?.needsCheck ?? false;
    final previewAnchor = GlobalKey();
    final referenceAnchor = GlobalKey();
    final inputAnchor = GlobalKey();
    final deductionAnchors = <TextEditingController, GlobalKey>{};
    final slopeCtrl = TextEditingController(text: slope);
    bool insulFlag = insulated;

    // ── Where the dimension stops at each end ─────────────────────────────
    // Chosen per end, in words, in plain sight — the old picker was five
    // codes (CTC / CTF / FTF / FTE / CTE) folded away under "Advanced", with
    // "centre–centre" as the silent default, so an elbow → weld-neck flange
    // run came out long by the flange's Y. The default is now the segment
    // builder's: an elbow to its centreline, a flange through to its gasket
    // face, a valve / reducer / cap to the face the pipe meets.
    final tol = _s * 0.45;
    final compsNow = _comps.toList(growable: false);
    final pipesNow = _pipes;
    final kindA = sketchEndKindAt(segA, compsNow, tol);
    final kindB = sketchEndKindAt(segB, compsNow, tol);
    bool bodied(SketchEndKind k) =>
        k == SketchEndKind.flange || k == SketchEndKind.body;
    final showStops = bodied(kindA) || bodied(kindB);
    SideStop stopA = sketchDefaultStopFor(kindA);
    SideStop stopB = sketchDefaultStopFor(kindB);
    // A dimension from before the per-end choice whose reference was never
    // picked: preselect the default and say it has to be confirmed.
    var legacyUnconfirmed = false;
    if (current != null && current.hasStops) {
      stopA = current.stopA!;
      stopB = current.stopB!;
    } else if (current != null) {
      final legacy = _Seg(segA, segB, _Tool.pipe, calc: current);
      legacyUnconfirmed = sketchRefUnconfirmed(legacy, compsNow, tol);
      if (!legacyUnconfirmed) {
        // A reference the fitter did pick: reopen on exactly the stops it
        // resolved to, so OK without a change keeps the same CUT.
        final b = sketchCutBreakdown(legacy, compsNow,
            tol: tol, gapMm: _gapMm, pipes: pipesNow);
        final ra = b?.stopA;
        final rb = b?.stopB;
        if (ra != null && sketchStopOptionsFor(kindA).contains(ra)) {
          stopA = ra;
        }
        if (rb != null && sketchStopOptionsFor(kindB).contains(rb)) {
          stopB = rb;
        }
      }
    }
    final freePipe = kindA == SketchEndKind.free && kindB == SketchEndKind.free;
    final chooseReference = freePipe && (newPipe ||
        current?.ref == DimRef.centreToCentre || current?.ref == DimRef.faceToFace);
    DimRef? freeReference = chooseReference ? current?.ref : null;
    DimRef refFor(SideStop a, SideStop b) =>
        freeReference ?? _dimRefForStops(a, b) ?? current?.ref ?? DimRef.centreToCentre;

    final rows = <(TextEditingController name, TextEditingController value)>[];
    final removedRows = <(TextEditingController, TextEditingController)>[];
    for (final d in current?.deducts ?? const <_Deduct>[]) {
      rows.add((
        TextEditingController(text: d.name),
        TextEditingController(text: d.value),
      ));
    }
    bool calcMode = current?.hasDeducts ?? false;
    // Which expression field the operator keys (+ − × ( ) " ⌫) edit: -1 = the
    // ISO field, i = deduct row i. One key bar, under the field in use.
    int activeExpr = -1;

    // Wrap the whole dialog flow in try/finally so the controllers are
    // disposed deterministically when the user taps OK, Cancel or the back
    // gesture. Previously each open/close leaked 2-N controllers; over a
    // long session that's measurable jank. They are disposed once the route
    // is GONE, not when push() returns: the dialog is still fading out then,
    // and its fields rebuilt on disposed controllers (a debug assertion on
    // every OK).
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<_CalcResult>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: ownerBoundPopupBuilder((dctx) => StatefulBuilder(
        builder: (dctx, setLocal) {
          final cs = Theme.of(dctx).colorScheme;

          // Live evaluation.
          double? isoMm;
          try {
            if (isoCtrl.text.trim().isNotEmpty) {
              isoMm = parseIsoExpression(isoCtrl.text);
            }
          } catch (e) {
            // P0r-07: live preview swallows the error to keep the dialog
            // responsive while the user is mid-typing — log so we can
            // diagnose drift later if the preview disagrees with the
            // final saved value.
            debugPrint('_askCalc live ISO parse failed: $e');
          }
          final hasDimension = isoCtrl.text.trim().isNotEmpty;
          final invalidDimension =
              hasDimension && (isoMm == null || !isoMm.isFinite || isoMm <= 0);
          final referenceOnly = _CutCalc(isoCtrl.text).isReference;
          final needsReference = !referenceOnly && chooseReference && freeReference == null;
          double deductSum = 0;
          // Rows whose value does not parse ("3+" — an operator key pressed
          // last). They block OK: a row the fitter typed and the arithmetic
          // skipped would leave the pipe long by exactly that row.
          final badRows = <int>{};
          for (var i = 0; calcMode && i < rows.length; i++) {
            final r = rows[i];
            if (r.$2.text.trim().isEmpty) continue;
            try {
              final v = parseIsoExpression(r.$2.text);
              if (!v.isFinite) throw const FormatException('non-finite');
              deductSum += v;
            } catch (e) {
              badRows.add(i);
            }
          }
          final blockedByRows = badRows.isNotEmpty;
          _CutCalc previewCalc(SideStop a, SideStop b) => _CutCalc(
                isoCtrl.text,
                needsCheck: needsCheck,
                deducts: [
                  if (calcMode)
                    for (final r in rows)
                      if (r.$2.text.trim().isNotEmpty)
                        _Deduct(r.$1.text, r.$2.text),
                ],
                ref: refFor(a, b),
                stopA: showStops ? a : null,
                stopB: showStops ? b : null,
              );
          // Evaluate each possible pair of stops once using the same checks as
          // the saved cut list. An editable reference may still be saved.
          final previews = <(SideStop, SideStop), _CheckedPipe>{};
          _CheckedPipe preview(SideStop a, SideStop b) =>
              previews.putIfAbsent((a, b), () {
                final pipe = _Seg(segA, segB, _Tool.pipe, calc: previewCalc(a, b));
                return _checkPipe(pipe, compsNow, pipesNow);
              });
          final canPreview = hasDimension && !invalidDimension && !needsReference && !blockedByRows;
          final selected = canPreview ? preview(stopA, stopB) : null;
          final breakdown = selected?.breakdown;
          final issue = selected?.issue;
          final cutMm = issue == null ? breakdown?.cutMm : null;
          final gapDeduct = breakdown?.gapTotalMm ?? 0;
          final autoDeduct = breakdown == null ? 0.0 :
              breakdown.deductAMm + breakdown.deductBMm + breakdown.midPhysicalMm;
          double optionCut(SideStop a, SideStop b) {
            if (!canPreview) return double.nan;
            final row = preview(a, b);
            return row.issue == null ? row.breakdown!.cutMm : double.nan;
          }

          void rebuild() => setLocal(() {});
          final isoKeysActive =
              !calcMode || activeExpr < 0 || activeExpr >= rows.length;

          // P1-18: live-result card extracted so it can sit ABOVE the
          // ISO input as the new headline. Welder no longer has to scroll
          // past 5+ controls to see the CUT value while typing.
          Widget measurementRow(String label, String value, {bool deducted = false}) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(label, style: TextStyle(
                    fontSize: 11, color: cs.onSurfaceVariant))),
                const SizedBox(width: 8),
                Flexible(child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(value, textAlign: TextAlign.end, style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700,
                      color: deducted ? cs.tertiary : cs.onSurface)),
                )),
              ],
            );
          }

          Widget buildLiveResultCard() => Container(
                key: previewAnchor,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.tertiaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: cs.tertiary.withValues(alpha: 0.5)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    measurementRow('ISO', isoMm == null
                        ? '—' : '${isoMm.toStringAsFixed(1)} mm'),
                    if (calcMode && rows.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      measurementRow(_tr('Suma odejmowań', 'Total deducts'),
                          '− ${deductSum.toStringAsFixed(1)} mm', deducted: true),
                    ],
                    if (autoDeduct.abs() > 0.05) ...[
                      const SizedBox(height: 4),
                      measurementRow(_tr('Kształtki z rysunku', 'Fittings on the drawing'),
                          '− ${autoDeduct.toStringAsFixed(1)} mm', deducted: true),
                    ],
                    if (gapDeduct > 0) ...[
                      const SizedBox(height: 4),
                      measurementRow(_tr('Szczelina spoin', 'Weld gap'),
                          '− ${gapDeduct.toStringAsFixed(1)} mm', deducted: true),
                    ],
                    const Divider(height: 18),
                    Text(
                      _tr('CUT — rura do ucięcia',
                          'CUT — pipe to saw'),
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurfaceVariant,
                          letterSpacing: 0.6),
                    ),
                    const SizedBox(height: 6),
                    Center(
                      child: Text(
                        cutMm == null ? '—' : '${cutMm.toStringAsFixed(1)} mm',
                        key: cutMm == null ? null : const ValueKey('iso-preview-cut-value'),
                        style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w900,
                            color: cs.primary,
                            letterSpacing: -0.5,
                            height: 1.1),
                      ),
                    ),
                    if (needsReference && hasDimension && !invalidDimension)
                      Text(_tr('Wybierz poniżej oś–oś lub czoło–czoło.',
                          'Choose centre-to-centre or face-to-face below.')),
                    if (issue != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(_tr(issue.pl, issue.en),
                            style: TextStyle(color: referenceOnly
                                ? cs.onSurfaceVariant : cs.error)),
                      ),
                  ],
                ),
              );

          // Auto-focusing a number field may scroll the preview above the
          // keyboard. Keep the current decision visible in the fixed header.
          final keyboard = MediaQuery.viewInsetsOf(dctx).bottom > 0;
          final compact = MediaQuery.sizeOf(dctx).width < 400 &&
              MediaQuery.textScalerOf(dctx).scale(14) > 17;
          final missingPoints = needsReference && hasDimension && !invalidDimension;
          final warning = invalidDimension || blockedByRows || missingPoints ||
              (issue != null && !referenceOnly);
          final summary = invalidDimension || blockedByRows
              ? _tr('Sprawdź dane', 'Check inputs')
              : missingPoints
                  ? _tr('Wybierz punkty', 'Select endpoints')
                  : issue != null && !referenceOnly
                      ? (needsCheck
                          ? _tr('Nie ciąć', 'Do not cut')
                          : _tr('Brak CUT', 'CUT unavailable'))
                      : cutMm != null
                          ? 'CUT ${cutMm.toStringAsFixed(1)} mm'
                          : _tr('Wymiar odcinka', 'Segment dimension');
          void showDetails() {
            FocusScope.of(dctx).unfocus();
            final target = invalidDimension
                ? inputAnchor
                : blockedByRows
                    ? deductionAnchors[rows[badRows.first].$2] ?? previewAnchor
                    : missingPoints ? referenceAnchor : previewAnchor;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final anchor = target.currentContext;
              if (anchor != null) {
                Scrollable.ensureVisible(anchor,
                    alignment: blockedByRows || invalidDimension ? .18 : 0);
              }
            });
          }
          return AlertDialog(
            insetPadding: keyboard || compact
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
                : null,
            titlePadding: keyboard || compact
                ? const EdgeInsets.fromLTRB(12, 4, 12, 0)
                : null,
            contentPadding: keyboard || compact
                ? const EdgeInsets.fromLTRB(16, 6, 16, 6)
                : null,
            actionsPadding: keyboard || compact
                ? const EdgeInsets.fromLTRB(8, 2, 8, 6)
                : null,
            // P1-18: title gets an icon-only "Usuń" header button with a
            // second-tap confirm — replaces the footer TextButton so the
            // destructive action lives next to the segment label and won't
            // get glove-tapped from the OK row.
            title: Row(
              children: [
                Expanded(
                  child: keyboard
                      ? TextButton(
                          key: const ValueKey('iso-keyboard-summary'),
                          onPressed: showDetails,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(48, 48),
                            foregroundColor: warning ? cs.onErrorContainer : cs.onPrimaryContainer,
                            backgroundColor: warning ? cs.errorContainer : cs.primaryContainer,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: Row(children: [
                            Icon(warning ? Icons.info_outline : Icons.straighten, size: 19),
                            const SizedBox(width: 8),
                            Expanded(child: Text(pipeLabel == null ? summary : '$pipeLabel · $summary')),
                            const SizedBox(width: 4),
                            Icon(Icons.keyboard_hide_outlined, size: 20,
                                semanticLabel: _tr('Ukryj klawiaturę i pokaż szczegóły',
                                    'Hide keyboard and show details')),
                          ]),
                        )
                      : Text(pipeLabel != null
                          ? '$pipeLabel · ${_tr("Wymiar ISO", "ISO dimension")}'
                          : compact
                              ? _tr('Wymiar ISO', 'ISO dimension')
                              : _tr('Wymiar / cięcie odcinka', 'Segment dimension / cut')),
                ),
                if (current != null)
                  _RemoveHeaderButton(
                    tr: _tr,
                    onConfirmed: () =>
                        Navigator.pop(dctx, const _CalcResult.removed()),
                  ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── P1-18: live-result card pinned to TOP so the welder
                    // sees the live CUT before scrolling past advanced options.
                    buildLiveResultCard(),
                    const SizedBox(height: 12),

                    // ── Mode switch ──────────────────────────────────────────
                    SegmentedButton<bool>(
                      showSelectedIcon: !compact,
                      style: compact ? SegmentedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 48)) : null,
                      segments: [
                        ButtonSegment(
                            value: false,
                            label: Text(_tr('Wymiar', 'Dimension')),
                            icon: compact ? null : const Icon(Icons.straighten)),
                        ButtonSegment(
                            value: true,
                            label: Text(_tr('Oblicz cięcie', 'Cut calc')),
                            icon: compact ? null : const Icon(Icons.content_cut)),
                      ],
                      selected: {calcMode},
                      onSelectionChanged: (s) =>
                          setLocal(() => calcMode = s.first),
                    ),
                    const SizedBox(height: 14),

                    if (chooseReference && !referenceOnly) ...[
                      if (!keyboard)
                        Text(_tr('Między którymi punktami mierzysz?', 'Which points are you measuring between?'),
                            key: referenceAnchor,
                            style: Theme.of(dctx).textTheme.labelLarge)
                      else
                        SizedBox(key: referenceAnchor),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final ref in const [DimRef.centreToCentre, DimRef.faceToFace])
                            ChoiceChip(
                              key: ValueKey('iso-measure-${ref.code}'),
                              label: Text(_tr(ref.labelPl, ref.labelEn)),
                              showCheckmark: !compact,
                              side: compact && freeReference == ref
                                  ? BorderSide(color: cs.primary, width: 2)
                                  : null,
                              padding: compact ? const EdgeInsets.symmetric(horizontal: 6) : null,
                              labelPadding: compact ? const EdgeInsets.symmetric(horizontal: 2) : null,
                              selected: freeReference == ref,
                              onSelected: (_) => setLocal(() => freeReference = ref),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    // ── ISO field (used in both modes) ───────────────────────
                    Text(
                      calcMode
                          ? _tr('Wymiar ISO segmentu (czoło-czoło / oś-oś)',
                              'ISO dimension (face-to-face / centre-to-centre)')
                          : _tr('Wymiar odcinka', 'Segment dimension'),
                      key: inputAnchor,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurfaceVariant,
                          letterSpacing: 0.4),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: isoCtrl,
                      scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 86),
                      autofocus: true,
                      // Decimal pad (with the comma) for the numbers; the
                      // operators come from the key bar right below — the
                      // same pair as the segment builder's ISO field.
                      keyboardType: numberKeyboard(),
                      inputFormatters: isoExpressionInputFormatters(),
                      decoration: InputDecoration(
                        hintText: _tr('np. 1200', 'e.g. 1200'),
                        suffixText: 'mm',
                        errorText: invalidDimension
                            ? _tr('Wpisz długość większą od zera lub dokończ działanie.',
                                'Enter a positive length or complete the expression.')
                            : null,
                        errorMaxLines: 3,
                      ),
                      onTap: () => setLocal(() => activeExpr = -1),
                      onChanged: (_) => rebuild(),
                    ),
                    if (isoKeysActive) ...[
                      const SizedBox(height: 8),
                      IsoExpressionKeyBar(
                        controller: isoCtrl,
                        onChanged: (_) => rebuild(),
                      ),
                    ],

                    if (!referenceOnly || needsCheck)
                      CheckboxListTile(
                        key: const ValueKey('iso-needs-check'),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(_tr('Sprawdź później', 'Verify later')),
                        subtitle: needsCheck ? Text(_tr(
                            'Po sprawdzeniu odznacz, aby obliczyć CUT.',
                            'Clear after checking to calculate the cut.')) : null,
                        value: needsCheck,
                        onChanged: (value) => setLocal(() => needsCheck = value == true),
                      ),

                    // ── Where the dimension stops (flange / valve / reducer /
                    // cap on an end) — in words, with the CUT of each choice.
                    if (showStops && !referenceOnly) ...[
                      const SizedBox(height: 14),
                      _StopPicker(
                        tr: _tr,
                        legacyUnconfirmed: legacyUnconfirmed,
                        ends: [
                          for (final (end, kind, isA) in [
                            (segA, kindA, true),
                            (segB, kindB, false),
                          ])
                            if (sketchStopOptionsFor(kind).length > 1)
                              _StopPickerEnd(
                                title: _endTitle(end, isA),
                                options: [
                                  for (final st in sketchStopOptionsFor(kind))
                                    (
                                      stop: st,
                                      words: sketchStopWords(kind, st),
                                      cutMm: optionCut(
                                        isA ? st : stopA,
                                        isA ? stopB : st,
                                      ),
                                    ),
                                ],
                                selected: isA ? stopA : stopB,
                                onSelected: (st) => setLocal(() {
                                  if (isA) {
                                    stopA = st;
                                  } else {
                                    stopB = st;
                                  }
                                  legacyUnconfirmed = false;
                                }),
                              ),
                        ],
                      ),
                    ],

                    if (calcMode) ...[
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Text(
                            _tr('Odejmij komponenty', 'Subtract components'),
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurfaceVariant,
                                letterSpacing: 0.4),
                          ),
                          const Spacer(),
                          Text(
                            '${rows.length}',
                            style: TextStyle(
                                fontSize: 11, color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      for (var i = 0; i < rows.length; i++) ...[
                        Padding(
                          key: ObjectKey(rows[i].$1),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: FieldPair(
                                  minColumnWidth: 130,
                                  left: TextField(
                                    controller: rows[i].$1,
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: _tr('Komponent', 'Component'),
                                    ),
                                    onChanged: (_) => rebuild(),
                                  ),
                                  right: TextField(
                                    key: deductionAnchors.putIfAbsent(rows[i].$2, () => GlobalKey()),
                                    controller: rows[i].$2,
                                    scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 86),
                                    keyboardType: numberKeyboard(),
                                    inputFormatters: isoExpressionInputFormatters(),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      labelText: _tr('Odliczenie', 'Deduction'),
                                      suffixText: 'mm',
                                      errorText: badRows.contains(i)
                                          ? _tr('nieczytelne', 'unreadable')
                                          : null,
                                    ),
                                    onTap: () => setLocal(() => activeExpr = i),
                                    onChanged: (_) => rebuild(),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: _tr('Usuń komponent', 'Remove component'),
                                icon: const Icon(Icons.close, size: 18),
                                constraints: const BoxConstraints(
                                    minWidth: 48, minHeight: 48),
                                onPressed: () => setLocal(() {
                                  removedRows.add(rows.removeAt(i));
                                  if (activeExpr == i) {
                                    activeExpr = -1;
                                  } else if (activeExpr > i) {
                                    activeExpr--;
                                  }
                                }),
                              ),
                            ],
                          ),
                        ),
                        if (activeExpr == i)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: IsoExpressionKeyBar(
                              controller: rows[i].$2,
                              onChanged: (_) => rebuild(),
                            ),
                          ),
                      ],
                      if (blockedByRows)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            _tr(
                                'Nieczytelny wiersz odliczenia — popraw go '
                                    'albo usuń. Bez tego nie ma cięcia.',
                                'Unreadable deduct row — fix or remove it. '
                                    'There is no cut until then.'),
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: cs.error),
                          ),
                        ),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.add, size: 18),
                            label: Text(
                                _tr('Dodaj komponent', 'Add component')),
                            onPressed: () => setLocal(() {
                              rows.add((
                                TextEditingController(),
                                TextEditingController(),
                              ));
                            }),
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.menu_book, size: 18),
                            label: Text(
                                _tr('Katalog ASME', 'ASME catalog')),
                            onPressed: () async {
                              final entry =
                                  await _pickFromCatalog(dctx);
                              if (entry != null && dctx.mounted) {
                                setLocal(() {
                                  rows.add((
                                    TextEditingController(text: entry.name),
                                    TextEditingController(
                                        text: entry.mm.toString()),
                                  ));
                                });
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                    ],

                    const SizedBox(height: 8),
                    Text(
                      _tr(
                          'Możesz wpisać działanie: + − × i nawiasy.',
                          'You can type an expression: + − × and brackets.'),
                      style: TextStyle(
                          fontSize: 11, color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 8),

                    // ── P1-18: advanced options collapsed under an
                    // ExpansionTile so the dialog focuses on the headline CUT
                    // + ISO input. Slope / DimRef / insulated remain reachable
                    // but no longer fight the live-result card for screen real
                    // estate on a 360 dp phone in gloves.
                    Theme(
                      data: Theme.of(dctx).copyWith(
                        dividerColor: Colors.transparent,
                      ),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: EdgeInsets.zero,
                        title: Text(
                          _tr('Opcje zaawansowane', 'Advanced options'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                            letterSpacing: 0.4,
                          ),
                        ),
                        children: [
                          const SizedBox(height: 6),
                          // Slope tag — only relevant for off-axis lines
                          // (drains, vents, condensate falls). Left blank for
                          // level pipe.
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _tr('Spadek (drain / vent)',
                                  'Slope (drain / vent)'),
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurfaceVariant,
                                  letterSpacing: 0.4),
                            ),
                          ),
                          const SizedBox(height: 4),
                          TextField(
                            controller: slopeCtrl,
                            decoration: InputDecoration(
                              hintText: _tr(
                                  'np. 1:100, FALL 25mm, 5° w dół',
                                  'e.g. 1:100, FALL 25mm, 5° down'),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 6),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            controlAffinity:
                                ListTileControlAffinity.leading,
                            title: Text(
                                _tr('Rura izolowana', 'Insulated pipe'),
                                style: const TextStyle(fontSize: 13)),
                            value: insulFlag,
                            onChanged: (v) =>
                                setLocal(() => insulFlag = v ?? false),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dctx, null),
                child: Text(newPipe ? _tr('Wymiar później', 'Measure later') : _tr('Anuluj', 'Cancel')),
              ),
              ElevatedButton(
                // An unreadable deduct row blocks OK — it must be fixed or
                // removed, never saved to be skipped by the arithmetic.
                onPressed: invalidDimension || blockedByRows || (needsReference && hasDimension)
                    ? null
                    : () {
                        final iso = isoCtrl.text.trim();
                        if (iso.isEmpty) {
                          Navigator.pop(dctx, const _CalcResult.removed());
                          return;
                        }
                        final deducts = <_Deduct>[];
                        if (calcMode) {
                          for (final r in rows) {
                            final v = r.$2.text.trim();
                            if (v.isEmpty) continue;
                            deducts.add(_Deduct(r.$1.text.trim(), v));
                          }
                        }
                        final ref = refFor(stopA, stopB);
                        Navigator.pop(
                            dctx,
                            _CalcResult.set(
                                _CutCalc(iso,
                                    needsCheck: needsCheck,
                                    deducts: List.unmodifiable(deducts),
                                    ref: ref,
                                    // Stored only where there was a choice
                                    // to make — a run between elbows stays
                                    // centre–centre, readable by older
                                    // builds.
                                    stopA: showStops ? stopA : null,
                                    stopB: showStops ? stopB : null),
                                slope: slopeCtrl.text.trim(),
                                insulated: insulFlag,
                                ref: ref));
                      },
                child: const Text('OK'),
              ),
            ],
          );
        },
      )),
    );
    try {
      return await navigator.push(route);
    } finally {
      unawaited(route.completed.whenComplete(() {
        isoCtrl.dispose();
        slopeCtrl.dispose();
        for (final r in [...rows, ...removedRows]) {
          r.$1.dispose();
          r.$2.dispose();
        }
      }));
    }
  }

  // ── free text / instrument tag dialog ───────────────────────────────────────
  Future<String?> _askText(String current, {bool instrument = false}) async {
    final ctrl = TextEditingController(text: current);
    try {
      return await showOwnerBoundDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(instrument
            ? _tr('Oznaczenie instrumentu', 'Instrument tag')
            : _tr('Tekst na rysunku', 'Drawing text')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                hintText: instrument
                    ? _tr('np. PI-01, TI-12', 'e.g. PI-01, TI-12')
                    : _tr('np. nr linii, EL +100.000',
                        'e.g. line no., EL +100.000'),
              ),
              onSubmitted: (v) => Navigator.pop(dctx, v.trim()),
            ),
            if (!instrument)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _tr('Numer linii, rzędna, klasa rurociągu, notatka montażowa.',
                      'Line number, elevation, pipe class, erection note.'),
                  style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(dctx).colorScheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
        actions: [
          if (current.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(dctx, ''),
              child: Text(_tr('Usuń', 'Remove'),
                  style: TextStyle(color: Theme.of(dctx).colorScheme.error)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, null),
            child: Text(_tr('Anuluj', 'Cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    } finally {
      ctrl.dispose();
    }
  }

  /// Sheet for one tee: run DN, branch DN, run take-out C, and the branch
  /// take-out M the reducing tee gets from ASME B16.9 Tab. 6.1-7. Which pipe
  /// is the branch is read off the drawing (the leg that is not in line with
  /// the other two); a missing M in the table is said out loud, never
  /// filled with C.
  Future<void> _editTeeSpec(int idx) async {
    final comp = _items[idx] as _Comp;
    final sizes = TakeoutCatalog.tee.keys.toList()..sort();
    int dn = comp.dn ?? _dnForComp(comp) ?? 100;
    if (!sizes.contains(dn)) {
      final wanted = dn;
      dn = sizes.firstWhere((s) => s >= wanted, orElse: () => sizes.last);
    }
    int branch = comp.dnOut ?? dn;
    final cteCtrl = TextEditingController(
        text: (comp.cteMm ?? TakeoutCatalog.tee[dn])?.toString() ?? '');
    try {
      final action = await showOwnerBoundBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (sheetCtx) => Padding(
          padding: EdgeInsets.only(
              bottom: MediaQuery.of(sheetCtx).viewInsets.bottom),
          child: StatefulBuilder(builder: (sheetCtx, setLocal) {
            final cs = Theme.of(sheetCtx).colorScheme;
            final branchSizes = [for (final s in sizes) if (s <= dn) s];
            if (!branchSizes.contains(branch)) branch = dn;
            final reducing = branch != dn;
            final outlets = TakeoutCatalog.reducingTeeOutletM[dn];
            final int? m =
                reducing ? (outlets == null ? null : outlets[branch]) : null;
            Widget dnPicker(String label, int value, List<int> options,
                    ValueChanged<int> onChanged) =>
                InputDecorator(
                  decoration: InputDecoration(labelText: label),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      isExpanded: true,
                      isDense: true,
                      value: value,
                      items: [
                        for (final s in options)
                          DropdownMenuItem(value: s, child: Text('DN$s')),
                      ],
                      onChanged: (v) {
                        if (v != null) setLocal(() => onChanged(v));
                      },
                    ),
                  ),
                );
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(_tr('Trójnik', 'Tee'),
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            color: cs.onSurface)),
                    const SizedBox(height: 4),
                    Text(
                      _tr(
                          'Przelot odejmuje C, odgałęzienie trójnika '
                              'redukcyjnego odejmuje M (ASME B16.9). '
                              'Odgałęzienie to rura, która nie leży w linii '
                              'z dwiema pozostałymi.',
                          'The run takes off C, the branch of a reducing '
                              'tee takes off M (ASME B16.9). The branch is '
                              'the pipe not in line with the other two.'),
                      style: TextStyle(
                          fontSize: 12.5, color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                        child: dnPicker(_tr('DN przelotu', 'Run DN'), dn,
                            sizes, (v) {
                          dn = v;
                          cteCtrl.text =
                              TakeoutCatalog.tee[v]?.toString() ?? '';
                        }),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: dnPicker(
                            _tr('DN odgałęzienia', 'Branch DN'),
                            branchSizes.contains(branch) ? branch : dn,
                            branchSizes,
                            (v) => branch = v),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    TextField(
                      controller: cteCtrl,
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: numberInputFormatters(decimal: false),
                      decoration: InputDecoration(
                        labelText: _tr('C — oś → koniec przelotu',
                            'C — centre → run end'),
                        suffixText: 'mm',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      !reducing
                          ? _tr('Trójnik równy: odgałęzienie też odejmuje C.',
                              'Equal tee: the branch takes off C as well.')
                          : m != null
                              ? _tr(
                                  'M — oś → koniec odgałęzienia: $m mm '
                                      '(B16.9, DN$dn×$branch)',
                                  'M — centre → branch end: $m mm '
                                      '(B16.9, DN$dn×$branch)')
                              : _tr(
                                  'Brak M dla DN$dn×$branch w tabeli B16.9 — '
                                      'odgałęzienie nie będzie odjęte, '
                                      'dopóki nie wpiszesz go wierszem '
                                      '„Trójnik (CTE)” w oknie wymiaru.',
                                  'No M for DN$dn×$branch in the B16.9 table '
                                      '— the branch is not deducted until '
                                      'you type it as a “Trójnik (CTE)” row '
                                      'in the dimension window.'),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: (reducing && m == null)
                              ? cs.error
                              : cs.onSurface),
                    ),
                    const SizedBox(height: 14),
                    Row(children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48)),
                        onPressed: () => Navigator.pop(sheetCtx, 'rotate'),
                        icon: const Icon(Icons.rotate_right),
                        label: Text(_tr('Obróć', 'Rotate')),
                      ),
                      const Spacer(),
                      TextButton(
                        style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48)),
                        onPressed: () => Navigator.pop(sheetCtx),
                        child: Text(_tr('Anuluj', 'Cancel')),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48)),
                        onPressed: () => Navigator.pop(sheetCtx, 'save'),
                        child: Text(_tr('Zapisz', 'Save')),
                      ),
                    ]),
                  ],
                ),
              ),
            );
          }),
        ),
      );
      if (!mounted || action == null) return;
      final current = _items[idx];
      if (current is! _Comp) return;
      _push();
      if (action == 'rotate') {
        _mutate(() => _items[idx] = current.rotate());
        return;
      }
      final typed = parseDecimal(cteCtrl.text);
      final table = TakeoutCatalog.tee[dn];
      final cte = (typed == null || typed <= 0) ? null : typed.round();
      _mutate(() => _items[idx] = current.withTeeSpec(
            dn: dn,
            dnBranch: branch,
            // Only a number that differs from the table is the fitter's own;
            // the table value stays implicit so a DN change refills it.
            cte: (cte == null || cte == table) ? null : cte,
          ));
    } finally {
      cteCtrl.dispose();
    }
  }

  /// Sheet that lets the user set DN + elbow subtype + CTE on a single
  /// elbow component. CTE auto-fills from the standard ASME table whenever
  /// DN or subtype changes, but stays user-editable for non-standard parts.
  Future<void> _editElbowSpec(int idx) async {
    final comp = _items[idx] as _Comp;
    final outlet = _terminalOutlet(comp.pos);
    int dn = comp.dn ?? 50;
    _ElbowSubtype subtype = comp.elbowSubtype ??
        (comp.t == _Tool.elbow45 ? _ElbowSubtype.lr45 : _ElbowSubtype.lr90);
    // Pre-fill priority: (1) value already on this elbow, (2) per-drawing
    // (_Tool, DN) cache so the fitter only types CTE once per size, (3)
    // standard ASME table value. Saves a typing pass on prefab jobs that
    // have a dozen DN50 LR 90 elbows.
    final initialCte =
        comp.cteMm ?? (comp.shortRadius ? null : _recallCompDim(comp.dimensionTool, dn)) ?? _stdCte(dn, subtype);
    var cteText = initialCte > 0 ? '$initialCte' : '';

    void refillCte() {
      final value = _stdCte(dn, subtype);
      cteText = value > 0 ? '$value' : '';
    }

    final saved = await showOwnerBoundBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetCtx).viewInsets.bottom,
          ),
          child: StatefulBuilder(
            builder: (sheetCtx, setLocal) {
              final cs = Theme.of(sheetCtx).colorScheme;
              final row = elbowTakeoutForDn(dn);
              String sizeLabel(int value) {
                final spec = elbowTakeoutForDn(value);
                return spec == null ? 'DN$value' : 'DN$value  ·  ${spec.nps}"';
              }
              return SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _tr('Specyfikacja kolanka', 'Elbow spec'),
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          color: cs.onSurface),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _tr(
                        'CTE = wymiar od osi kolanka do czoła. Odejmowany od ISO rury dotykającej kolanka.',
                        'CTE = centre-to-end. Auto-deducted from any pipe touching this elbow.',
                      ),
                      style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                          height: 1.4),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_tr('DN (rozmiar)', 'DN (size)'),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: cs.onSurfaceVariant)),
                              DropdownButton<int>(
                                isExpanded: true,
                                value: dn,
                                items: <int>{
                                  for (final entry in kElbowTakeouts) entry.dn,
                                  dn,
                                }
                                    .map((d) => DropdownMenuItem(
                                          value: d,
                                          child: Text(sizeLabel(d)),
                                        ))
                                    .toList(),
                                onChanged: (v) {
                                  if (v == null) return;
                                  setLocal(() {
                                    dn = v;
                                    refillCte();
                                  });
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_tr('Typ', 'Type'),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: cs.onSurfaceVariant)),
                              DropdownButton<_ElbowSubtype>(
                                isExpanded: true,
                                value: subtype,
                                items: _ElbowSubtype.values
                                    .where((s) => outlet == null ||
                                        s == _ElbowSubtype.lr90 || s == _ElbowSubtype.sr90)
                                    .map((s) => DropdownMenuItem(
                                          value: s,
                                          child: Text(s.label),
                                        ))
                                    .toList(),
                                onChanged: (v) {
                                  if (v == null) return;
                                  setLocal(() {
                                    subtype = v;
                                    refillCte();
                                  });
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: ValueKey((dn, subtype)),
                      initialValue: cteText,
                      onChanged: (value) => cteText = value,
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: numberInputFormatters(decimal: false),
                      decoration: InputDecoration(
                        labelText: _tr('CTE — oś do czoła', 'CTE — centre to end'),
                        helperMaxLines: 5,
                        helperText: _stdCte(dn, subtype) <= 0
                            ? _tr(
                                'Brak wartości normowej B16.9 dla DN$dn ${subtype.label} — wpisz wymiar z karty kształtki',
                                'No ASME B16.9 value for DN$dn ${subtype.label} — enter the fitting\'s own dimension',
                              )
                            : _tr(
                                'Standard ASME: ${_stdCte(dn, subtype)} mm dla DN$dn ${subtype.label}',
                                'ASME standard: ${_stdCte(dn, subtype)} mm for DN$dn ${subtype.label}',
                              ),
                        suffixText: 'mm',
                      ),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        row == null ? 'DN$dn · ${subtype.label}' : '${row.nps}" · ${subtype.label}',
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton.icon(
                          onPressed: () => Navigator.pop(sheetCtx, false),
                          icon: const Icon(Icons.rotate_left),
                          label: Text(outlet == null
                              ? _tr('Obróć (60°)', 'Rotate (60°)')
                              : _tr('Obróć wylot', 'Turn outlet')),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(sheetCtx, null),
                              child: Text(_tr('Anuluj', 'Cancel')),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              onPressed: () => Navigator.pop(sheetCtx, true),
                              child: const Text('OK'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );

    if (!mounted || saved == null || _sessionFrozen ||
        idx >= _items.length || !identical(comp, _items[idx])) {
      return;
    }
    _push();
    if (saved == false) {
      if (outlet == null) {
        _mutate(() => _items[idx] = comp.rotate());
      } else {
        // Keep the connected leg fixed. Skip both directions along its axis.
        final inlet = comp.dir == outlet ? comp.dir2! : comp.dir;
        var next = (outlet + 1) % 6;
        if (next % 3 == inlet % 3) next = (next + 1) % 6;
        _mutate(() => _items[idx] = _Comp(comp.pos, comp.t,
            dir: inlet, dir2: next, label: comp.label, dn: comp.dn,
            scanRef: comp.scanRef,
            elbowSubtype: comp.elbowSubtype, cteMm: comp.cteMm));
      }
      return;
    }
    final cteParsed = int.tryParse(cteText.trim());
    if (cteParsed != null && (subtype == _ElbowSubtype.lr90 || subtype == _ElbowSubtype.lr45)) {
      _rememberCompDim(subtype.tool, dn, cteParsed);
    }
    _mutate(() => _items[idx] = comp.withElbowSpec(
          dn: dn,
          subtype: subtype,
          cte: cteParsed != null && cteParsed > 0 ? cteParsed : null,
        ));
  }

  /// Reducer face-to-face defaults pulled from ASME B16.9 concentric reducer
  /// table (typical, NPS 1/2 → 12). Default-fills the length field so the
  /// monter doesn't type it on every placement.
  static const Map<int, int> _reducerLenDefault = {
    15: 38, 20: 38, 25: 51, 32: 51, 40: 64, 50: 76, 65: 89,
    80: 89, 100: 102, 150: 140, 200: 152, 250: 178, 300: 203,
  };

  Future<({int dnIn, int dnOut, int physicalLengthMm, String label, bool rotate})?>
      _askReducerSpec({_Comp? existing, int? large, int? small,
          String? inletLabel, String? outletLabel}) async {
    int from = existing?.dn ?? large ?? 100;
    int to = existing?.dnOut ?? small ?? 50;
    final sizes = {..._reducerLenDefault.keys, from, to}.toList()..sort();
    final previous = existing?.label ?? '';
    int eccentric = previous.endsWith('ECC↑') ? 1 : previous.endsWith('ECC↓') ? 2 : 0;
    var length = (existing?.physicalLengthMm ?? _reducerLenDefault[from])?.toString() ?? '';
    bool customLength = existing?.physicalLengthMm != null;
    bool validLength() => (int.tryParse(length) ?? 0) > 0 && length.length <= 4;
    bool valid() => from > to && to > 0 && validLength();
    final saved = await showOwnerBoundBottomSheet<bool>(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        isScrollControlled: true,
        builder: (bctx) {
          final cs = Theme.of(bctx).colorScheme;
          return StatefulBuilder(
            builder: (bctx, setLocal) => SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: 16 + MediaQuery.of(bctx).viewInsets.bottom,
                ),
                child: SingleChildScrollView(child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_tr('Specyfikacja redukcji', 'Reducer spec'),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface)),
                    if (large != null && small != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(_tr(
                            'DN i kierunek z sąsiednich rur. Sprawdź na rysunku oba wymiary do czół redukcji.',
                            'Sizes and direction from adjacent pipes. Check both face measurements on the drawing.'),
                            style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                      ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(inletLabel == null
                                ? _tr('z (większy)', 'from (larger)')
                                : _tr('$inletLabel · większe DN', '$inletLabel · larger DN'),
                                style: TextStyle(
                                    fontSize: 10,
                                    color: cs.onSurfaceVariant)),
                            DropdownButton<int>(
                              isExpanded: true,
                              key: const ValueKey('iso-reducer-large'),
                              value: from,
                              items: sizes
                                  .map((d) => DropdownMenuItem(
                                      value: d, child: Text('DN$d')))
                                  .toList(),
                              onChanged: (v) {
                                if (v == null) return;
                                setLocal(() {
                                  from = v;
                                  if (!customLength) {
                                    length = _reducerLenDefault[v]?.toString() ?? '';
                                  }
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Icon(Icons.arrow_forward, color: cs.primary, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(outletLabel == null
                                ? _tr('do (mniejszy)', 'to (smaller)')
                                : _tr('$outletLabel · mniejsze DN', '$outletLabel · smaller DN'),
                                style: TextStyle(
                                    fontSize: 10,
                                    color: cs.onSurfaceVariant)),
                            DropdownButton<int>(
                              isExpanded: true,
                              key: const ValueKey('iso-reducer-small'),
                              value: to,
                              items: sizes
                                  .map((d) => DropdownMenuItem(
                                      value: d, child: Text('DN$d')))
                                  .toList(),
                              onChanged: (v) {
                                if (v != null) setLocal(() => to = v);
                              },
                            ),
                          ],
                        ),
                      ),
                    ]),
                    if (to >= from)
                      Text(_tr('Drugie DN musi być mniejsze od pierwszego.',
                               'The second DN must be smaller than the first.'),
                          style: TextStyle(color: cs.error)),
                    const SizedBox(height: 12),
                    Text(_tr('Długość redukcji (mm)', 'Reducer length (mm)'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    TextFormField(
                      key: ValueKey(from),
                      initialValue: length,
                      onChanged: (v) => setLocal(() {
                        customLength = true;
                        length = v;
                      }),
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: _tr('np. 76', 'e.g. 76'),
                        errorText: !validLength()
                            ? _tr('Wpisz 1–9999 mm', 'Enter 1–9999 mm') : null,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(_tr(
                        'Sprawdź długość między czołami dla wybranych DN.',
                        'Check the face-to-face length for these sizes.'),
                        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
                    const SizedBox(height: 12),
                    Text(_tr('Typ', 'Type'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final (id, name) in [
                          _tr('Koncentryczna', 'Concentric'),
                          _tr('Płaska góra', 'Flat top'),
                          _tr('Płaski dół', 'Flat bottom'),
                        ].indexed)
                          ChoiceChip(
                            label: Text(name),
                            selected: eccentric == id,
                            onSelected: (_) => setLocal(() => eccentric = id),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      children: [
                        if (existing != null)
                          TextButton.icon(
                            onPressed: valid() ? () => Navigator.pop(bctx, false) : null,
                            icon: const Icon(Icons.rotate_left),
                            label: Text(_tr('Obróć (60°)', 'Rotate (60°)')),
                          ),
                        TextButton(
                          onPressed: () => Navigator.pop(bctx),
                          child: Text(_tr('Anuluj', 'Cancel')),
                        ),
                        FilledButton(
                          key: const ValueKey('iso-reducer-save'),
                          onPressed: valid() ? () => Navigator.pop(bctx, true) : null,
                          child: Text(_tr('Zapisz', 'Save')),
                        ),
                      ],
                    ),
                  ],
                )),
              ),
            ),
          );
        },
      );
    if (saved == null) return null;
    final mm = int.tryParse(length) ?? 0;
    final suffix = switch (eccentric) {
      1 => ' · ECC↑',
      2 => ' · ECC↓',
      _ => '',
    };
    return (
      dnIn: from,
      dnOut: to,
      physicalLengthMm: mm,
      label: 'DN$from→DN$to · $mm mm$suffix',
      rotate: !saved,
    );
  }

  static const List<int> _dnChoices = kIsoNotebookDnChoices;

  Future<({int dn, int physicalLengthMm, EndConnection type})?> _askFlangeSpec({
    required _Tool kind,
  }) async {
    int dn = 50;
    EndConnection type =
        kind == _Tool.blindFlange ? EndConnection.slipOn : EndConnection.weldNeck;
    // Tracks the value the table last wrote into the field. A fitter who
    // typed their own number keeps it when they change DN or end type; an
    // untouched field follows the table. Without this the type chips either
    // clobbered manual input or (as before) did nothing at all.
    String lastAutoLen = '';
    final lenCtrl = TextEditingController();
    void applyTableLen() {
      final v = isoFlangeAxialLengthMm(dn: dn, type: type);
      final next = v?.toString() ?? '';
      if (lenCtrl.text.trim().isEmpty || lenCtrl.text == lastAutoLen) {
        lenCtrl.text = next;
        lastAutoLen = next;
      }
    }

    applyTableLen();
    try {
      return await showOwnerBoundBottomSheet<
          ({int dn, int physicalLengthMm, EndConnection type})>(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        isScrollControlled: true,
        builder: (bctx) {
          final cs = Theme.of(bctx).colorScheme;
          return StatefulBuilder(
            builder: (bctx, setLocal) => SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: 16 + MediaQuery.of(bctx).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      kind == _Tool.blindFlange
                          ? _tr('Kołnierz ślepy', 'Blind flange')
                          : _tr('Kołnierz', 'Flange'),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface),
                    ),
                    const SizedBox(height: 8),
                    Text(_tr('Średnica nominalna', 'Nominal diameter'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    DropdownButton<int>(
                      isExpanded: true,
                      value: dn,
                      items: _dnChoices
                          .map((d) => DropdownMenuItem(
                              value: d, child: Text('DN$d')))
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setLocal(() {
                          dn = v;
                          applyTableLen();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Text(_tr('Typ połączenia', 'Connection type'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in [
                          EndConnection.weldNeck,
                          EndConnection.slipOn,
                          EndConnection.socketWeld,
                          EndConnection.threaded,
                          EndConnection.lapJoint,
                        ])
                          ChoiceChip(
                            label: Text(t.code,
                                style: const TextStyle(fontSize: 11)),
                            selected: t == type,
                            // Changing WN↔SO changes WHICH B16.5 column
                            // applies (Y vs C), so the length field has to
                            // follow. Before this it never moved, and a WN
                            // flange silently kept the 24 mm disc thickness.
                            onSelected: (_) => setLocal(() {
                              type = t;
                              applyTableLen();
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // "Długość czoła" read like "thickness of the raised
                    // face" and hid the WN/SO difference. Name the dimension
                    // that is actually subtracted from the ISO.
                    Text(
                        type == EndConnection.weldNeck
                            ? _tr('Długość kołnierza po osi (Y)',
                                'Flange length along the axis (Y)')
                            : _tr('Długość kołnierza po osi (grubość tarczy C)',
                                'Flange length along the axis (disc thickness C)'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    TextField(
                      controller: lenCtrl,
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: type == EndConnection.weldNeck
                            ? _tr('np. 76', 'e.g. 76')
                            : _tr('np. 24', 'e.g. 24'),
                        helperText: type == EndConnection.weldNeck
                            ? _tr(
                                'Zakres 1–9999 mm. ASME B16.5 kol. Y (długość przez piastę) — popraw jeśli inna klasa.',
                                'Range 1–9999 mm. ASME B16.5 col. Y (length through hub) — adjust for other classes.')
                            : _tr(
                                'Zakres 1–9999 mm. ASME B16.5 kol. C (grubość tarczy) — popraw jeśli inna klasa.',
                                'Range 1–9999 mm. ASME B16.5 col. C (disc thickness) — adjust for other classes.'),
                        helperMaxLines: 2,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(bctx, null),
                          child: Text(_tr('Anuluj', 'Cancel')),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            final raw = lenCtrl.text.trim();
                            final len = int.tryParse(raw);
                            // Generic "1–9999 mm" told the fitter what was
                            // wrong but not which mistake they made. Split
                            // the three real cases — empty / non-numeric /
                            // out-of-range — and remind them of the ASME
                            // default so they can just press it and move on.
                            String? lenError;
                            if (raw.isEmpty) {
                              // Quote the column that matches the selected
                              // end type — quoting C at a WN flange is what
                              // produced the 52 mm error in the first place.
                              final tableVal =
                                  isoFlangeAxialLengthMm(dn: dn, type: type);
                              lenError = tableVal == null
                                  ? _tr(
                                      'Brak wartości tablicowej dla DN$dn ${type.code} — wpisz długość z karty katalogowej.',
                                      'No table value for DN$dn ${type.code} — enter the length from the datasheet.')
                                  : _tr(
                                      'Wpisz długość kołnierza po osi. Wg ASME B16.5 dla DN$dn ${type.code}: $tableVal mm.',
                                      'Enter the flange length along the axis. ASME B16.5 for DN$dn ${type.code}: $tableVal mm.');
                            } else if (len == null) {
                              lenError = _tr(
                                  'Same cyfry — bez jednostek ani kropek.',
                                  'Digits only — no units or decimal points.');
                            } else if (len <= 0) {
                              lenError = _tr(
                                  'Długość musi być większa od zera.',
                                  'Length must be greater than zero.');
                            } else if (len > 9999) {
                              lenError = _tr(
                                  'Maksymalnie 9999 mm — sprawdź, czy nie podałeś średnicy zamiast długości.',
                                  'Max 9999 mm — check you did not enter the diameter instead of the length.');
                            }
                            if (lenError != null) {
                              ScaffoldMessenger.of(bctx)
                                ..clearSnackBars()
                                ..showSnackBar(SnackBar(
                                  content: Text(lenError),
                                  behavior: SnackBarBehavior.floating,
                                  duration: const Duration(seconds: 3),
                                ));
                              return;
                            }
                            Navigator.pop(bctx, (
                              dn: dn,
                              physicalLengthMm: len!,
                              type: type,
                            ));
                          },
                          child: const Text('OK'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } finally {
      lenCtrl.dispose();
    }
  }

  Future<({
    int dn,
    int physicalLengthMm,
    EndConnection endA,
    EndConnection endB,
  })?> _askValveSpec({required _Tool kind}) async {
    int dn = 50;
    EndConnection endA = EndConnection.buttWeld;
    EndConnection endB = EndConnection.buttWeld;
    // Per-kind table (see [isoValveFaceToFaceMm]). When the kind/DN pair has
    // no tabulated value the field stays EMPTY on purpose: the old code fell
    // back to 178 mm — the DN50 gate length — for every uncovered size, which
    // is a wrong number wearing the costume of a default.
    String lastAutoLen = '';
    final lenCtrl = TextEditingController();
    void applyTableLen() {
      final v = isoValveFaceToFaceMm(kind.name, dn);
      final next = v?.toString() ?? '';
      if (lenCtrl.text.trim().isEmpty || lenCtrl.text == lastAutoLen) {
        lenCtrl.text = next;
        lastAutoLen = next;
      }
    }

    applyTableLen();
    try {
      return await showOwnerBoundBottomSheet<({
        int dn,
        int physicalLengthMm,
        EndConnection endA,
        EndConnection endB,
      })>(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        isScrollControlled: true,
        builder: (bctx) {
          final cs = Theme.of(bctx).colorScheme;
          return StatefulBuilder(
            builder: (bctx, setLocal) => SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: 16 + MediaQuery.of(bctx).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(compName(kind, _isPl),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface)),
                    const SizedBox(height: 8),
                    Text(_tr('Średnica nominalna', 'Nominal diameter'),
                        style: TextStyle(
                            fontSize: 10, color: cs.onSurfaceVariant)),
                    DropdownButton<int>(
                      isExpanded: true,
                      value: dn,
                      items: _dnChoices
                          .map((d) => DropdownMenuItem(
                              value: d, child: Text('DN$d')))
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setLocal(() {
                          dn = v;
                          applyTableLen();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Text(_tr('Długość face-to-face (mm)',
                        'Face-to-face length (mm)'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    TextField(
                      controller: lenCtrl,
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        isDense: true,
                        // Name the source per valve kind — "B16.10 cl.150"
                        // was printed under a butterfly valve too, which is
                        // wafer-style and not in B16.10 at all.
                        helperText: isoValveFaceToFaceMm(kind.name, dn) == null
                            ? _tr(
                                'Brak wartości tablicowej dla DN$dn — wpisz z karty katalogowej.',
                                'No table value for DN$dn — enter it from the datasheet.')
                            : kind == _Tool.butterflyValve
                                ? _tr(
                                    'Zakres 1-9999 mm. Korpus wafer kl.150 — zawór siedzi MIĘDZY kołnierzami.',
                                    'Range 1-9999 mm. Wafer body cl.150 — the valve sits BETWEEN the flanges.')
                                : _tr(
                                    'Zakres 1-9999 mm. Domyślnie B16.10 kl. 150.',
                                    'Range 1-9999 mm. Default B16.10 cl. 150.'),
                        helperMaxLines: 2,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(_tr('Końcówka lewa', 'Left end'),
                        style: TextStyle(
                            fontSize: 10, color: cs.onSurfaceVariant)),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in [
                          EndConnection.buttWeld,
                          EndConnection.socketWeld,
                          EndConnection.threaded,
                          EndConnection.weldNeck,
                        ])
                          ChoiceChip(
                            label: Text(t.code,
                                style: const TextStyle(fontSize: 11)),
                            selected: t == endA,
                            onSelected: (_) => setLocal(() => endA = t),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(_tr('Końcówka prawa', 'Right end'),
                        style: TextStyle(
                            fontSize: 10, color: cs.onSurfaceVariant)),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in [
                          EndConnection.buttWeld,
                          EndConnection.socketWeld,
                          EndConnection.threaded,
                          EndConnection.weldNeck,
                        ])
                          ChoiceChip(
                            label: Text(t.code,
                                style: const TextStyle(fontSize: 11)),
                            selected: t == endB,
                            onSelected: (_) => setLocal(() => endB = t),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(bctx, null),
                          child: Text(_tr('Anuluj', 'Cancel')),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            final len = int.tryParse(lenCtrl.text.trim());
                            if (len == null || len <= 0) {
                              // The field can now legitimately open EMPTY
                              // (kind/DN outside the tables), so a silent
                              // no-op OK would look like a frozen button.
                              ScaffoldMessenger.of(bctx)
                                ..clearSnackBars()
                                ..showSnackBar(SnackBar(
                                  content: Text(_tr(
                                    'Wpisz długość face-to-face zaworu (mm).',
                                    'Enter the valve face-to-face length (mm).',
                                  )),
                                  behavior: SnackBarBehavior.floating,
                                  duration: const Duration(seconds: 3),
                                ));
                              return;
                            }
                            Navigator.pop(bctx, (
                              dn: dn,
                              physicalLengthMm: len,
                              endA: endA,
                              endB: endB,
                            ));
                          },
                          child: const Text('OK'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } finally {
      lenCtrl.dispose();
    }
  }

  Future<({int dn, int physicalLengthMm})?> _askCapSpec() async {
    int dn = 50;
    final lenCtrl =
        TextEditingController(text: '${TakeoutCatalog.cap[dn] ?? 35}');
    try {
      return await showOwnerBoundBottomSheet<({int dn, int physicalLengthMm})>(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        isScrollControlled: true,
        builder: (bctx) {
          final cs = Theme.of(bctx).colorScheme;
          return StatefulBuilder(
            builder: (bctx, setLocal) => SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: 16 + MediaQuery.of(bctx).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_tr('Zaślepka', 'Cap'),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface)),
                    const SizedBox(height: 8),
                    Text(_tr('Średnica nominalna', 'Nominal diameter'),
                        style: TextStyle(
                            fontSize: 10, color: cs.onSurfaceVariant)),
                    DropdownButton<int>(
                      isExpanded: true,
                      value: dn,
                      items: _dnChoices
                          .map((d) => DropdownMenuItem(
                              value: d, child: Text('DN$d')))
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setLocal(() {
                          dn = v;
                          lenCtrl.text = '${TakeoutCatalog.cap[v] ?? 35}';
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Text(_tr('Długość czoła (mm)', 'Face length (mm)'),
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    TextField(
                      controller: lenCtrl,
                      keyboardType: numberKeyboard(decimal: false),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        isDense: true,
                        helperText: _tr(
                            'Zakres 1–9999 mm. Domyślne z B16.9.',
                            'Range 1–9999 mm. Defaults from B16.9.'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(bctx, null),
                          child: Text(_tr('Anuluj', 'Cancel')),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            final len = int.tryParse(lenCtrl.text.trim());
                            if (len == null || len <= 0) return;
                            Navigator.pop(bctx,
                                (dn: dn, physicalLengthMm: len));
                          },
                          child: const Text('OK'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } finally {
      lenCtrl.dispose();
    }
  }

  bool get _isPl => context.language == AppLanguage.pl;

  // ── ASME catalog picker (DN → component) ────────────────────────────────
  /// Two-step picker: first DN, then component type. Returns a [TakeoutEntry]
  /// with the standard CTE/FTF value so the user doesn't have to look up
  /// tables. The chosen DN sticks for the rest of the cut-calc session via
  /// [_lastCatalogDn] (so common DN=100 jobs don't need re-picking).
  int _lastCatalogDn = 50;

  /// (_Tool, DN) → CTE / physicalLengthMm cache for THIS drawing.
  /// Every time the fitter enters a CTE for an elbow DN50, every subsequent
  /// elbow DN50 placed in the same session auto-fills with that value. Same
  /// for physical components (reducer 76, valve 178…). Drops the "type the
  /// same number for every elbow" friction — a real prefab job has dozens of
  /// DN50 LR 90 elbows and the take-out is the same for all of them.
  final Map<(_Tool, int), int> _compDimCache = {};

  /// Last DN actually entered for each component class — so an auto-inserted
  /// elbow can pre-apply the cached spec for that DN. Without this we'd
  /// know the elbow has cached values but not which DN to look up.
  final Map<_Tool, int> _lastDnByTool = {};

  void _rememberCompDim(_Tool t, int dn, int value) {
    if (dn <= 0 || value <= 0) return;
    _compDimCache[(t, dn)] = value;
    _lastDnByTool[t] = dn;
  }

  int? _recallCompDim(_Tool t, int dn) {
    final automatic = _compDimCache[(t, dn)];
    if (automatic == null) return null;
    // Two custom take-outs of the same size do not define a safe default.
    if (t == _Tool.elbow90 || t == _Tool.elbow45) {
      for (final c in _comps) {
        if (c.dimensionTool == t && c.dn == dn && !c.shortRadius &&
            c.hasElbowDimension && c.cteMm != automatic) {
          return null;
        }
      }
    }
    return automatic;
  }

  /// Returns the cached (DN, CTE) for [t] using the last DN the fitter
  /// typed — null if no value has been entered for this tool class yet.
  ({int dn, int value})? _autoFillFor(_Tool t) {
    final dn = _lastDnByTool[t];
    if (dn == null) return null;
    final v = _recallCompDim(t, dn);
    if (v == null) return null;
    return (dn: dn, value: v);
  }

  Future<TakeoutEntry?> _pickFromCatalog(BuildContext outer) async {
    final dn = await showOwnerBoundBottomSheet<int>(
      context: outer,
      backgroundColor: Theme.of(outer).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (bctx) {
        final cs = Theme.of(bctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_tr('Wybierz DN', 'Pick DN'),
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: cs.onSurface)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final d in TakeoutCatalog.dns)
                      ChoiceChip(
                        label: Text(TakeoutCatalog.dnLabel(d),
                            style: const TextStyle(fontSize: 12)),
                        selected: d == _lastCatalogDn,
                        onSelected: (_) => Navigator.pop(bctx, d),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (dn == null || !mounted) return null;
    _lastCatalogDn = dn;

    if (!outer.mounted) return null;
    final entries = TakeoutCatalog.entriesForDn(dn);
    return showOwnerBoundBottomSheet<TakeoutEntry>(
      context: outer,
      backgroundColor: Theme.of(outer).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      isScrollControlled: true,
      builder: (bctx) {
        final cs = Theme.of(bctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _tr('Komponent dla ${TakeoutCatalog.dnLabel(dn)}',
                      'Component for ${TakeoutCatalog.dnLabel(dn)}'),
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: cs.onSurface),
                ),
                const SizedBox(height: 4),
                Text(
                  _tr('Wartości wg ASME B16.5 / B16.9 / B16.10',
                      'Values per ASME B16.5 / B16.9 / B16.10'),
                  style: TextStyle(
                    fontSize: 10,
                    color: cs.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final e in entries)
                          ListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            title: Text(e.name,
                                style: const TextStyle(fontSize: 13)),
                            // ASME catalogue values originate in inches — show
                            // the inch equivalent so a fitter cross-checking an
                            // imperial spool drawing doesn't have to convert.
                            trailing: Text(
                                '${e.mm} mm  (${(e.mm / 25.4).toStringAsFixed(2)}")',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  color: cs.tertiary,
                                )),
                            onTap: () => Navigator.pop(bctx, e),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _editName() async {
    final name = await showIsoSketchNameDialog(context, current: _projectName);
    if (mounted && name != null && name != _projectName) {
      _push();
      _mutate(() => _projectName = name);
    }
  }

  /// "Szczelina spoiny": the sketch's root gap. Part of the drawing (it
  /// changes every CUT), so it arms the autosave like any edit.
  Future<void> _editGap() async {
    final v = await showSketchGapDialog(context, current: _gapMm);
    if (v == null || !mounted || (v - _gapMm).abs() < 1e-9) return;
    _push();
    _mutate(() => _gapMm = v);
  }

  SketchProjectPlan _planCuts(List<_Seg> pipes) => planProjectFromSketch(
    pipes: pipes, components: _comps.toList(growable: false), gapMm: _gapMm, tol: _s * 0.45,
  );

  IsoCutSource _cutSource(IsoDrawingRecord record, List<_Seg> pipes) {
    final components = _comps.toList(growable: false);
    final tolerance = _s * .45;
    return IsoCutSource(record, [
      for (final pipe in pipes) [
        _encodeItem(pipe),
        for (final part in components)
          if ((part.pos - pipe.a).distance <= tolerance ||
              (part.pos - pipe.b).distance <= tolerance)
            _encodeItem(part),
      ],
    ]);
  }

  /// "Utwórz projekt CUT": the dimensioned pipes of the sketch become the
  /// segments of a new project (see sketch_to_project.dart), with exactly the
  /// CUTs shown here; then the project opens.
  Future<void> _createProjectFromSketch() async {
    final projectId = await _ensureSketchCutProject();
    if (projectId == null || !mounted || _sessionFrozen) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => FitterScreen(projectId: projectId),
    ));
  }

  /// Reuse the linked CUT project when the sketch has not changed; otherwise
  /// create one through the same dialog as „Utwórz projekt CUT”.
  Future<String?> _ensureSketchCutProject() async {
    final pipes = _pipes;
    if (pipes.isEmpty) {
      _snack(_tr('Na szkicu nie ma rur.', 'There are no pipes on the sketch.'));
      return null;
    }
    final version = _version;
    if (_hasCutBatch) {
      try {
        final owner = await _drawingOwner;
        if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) {
          return null;
        }
        if (!await _flushSave()) return null;
        if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) {
          return null;
        }
        final saved = _savedDrawing;
        if (saved != null && saved.id == _drawingId) {
          final linked =
              await _cutSource(saved, pipes).load(() => _planCuts(pipes), owner: owner);
          if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) {
            return null;
          }
          if (linked != null && !linked.changed) return linked.project.id;
        }
      } catch (_) {
        // Fall through to a new project — a stale link must not block handover.
      }
    }
    final plan = _planCuts(pipes);
    if (plan.segments.isEmpty) {
      _snack(_tr(
        'Żadna rura nie ma jeszcze wymiaru do listy cięć.',
        'No pipe has a cut-list dimension yet.',
      ));
      return null;
    }
    final settings = await showSketchProjectDialog(context,
        plan: plan, sketchName: _projectName);
    if (settings == null || !mounted || _sessionFrozen || version != _version) {
      return null;
    }
    final String projectId;
    try {
      final owner = await _drawingOwner;
      if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) {
        return null;
      }
      if (!_drawingStored) _markEdited();
      if (!await _flushSave()) return null;
      if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) {
        return null;
      }
      final saved = _savedDrawing;
      if (saved == null || saved.id != _drawingId) {
        throw StateError('Missing source sketch');
      }
      projectId = await createProjectFromSketch(plan, settings,
          source: _cutSource(saved, pipes),
          projectDao: ProjectDao(captureOwner: () => _drawingOwner));
      if (mounted && saved.id == _drawingId) {
        setState(() {
          _hasCutBatch = true;
          _locatedProgress = null;
        });
      }
      if (!mounted || !owner.isCurrent || _sessionFrozen) return null;
    } catch (e) {
      debugPrint('ISO notebook: creating the project failed (${e.runtimeType})');
      if (mounted && !_sessionFrozen) {
        _snack(_tr(
          'Nie udało się utworzyć projektu. Nic nie zapisano. Spróbuj ponownie.',
          'Could not create the project. Nothing was saved. Try again.',
        ));
      }
      return null;
    }
    final coverage = plan.coverage;
    _snack(coverage.partial
        ? _tr('Zapisano ${coverage.fraction} odcinków. Pominięto ${coverage.missing}.',
            'Saved ${coverage.fraction} runs. Omitted ${coverage.missing}.')
        : _tr('Utworzono projekt: ${plan.segments.length} segm.',
            'Project created: ${plan.segments.length} segments.'));
    return projectId;
  }

  Future<void> _handoverSketch({required bool toJournal}) async {
    final projectId = await _ensureSketchCutProject();
    if (projectId == null || !mounted || _sessionFrozen) return;
    if (toJournal) {
      await openCutJournalHandover(context, projectId: projectId);
    } else {
      await openCutQuoteHandover(context, projectId: projectId);
    }
  }

  // ── summary / BOM ───────────────────────────────────────────────────────────
  List<_Seg> get _pipes =>
      _items.whereType<_Seg>().where((s) => s.t == _Tool.pipe).toList();

  /// Components of the drawing, as the shared CUT formula reads them.
  Iterable<_Comp> get _comps => _items.whereType<_Comp>();

  /// THE cut length of [seg], in millimetres — the single number the drawing,
  /// the title block, the cut list, the BOM, the PDF and a CUT project created
  /// from this sketch all use.
  ///
  /// A manufacturing length for this saved segment, once its dimensions and
  /// fittings have been checked for the cut list.
  double _resolvedCut(_Seg seg) {
    final row = _checkedCuts[seg];
    return row == null || row.issue != null ? double.nan : row.breakdown!.cutMm;
  }

  /// Take-outs, weld gaps and hand-entered deductions for a pipe.
  SketchCutBreakdown? _breakdown(_Seg seg) => sketchCutBreakdown(seg, _comps,
      tol: _s * 0.45, gapMm: _gapMm, pipes: _pipes);

  _CheckedPipe _checkPipe(_Seg pipe, List<_Comp> components, List<_Seg> pipes) {
    final tol = _s * .45;
    final breakdown = sketchCutBreakdown(pipe, components, tol: tol, gapMm: _gapMm, pipes: pipes);
    return (issue: sketchCutIssue(pipe, components, breakdown, tol: tol), breakdown: breakdown);
  }

  int _readingVersion = -1;
  Set<int> _backwards = const {};

  // Direction captions follow the same walk as CUT, but A/B, dimensions,
  // slope, flow arrows and the user's drawing always stay as recorded.
  Set<int> get _reversedForReading {
    if (_readingVersion != _version) {
      _backwards = sketchReversedTeeIndices(
          _pipes, _comps.toList(growable: false), _s * .45);
      _readingVersion = _version;
    }
    return _backwards;
  }

  // Use exactly the sizes already resolved for CUT. A reducer's large
  // side is not necessarily the first side visited in drawing order.
  Map<_Seg, int> get _displayedDn {
    final sizes = <_Seg,int>{};
    for (final entry in _checkedCuts.entries) {
      final size = entry.value.breakdown?.size;
      if (size?.issue == null && size?.dn != null) {
        sizes[entry.key] = size!.dn!;
      }
    }
    return sizes.values.toSet().length > 1 ? sizes : const {};
  }

  int _checkedCutVersion = -1;
  Map<_Seg, _CheckedPipe> _checkedCutRows = {};

  // Each edit, undo and drawing load increments _version. Pan and zoom can
  // reuse the same manufacturing checks as the clipboard and printed sheet.
  Map<_Seg, _CheckedPipe> get _checkedCuts {
    if (_checkedCutVersion == _version) return _checkedCutRows;
    final pipes = _pipes;
    final components = _comps.toList(growable: false);
    final rows = {for (final pipe in pipes) pipe: _checkPipe(pipe, components, pipes)};
    _checkedCutRows = rows;
    _checkedCutVersion = _version;
    return _checkedCutRows;
  }

  // Show the actual endpoint deductions used by CUT. Never substitute the
  // nominal reach for a face stop or duplicate a hand-entered deduction.
  String? _cutEnds(_Seg pipe, SketchCutBreakdown b) {
    if (b.manualDeductMm != 0 || b.midPhysicalMm != 0 ||
        b.axial.claimedByHand.isNotEmpty || b.axial.oletHeaderEnds.isNotEmpty) {
      return null;
    }
    String? describe(Offset point, double amount) {
      final parts = _comps.where((c) => (c.pos - point).distance < _s * .45 &&
          (_isAxialTool(c.t) || sketchIsPhysicalTool(c.t.name))).toList();
      if (parts.isEmpty && amount == 0) return _tr('Koniec rury', 'Pipe end');
      if (parts.length != 1) return null;
      final name = compName(parts.single.t, _isPl);
      return amount > 0 ? name : '$name ${_tr("(czoło)", "(face)")}';
    }
    if (b.deductAMm == 0 && b.deductBMm == 0 && b.gapTotalMm == 0) return null;
    final a = describe(pipe.a, b.deductAMm), z = describe(pipe.b, b.deductBMm);
    if (a == null || z == null) return null;
    String minus(double mm, [int count = 1]) => mm <= 0 ? '' :
        ' −${count == 1 ? "" : "$count×"}${isoLengthExpression(mm)}\u00a0mm';
    final gap = b.gapTotalMm > 0
        ? '\n${_tr("Szczelina", "Gap")}${minus(b.gapMm, b.welds)}' : '';
    if (a == z && b.deductAMm > 0 && b.deductAMm == b.deductBMm) {
      return '$a · ${_tr("oba końce", "both ends")}${minus(b.deductAMm, 2)}$gap';
    }
    return '$a${minus(b.deductAMm)} / $z${minus(b.deductBMm)}$gap';
  }

  /// "Koniec A — Kołnierz DN100 (dł. 76 mm)" for the stop picker.
  String _endTitle(Offset end, bool isA) {
    final pl = context.language == AppLanguage.pl;
    final tol = _s * 0.45;
    final parts = <String>[];
    for (final c in _comps) {
      if ((c.pos - end).distance >= tol) continue;
      if (!_isAxialTool(c.t) && !sketchIsPhysicalTool(c.t.name)) continue;
      final dn = c.dn != null ? ' DN${c.dn}' : '';
      final len = c.physicalLengthMm != null && c.physicalLengthMm! > 0
          ? ' (${pl ? "dł." : "L"} ${c.physicalLengthMm} mm)'
          : '';
      parts.add('${compName(c.t, pl)}$dn$len');
    }
    final what =
        parts.isEmpty ? (pl ? 'koniec rury' : 'pipe end') : parts.join(' + ');
    return '${pl ? "Koniec" : "End"} ${isA ? "A" : "B"} — $what';
  }

  String _cutTotalText(double value) => value.isFinite
      ? '${value.toStringAsFixed(1)} mm'
      : _tr('do uzupełnienia', 'incomplete');

  static String compName(_Tool t, bool pl) {
    switch (t) {
      case _Tool.elbow90:         return pl ? 'Kolano 90°' : 'Elbow 90°';
      case _Tool.elbow45:         return pl ? 'Kolano 45°' : 'Elbow 45°';
      case _Tool.tee:             return pl ? 'Trójnik' : 'Tee';
      case _Tool.olet:            return pl ? 'Mufa olet' : 'Olet (weldolet)';
      case _Tool.reducer:         return pl ? 'Redukcja' : 'Reducer';
      case _Tool.flange:          return pl ? 'Kołnierz' : 'Flange';
      case _Tool.blindFlange:     return pl ? 'Kołnierz ślepy' : 'Blind flange';
      case _Tool.cap:             return pl ? 'Zaślepka' : 'Cap';
      case _Tool.gateValve:       return pl ? 'Zawór zasuwowy' : 'Gate valve';
      case _Tool.ballValve:       return pl ? 'Zawór kulowy' : 'Ball valve';
      case _Tool.checkValve:      return pl ? 'Zawór zwrotny' : 'Check valve';
      case _Tool.globeValve:      return pl ? 'Zawór grzybkowy' : 'Globe valve';
      case _Tool.butterflyValve:  return pl ? 'Zawór motylkowy' : 'Butterfly valve';
      case _Tool.weld:            return pl ? 'Spoina warsztatowa' : 'Shop weld';
      case _Tool.fieldWeld:       return pl ? 'Spoina montażowa' : 'Field weld';
      case _Tool.support:         return pl ? 'Podpora' : 'Support';
      case _Tool.instrument:      return pl ? 'Instrument' : 'Instrument';
      case _Tool.spoolBreak:      return pl ? 'Podział spoolu' : 'Spool break';
      case _Tool.northArrow:      return pl ? 'Strzałka północy' : 'North arrow';
      case _Tool.flowArrow:       return pl ? 'Kierunek przepływu' : 'Flow arrow';
      default:                    return t.name;
    }
  }

  SketchCutCoverage get _coverage {
    var ready = 0;
    final pending = <String>[];
    for (final (index, pipe) in _pipes.indexed) {
      if (pipe.calc?.isReference == true) continue;
      if (_checkedCuts[pipe]?.issue != null) {
        pending.add(sketchPipeLabel(index + 1));
      } else {
        ready++;
      }
    }
    return SketchCutCoverage(ready, pending);
  }

  /// Build the same cut-list lines used by [_copySummary], but split into a
  /// list (one element per line) so [IsoPdfExport] can render them in a
  /// monospaced PDF block.
  List<String> _cutListLines({bool includeSupplement = true}) {
    final isPl = context.language == AppLanguage.pl;
    final lines = <String>[];
    final pipes = _pipes;
    if (pipes.isEmpty) return lines;
    final checked = _checkedCuts;
    double sum = 0;
    var ready = 0;
    var references = 0;
    var n = 0;
    for (final s in pipes) {
      final number = sketchPipeLabel(++n);
      final label = _reversedForReading.contains(n - 1)
          ? '$number (${isPl ? "czytaj od końca B rury" : "read from pipe end B"})'
          : number;
      final row = checked[s]!;
      final issue = row.issue;
      final c = s.calc;
      if (c?.isReference == true) references++;
      if (issue != null || c == null || row.breakdown == null) {
        final reason = issue == null
            ? _tr('brak wymiaru', 'missing dimension')
            : _tr(issue.pl, issue.en);
        final iso = c == null || c.iso.isEmpty ? '' : ' · ISO: ${c.iso}';
        lines.add('  $label$iso · $reason');
        continue;
      }
      final b = row.breakdown!;
      final cut = b.cutMm;
      sum += cut;
      ready++;
      final axial = b.axial;
      final deductA = b.deductAMm;
      final deductB = b.deductBMm;
      final midPhys = b.midPhysicalMm;
      // The sketch's weld gap, once per welded end — part of the CUT above,
      // so it is listed with the other deducts.
      final welds = b.welds;
      final gapSum = _gapMm > 0 ? _gapMm * welds : 0.0;
      final hasAnyDeduct = c.hasDeducts ||
          deductA > 0 ||
          deductB > 0 ||
          midPhys > 0 ||
          gapSum > 0;
      String stopTag(SideStop? st) => switch (st) {
            SideStop.centre => isPl ? 'oś' : 'CL',
            SideStop.end => isPl ? 'przez korpus' : 'through body',
            SideStop.face || null => isPl ? 'czoło' : 'face',
          };
      // A legacy centre-to-face reference is unordered. Print the actual
      // ends used by CUT, including a free pipe end on a default CL–CL row.
      String at(Offset p, SideStop? stop) {
        final kind = sketchEndKindAt(p, _comps, _s * 0.45);
        if (kind == SketchEndKind.free) return isPl ? 'koniec rury' : 'pipe end';
        return stopTag(stop);
      }
      final refTag = 'A: ${at(s.a, b.stopA)} · B: ${at(s.b, b.stopB)}';
      final cutStr = '${cut.toStringAsFixed(1)} mm';
      final inferredDn = _inferredDnFor(s);
      final dnTag = inferredDn != null ? '  DN$inferredDn' : '';
      if (hasAnyDeduct) {
        lines.add('  $label$dnTag  ISO: ${c.iso}   [$refTag]');
        for (final d in c.deducts) {
          lines.add('       − ${d.name.isEmpty ? "?" : d.name}: ${d.value}');
        }
        if (deductA > 0) {
          lines.add('       − ${isPl ? "koniec A" : "end A"} '
              '(${stopTag(b.stopA)}): ${_fmtMm(deductA)} mm');
        }
        if (deductB > 0) {
          lines.add('       − ${isPl ? "koniec B" : "end B"} '
              '(${stopTag(b.stopB)}): ${_fmtMm(deductB)} mm');
        }
        if (midPhys > 0) {
          lines.add('       − ${isPl ? "komponenty w środku" : "mid components"}: $midPhys mm');
        }
        if (gapSum > 0) {
          lines.add('       − ${isPl ? "szczelina spoin" : "weld gap"}: '
              '$welds × ${sketchGapText(_gapMm)} mm');
        }
        lines.add('     CUT: $cutStr');
      } else {
        lines.add('  $label$dnTag · ISO: ${c.iso}   [$refTag] · CUT: $cutStr');
      }
      for (final m in axial.claimedByHand) {
        lines.add('       · ${compName((m as _Comp).t, isPl)}: '
            '${isPl ? "odjęte wierszem ręcznym" : "deducted by a typed row"}');
      }
      if (s.hasSlope) {
        lines.add('       (${isPl ? "spadek" : "slope"}: ${s.slope})');
      }
    }
    lines.add('  ${'-' * 24}');
    final manufacturingCount = pipes.length - references;
    if (manufacturingCount == 0) {
      lines.add('  ${_tr("Tylko wymiary odniesienia", "Reference dimensions only")}');
    } else if (ready == manufacturingCount) {
      lines.add('  ${_tr("Suma CUT", "Total CUT")}: ${_cutTotalText(sum)}');
    } else {
      final subtotal = ready > 0 ? ' · ${_cutTotalText(sum)}' : '';
      lines.add('  ${_tr("Potwierdzone odcinki", "Confirmed cuts")}: $ready/$manufacturingCount$subtotal');
    }
    if (ready > 0) lines.add('  ${_tr("Rozkrój sztang z rzazem znajdziesz w projekcie CUT.", "Open the CUT project for a bar layout including saw kerf.")}');

    if (includeSupplement) lines.addAll(_supplementLines());
    return lines;
  }

  List<String> _supplementLines() {
    final lines = <String>[];
    final isPl = _isPl;
    // Bill of materials — complete material rows appended after the
    // cut totals so a single copy/share gives the fitter everything they
    // need (cuts on top, BOM at the bottom, drawing in the PDF).
    final rows = _bomRows();
    if (rows.isNotEmpty) {
      lines.add('');
      lines.add('  ${isPl ? "ZESTAWIENIE MATERIAŁOWE (BOM)" : "BILL OF MATERIALS"}');
      // Copy and mobile details must preserve the whole port pair, e.g.
      // DN100×50. Fixed-width columns truncated this to DN100×.
      for (final r in rows) {
        final spec = r.spec.isEmpty || r.spec == '—' ? '' : ' · ${r.spec}';
        final size = r.dn == '-' ? '' : ' · ${r.dn}';
        lines.add('  ${r.item}. ${r.qty}  ${r.description}$size$spec');
      }
    }

    final marks = _drawingMarkLines();
    if (marks.isNotEmpty) {
      lines.add('');
      lines.addAll(marks);
    }

    // Pipeline walk — narrative-style trace from open end through each
    // segment + component to the other end. Matches how a real fabricator
    // reads an iso (start at one tie-in, walk the run). Helps the fitter
    // confirm the drawing was interpreted correctly before cutting.
    final walk = _pipelineRuns();
    if (walk.isNotEmpty) {
      lines.add('');
      lines.add(isPl ? '  KOLEJNOŚĆ CZYTANIA TRASY' : '  READING ORDER ALONG THE PIPES');
      lines.addAll(walk.expand((run) => run));
    }

    return lines;
  }

  /// Each run visits touching pipes in order, including loops and separate branches.
  List<List<String>> _pipelineRuns() {
    final isPl = context.language == AppLanguage.pl;
    final pipes = _pipes;
    if (pipes.isEmpty) return const [];
    final tol = _s * 0.45;

    _Comp? compAt(Offset p) {
      for (final it in _items) {
        if (it is! _Comp) continue;
        if (it.t.isWeld) continue;
        if (it.t == _Tool.northArrow ||
            it.t == _Tool.flowArrow ||
            it.t == _Tool.text) {
          continue;
        }
        if ((it.pos - p).distance < tol) return it;
      }
      return null;
    }

    final order = sketchReadingOrder(pipes, _comps.toList(growable: false), tol);
    final runs = <List<String>>[];
    Offset? previous;
    for (final step in order) {
      final active = pipes[step.index];
      final current = step.reversed ? active.b : active.a;
      final other = step.reversed ? active.a : active.b;
      if (previous == null || (current - previous).distance >= tol) {
        final run = runs.length + 1;
        runs.add(['  ${isPl ? "Ciąg" : "Run"} $run · ${_walkPointLabel(current, isPl, "start", "początek")}']);
      }
      previous = other;
      final out = runs.last;
      final row = _checkedCuts[active]!;
      final dn = _inferredDnFor(active);
      final issue = row.issue;
      final status = active.calc?.isReference == true
          ? '${isPl ? "Odniesienie" : "Reference"} ${active.calc!.iso}'
          : issue != null
              ? (isPl ? issue.pl : issue.en)
              : 'CUT ${_fmtMm(row.breakdown!.cutMm)} mm';
      final label = sketchPipeLabel(step.index + 1);
      out.add('    $label${dn != null ? " · DN $dn" : ""} · $status');
      final comp = compAt(other);
      if (comp != null) {
        final name = compName(comp.t, isPl);
        final outlet = comp.dnOut != null && comp.dnOut != comp.dn ? '×${comp.dnOut}' : '';
        final compDn = comp.dn != null ? ' DN${comp.dn}$outlet' : '';
        final extra = comp.isElbow && comp.cteMm != null
            ? ' (CTE ${comp.cteMm!} mm)'
            : (comp.physicalLengthMm == null ? '' : ' (L ${comp.physicalLengthMm!} mm)');
        out.add('       - $name$compDn$extra');
      }
    }
    return runs;
  }

  String _walkPointLabel(Offset p, bool isPl, String enFallback, String plFallback) {
    final tol = _s * 0.45;
    for (final it in _items) {
      if (it is! _Comp) continue;
      if ((it.pos - p).distance >= tol) continue;
      if (it.t == _Tool.northArrow || it.t == _Tool.flowArrow) continue;
      return compName(it.t, isPl);
    }
    return isPl ? plFallback : enFallback;
  }

  /// A weld mark is a drawing annotation. It may have an inspection ID,
  /// be duplicated or be absent altogether. Only count joints in the model.
  List<String> _drawingMarkLines() {
    final lines = <String>[];
    final counts = <_Tool, int>{};
    var weldMarks = 0;
    for (final item in _comps) {
      final tool = item.t;
      if (tool.isWeld) weldMarks++;
      if (tool.isWeld || tool == _Tool.spoolBreak || tool == _Tool.text) {
        counts[tool] = (counts[tool] ?? 0) + 1;
      }
    }
    if (_pipes.isNotEmpty) {
      final summary = _notebookScene().summary;
      final estimate = summary.incompleteJoints
          ? '${summary.weldCount} + ?' : '${summary.weldCount}';
      lines.add(_tr('Szacowane spoiny w modelu 3D · $estimate',
          'Estimated welds in 3D model · $estimate'));
      if (summary.incompleteJoints) {
        lines.add(_tr('Nie wszystkie połączenia można policzyć. Sprawdź szkic.',
            'Some connections could not be counted. Check the sketch.'));
      }
    }
    if (_pipes.isNotEmpty || weldMarks > 0) {
      lines.add(_tr('Oznaczenia spoin na szkicu · $weldMarks',
          'Weld marks on sketch · $weldMarks'));
    }
    for (final entry in counts.entries) {
      lines.add('  ${compName(entry.key, _isPl)} · ${entry.value}');
    }
    return lines;
  }

  /// Group components by (kind, DN) and emit professional-style BOM rows:
  ///   ITEM | QTY | DESCRIPTION | DN | SPEC
  ///
  /// Pipes appear as a single row aggregating total length per DN; fittings
  /// are grouped by tool type within DN; welds aren't billed (they're a
  /// labour line, not a material). North / flow arrows skipped. Returns
  /// rows already numbered starting from 1 in BOM reading order
  /// (pipes first, then fittings sorted by descending qty so the most
  /// common parts top the list).
  List<IsoMaterialRow> _bomRows() {
    final isPl = context.language == AppLanguage.pl;

    // Pipe lengths bucketed by inferred DN (string key — DN-unknown bucket
    // labelled "-").
    final pipeLenByDn = <String, double>{};
    var partial = false;
    for (final entry in _checkedCuts.entries) {
      final seg = entry.key;
      if (seg.calc?.isReference == true) continue;
      final dn = _inferredDnFor(seg);
      final key = dn != null ? 'DN$dn' : '-';
      if (entry.value.issue != null) {
        partial = true;
        continue;
      }
      pipeLenByDn[key] = (pipeLenByDn[key] ?? 0) + entry.value.breakdown!.cutMm;
    }

    // Fittings: group by (tool, dn) into a count.
    final fitCounts = <(String tool, String dn), int>{};
    for (final it in _items) {
      if (it is! _Comp) continue;
      if (it.t.isWeld ||
          it.t == _Tool.northArrow ||
          it.t == _Tool.flowArrow ||
          it.t == _Tool.text ||
          it.t == _Tool.spoolBreak) {
        continue;
      }
      // For axial comps without their own DN, try to inherit from a pipe
      // touching this position so flange-to-elbow joints still print a
      // meaningful DN row.
      final inferred = _dnForComp(it);
      String dn = inferred == null ? '-' : 'DN$inferred';
      if (it.dnOut != null && it.dnOut != it.dn &&
          (it.t == _Tool.reducer || it.t == _Tool.tee)) {
        dn = '$dn×${it.dnOut}';
      }
      final key = (compName(it.t, isPl), dn);
      fitCounts[key] = (fitCounts[key] ?? 0) + 1;
    }

    final rows =
        <({int item, String qty, String description, String dn, String spec})>[];
    int n = 0;

    // Pipes by DN, sorted so DN-known come first then "-".
    final pipeKeys = pipeLenByDn.keys.toList()
      ..sort((a, b) {
        if (a == '-') return 1;
        if (b == '-') return -1;
        return a.compareTo(b);
      });
    for (final dn in pipeKeys) {
      n++;
      final lenMm = pipeLenByDn[dn]!;
      rows.add((
        item: n,
        qty: '${_fmtMm(lenMm)} mm',
        description: partial
            ? _tr('Rura (potwierdzone cięcia)', 'Pipe (confirmed cuts)')
            : _tr('Rura (suma cięć)', 'Pipe (cut total)'),
        dn: dn,
        spec: '—',
      ));
    }

    // Fittings sorted by qty desc, then alphabetically.
    final fitEntries = fitCounts.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        if (c != 0) return c;
        return a.key.$1.compareTo(b.key.$1);
      });
    for (final e in fitEntries) {
      n++;
      rows.add((
        item: n,
        qty: '${e.value}',
        description: e.key.$1,
        dn: e.key.$2,
        spec: '—',
      ));
    }
    return rows;
  }

  (Map<_Seg, double>, Set<_Seg>, bool) _drawingDimensions() {
    // The CUT of every dimensioned segment, computed ONCE per frame and
    // shared with the painter. The painter cannot reach `_items`-wide context
    // (DimRef, automatic take-outs, mid-run bodies), so handing it finished
    // numbers is what stops the drawing and the cut list beneath it from
    // printing two different lengths for the same pipe.
    //
    // Covers EVERY `_Seg`, not just pipes: thin / dashed lines can carry a
    // dimension too and `_drawDim` renders them, so a pipes-only map would
    // leave those labels with no value to draw.
    final cutBySeg = <_Seg, double>{};
    final doubtful = <_Seg>{};
    var hasUnconfirmedCuts = false;
    final checked = _checkedCuts;
    for (final it in _items) {
      if (it is! _Seg) continue;
      if (it.calc == null) {
        if (it.t == _Tool.pipe) hasUnconfirmedCuts = true;
        continue;
      }
      final row = checked[it];
      if (row == null) {
        cutBySeg[it] = _breakdown(it)?.cutMm ?? double.nan;
        continue;
      }
      if (row.issue != null) {
        cutBySeg[it] = double.nan;
        if (!it.calc!.isReference) {
          doubtful.add(it);
          hasUnconfirmedCuts = true;
        }
      } else {
        cutBySeg[it] = row.breakdown!.cutMm;
      }
    }
    return (cutBySeg, doubtful, hasUnconfirmedCuts);
  }

  /// Render the complete drawing independently of the zoom, pan and phone size.
  Future<Uint8List> _printDrawing(Rect bounds) async {
    for (final item in _items) {
      final (position, label) = switch (item) {
        _Note n => (n.pos, n.text),
        _Comp c => (c.pos, c.label),
        _ => (null, ''),
      };
      if (position == null || label.isEmpty) continue;
      final text = TextPainter(
        text: TextSpan(text: label, style: const TextStyle(
          fontFamily: kWorkshopFontFamily, fontSize: 13, fontWeight: FontWeight.w700,
        )),
        textDirection: TextDirection.ltr,
      )..layout();
      // Some symbol annotations extend to one side of their anchor.
      bounds = bounds.expandToInclude(Rect.fromCenter(
        center: position, width: 2 * text.width + 30, height: 2 * text.height + 16,
      ));
      text.dispose();
    }
    final drawing = bounds.inflate(64);
    const size = Size(1060, 650);
    final scale = math.min(size.width / drawing.width, size.height / drawing.height);
    final (cuts, doubtful, hasUnconfirmedCuts) = _drawingDimensions();
    final painter = _Painter(
      items: _items, version: _version, dragA: null, dragB: null, tool: _tool, s: _s,
      cs: const ColorScheme.light(primary: Color(0xFF184A70), secondary: Color(0xFF39566D)),
      reversedForReading: _reversedForReading,
      displayedDn: _displayedDn,
      mapping: _currentMapping, projectName: _projectName, cutBySeg: cuts, doubtful: doubtful, hasUnconfirmedCuts: hasUnconfirmedCuts,
      english: !_isPl,
      paperMode: true, printMode: true, showStatusBox: false, showColorLegend: false,
      viewScale: scale, viewOffset: size.center(Offset.zero) - drawing.center * scale,
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(2.0);
    painter.paint(canvas, size);
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage((size.width * 2).round(), (size.height * 2).round());
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError('PNG encoding failed');
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  bool _exportingPdf = false;
  Future<void> _exportPdf() async {
    if (_exportingPdf || _disposing) return;
    final bounds = _drawingBounds();
    if (bounds == null) return;
    setState(() => _exportingPdf = true);
    try {
      final owner = await _drawingOwner;
      if (!mounted || !owner.isCurrent) return;
      final english = context.language == AppLanguage.en;
      final title = _projectName;
      final coverage = _coverage;
      final lines = _cutListLines(includeSupplement: false);
      final bom = _bomRows();
      final marks = _drawingMarkLines();
      final routeRuns = _pipelineRuns();
      final box = context.findRenderObject();
      final origin = box is RenderBox && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : null;
      final png = await _printDrawing(bounds);
      if (!mounted || !owner.isCurrent) return;
      final result = await IsoPdfExport.export(
        drawingPng: png, projectName: title, cutListLines: lines, bom: bom,
        incompleteNotice: coverage.partial ? coverage.warning(english: english) : null,
        routeRuns: routeRuns, marks: marks, english: english, sharePositionOrigin: origin,
        canDeliver: () => mounted && owner.isCurrent,
      );
      if (mounted && owner.isCurrent && result.completed && result.path != null && Platform.isWindows) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          english ? 'Saved ${result.path}' : 'Zapisano ${result.path}',
        )));
      }
    } catch (e) {
      if (!mounted) return;
      // Map common failure modes to messages a monter can act on; keep the
      // raw exception in the debug log for support tickets.
      debugPrint('ISO PDF export error: $e');
      String message;
      if (e is FileSystemException) {
        message = _tr(
          'Brak miejsca lub dostępu do pamięci. Sprawdź, czy aplikacja ma uprawnienia.',
          'Storage error. Check the app has permission to save files.',
        );
      } else if (e is StateError) {
        message = _tr(
          'Rysunek nie został jeszcze narysowany — narysuj coś, zanim eksportujesz.',
          'The drawing is empty — draw something before exporting.',
        );
      } else if (e.toString().toLowerCase().contains('share')) {
        message = _tr(
          'Panel udostępniania jest niedostępny. Wróć do rysunku i ponów eksport.',
          'Sharing is unavailable. Return to the drawing and retry the export.',
        );
      } else {
        message = _tr(
          'Eksport PDF nie powiódł się. Spróbuj ponownie za chwilę.',
          'PDF export failed. Try again in a moment.',
        );
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 4),
      ));
    } finally {
      if (mounted) {
        setState(() => _exportingPdf = false);
      }
    }
  }

  Future<bool> _copySummary() async {
    bool available() =>
        mounted &&
        !_disposing &&
        !_sessionFrozen &&
        !_sketchController.isBusy &&
        _sketchController._sketchLoaded.isCompleted &&
        _items.isNotEmpty &&
        ModalRoute.of(context)?.isCurrent == true;
    if (_copyPending || !available()) return false;
    _copyPending = true;
    try {
      final owner = await _drawingOwner;
      owner.requireCurrent();
      if (!mounted || !available()) return false;
      final version = _version, drawingId = _drawingId;
      final isPl = context.language == AppLanguage.pl;
      final buf = StringBuffer();
      buf.writeln(_projectName.isEmpty
          ? _tr('Szkic izometryczny', 'Isometric sketch')
          : _projectName);
      buf.writeln('═' * 32);

      final pipes = _pipes;
      if (pipes.isNotEmpty) {
        final coverage = _coverage;
        buf.writeln(coverage.partial ? coverage.warning(english: !isPl) : 'CUT LIST');
        buf.writeln(_cutListLines().join('\n'));
      } else {
        buf.writeln(_supplementLines().join('\n'));
      }

      final notes = _items.whereType<_Note>().toList();
      if (notes.isNotEmpty) {
        buf.writeln('');
        buf.writeln(_tr('OPISY', 'NOTES'));
        for (final nt in notes) {
          buf.writeln('  • ${nt.text}');
        }
      }

      // The summary can be ~1 KB — calling copyToClipboard directly would
      // dump the whole blob into the snackbar. Copy quietly + show a short
      // confirmation chip instead.
      final payload = buf.toString();
      try {
        await Clipboard.setData(ClipboardData(text: payload));
      } catch (e) {
        // Platform clipboard can fail when another app holds focus (Android
        // background restriction) or on locked-down MDM devices. Surface a
        // recoverable message instead of a raw PlatformException.
        debugPrint('Copy summary clipboard error: $e');
        if (!mounted) return false;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text(_tr(
              'Nie udało się skopiować — schowek jest zajęty przez inną aplikację.',
              'Copy failed — clipboard is busy or blocked by another app.',
            )),
            duration: const Duration(seconds: 4),
            action: SnackBarAction(
              label: _tr('Ponów', 'Retry'),
              onPressed: _copySummary,
            ),
          ));
        return false;
      }
      unawaited(Haptic.copied().catchError((Object _) {}));
      owner.requireCurrent();
      if (!mounted ||
          !available() ||
          version != _version ||
          drawingId != _drawingId) {
        return false;
      }
      final lineCount = payload.split('\n').length;
      // Polish has three plural forms (1 / few 2-4 / many 5+, with the 12-14
      // teens trap landing in the "many" bucket). English just needs 1 vs n.
      final mod10 = lineCount % 10;
      final mod100 = lineCount % 100;
      final plLine = lineCount == 1
          ? 'linia'
          : (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14))
              ? 'linie'
              : 'linii';
      final enLine = lineCount == 1 ? 'line' : 'lines';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Row(
            children: [
              const ExcludeSemantics(
                child: Icon(Icons.check_circle,
                    color: Colors.greenAccent, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_tr(
                  'Skopiowano zestawienie ($lineCount $plLine) do schowka.',
                  'Copied summary ($lineCount $enLine) to clipboard.',
                )),
              ),
            ],
          ),
          duration: const Duration(milliseconds: 1600),
        ));

      return true;
    } catch (_) {
      return false;
    } finally {
      _copyPending = false;
    }
  }

  // ── undo / clear ────────────────────────────────────────────────────────────
  void _push() {
    if (_sessionFrozen) return;
    // A voice command still animating lands first, so this snapshot (and
    // the command's own one before it) each hold a settled drawing.
    _sketchController._finishNow();
    _undo.add(_SketchUndo(_items, _projectName, _gapMm));
  }

  void _undoAction() {
    if (_sessionFrozen) return;
    _sketchController._finishNow();
    if (_undo.isEmpty) return;
    final before = _undo.removeLast();
    _mutate(() {
      _items..clear()..addAll(before.items);
      _projectName = before.name;
      _gapMm = before.gapMm;
    });
  }

  Future<void> _clear() async {
    if (_items.isEmpty) return;
    final wiped = _items.length;
    // The "Clear all" icon sits next to common AppBar actions (Export, Help) —
    // an accidental tap on a non-trivial drawing would auto-dismiss the Undo
    // snackbar in seconds and silently wipe real work. Gate non-trivial wipes
    // behind an explicit confirmation; small drawings stay frictionless.
    if (wiped >= 3) {
      final ok = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: Text(_tr('Wyczyścić rysunek?', 'Clear drawing?')),
          content: Text(_tr(
            'Usunąć wszystkie elementy ($wiped el.)? Można cofnąć w ciągu kilku sekund.',
            'Remove all items ($wiped)? You can undo for a few seconds.',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: Text(_tr('Anuluj', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(
                _tr('Wyczyść', 'Clear'),
                style: TextStyle(color: Theme.of(dctx).colorScheme.error),
              ),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    _push();
    _mutate(_items.clear);
    // Destructive action — surface a visible undo handle next to the wipe so
    // an accidental tap on "Clear all" isn't a silent data loss.
    if (!mounted) return;
    // Plural-aware item count. English needs 1 vs n. Polish "el." abbrev is
    // count-neutral so we leave it as-is.
    final enItem = wiped == 1 ? 'item' : 'items';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(_tr(
          'Wyczyszczono rysunek ($wiped el.).',
          'Drawing cleared ($wiped $enItem).',
        )),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: _tr('Cofnij', 'Undo'),
          onPressed: _undoAction,
        ),
      ));
  }

  /// DN to assume for [c] when it doesn't carry one: the size of a pipe that
  /// touches it, else null. Lets a tee inherit DN100 from the run it sits on
  /// instead of forcing the fitter to restate a size the drawing already
  /// shows.
  int? _dnForComp(_Comp c) {
    if (c.dn != null) return c.dn;
    final tol = _s * 0.45;
    final sizes = <int>{};
    for (final p in _pipes) {
      if ((p.a - c.pos).distance < tol || (p.b - c.pos).distance < tol) {
        final inf = _inferredDnFor(p);
        if (inf != null) sizes.add(inf);
      }
    }
    return sizes.singleOrNull;
  }

  /// Pre-fill for the batch-dimension row of [c].
  ///
  /// Priority: value already on the component → per-drawing (tool, DN) cache
  /// (so the first DN50 elbow's 76 mm carries to the next twenty) → for a tee
  /// only, the B16.9 table for its DN → blank.
  ///
  /// The tee is the one kind with a table fallback because it is the one kind
  /// with no other place in the app to state its take-out; an elbow keeps its
  /// existing blank row, since its own spec sheet already offers the ASME
  /// value. The DN behind a table pre-fill is shown on the row (see
  /// [_DimensionsSheet]) so the number is never anonymous.
  String _prefillFor(_Comp c) {
    final dn = _dnForComp(c);
    if (_isAxialTool(c.t)) {
      final own = c.cteMm;
      if (own != null && own > 0) return own.toString();
      if (dn == null) return '';
      // The per-tool cache has no radius key. Only reuse long-radius dimensions.
      final cached = c.shortRadius ? null : _recallCompDim(c.dimensionTool, dn);
      if (cached != null) return cached.toString();
      if (c.t == _Tool.tee) return TakeoutCatalog.tee[dn]?.toString() ?? '';
      return '';
    }
    final own = c.physicalLengthMm;
    if (own != null && own > 0) return own.toString();
    if (dn == null) return '';
    return _recallCompDim(c.t, dn)?.toString() ?? '';
  }

  // ── batch dimension entry (called from "Wymiary" button) ──────────────────
  /// Opens a bottom sheet listing every pipe segment that doesn't yet have
  /// a dimension and lets the user fill them all in one pass. Tap-edit on
  /// individual segments still works as before — this is a quick "do them
  /// all at the end" shortcut the user explicitly asked for.
  Future<void> _enterAllDimensions() async {
    final pipes = <_Seg>[];
    for (final it in _items) {
      if (it is _Seg && it.t == _Tool.pipe) pipes.add(it);
    }
    if (pipes.isEmpty) return;

    final controllers = <_Seg, TextEditingController>{
      for (final p in pipes)
        p: TextEditingController(text: p.calc?.iso ?? ''),
    };

    // Component CTE / physical-length inputs surface here so the fitter can
    // enter everything in one pass and hit "Oblicz cut list" — no need to
    // tap each elbow individually. Keep previously entered elbows editable,
    // but never merge them with blanks or silently overwrite their values.
    final savedElbows = <_Comp>[];
    final compsNeedingData = <_Comp>[];
    for (final it in _items) {
      if (it is! _Comp) continue;
      if (it.isElbow) {
        (it.hasElbowDimension ? savedElbows : compsNeedingData).add(it);
        continue;
      }
      // Tees / olets were never collected here, so there was no screen in
      // the app where their take-out could be entered — the automatic pass
      // had nothing to read and the fitting silently deducted 0.
      if (_isAxialTool(it.t) && _axialTakeoutOf(it) == null) {
        compsNeedingData.add(it);
        continue;
      }
      try {
        if (ComponentClassification.isPhysical(it.t.name) &&
            (it.physicalLengthMm == null || it.physicalLengthMm! <= 0)) {
          compsNeedingData.add(it);
        }
      } catch (e) {
        // P0r-07: isPhysical failure means a needs-data physical component
        // is silently SKIPPED from the data-collection step → the user is
        // never prompted to enter its length → the engine subtracts 0
        // instead of the real body length → wrong cut. Log so future CI
        // surfaces the corruption.
        debugPrint('compsNeedingData isPhysical threw for ${it.t.name}: $e');
      }
    }
    final components = [...compsNeedingData, ...savedElbows];
    final grouped = <(_Tool, int?, bool, int, int?), TextEditingController>{};
    final matching = <(_Tool, int, bool, int), List<_Comp>>{};
    final compControllers = <_Comp, TextEditingController>{};
    final changesSize = _comps.any((c) => c.t == _Tool.reducer ||
        (c.dnOut != null && c.dnOut != c.dn));
    final knownSizes = <int>{
      for (final pipe in pipes)
        if (_inferredDnFor(pipe) case final dn?) dn,
      for (final c in _comps)
        if (c.dn case final dn?) dn,
    };
    for (final c in components) {
      final dn = _dnForComp(c);
      TextEditingController create() => TextEditingController(text: _prefillFor(c));
      if (!c.isElbow || changesSize || (dn == null && knownSizes.length > 1) ||
          (c.endA ?? EndConnection.buttWeld) != EndConnection.buttWeld ||
          (c.endB ?? EndConnection.buttWeld) != EndConnection.buttWeld) {
        compControllers[c] = create();
        continue;
      }
      final tool = c.dimensionTool;
      final degrees = c.spatialBend?.degrees ?? (tool == _Tool.elbow90 ? 90.0 : 45.0);
      final key = (tool, dn, c.shortRadius, (degrees * 100).round(),
          c.hasElbowDimension ? c.cteMm : null);
      compControllers[c] = grouped.putIfAbsent(key, create);
      if (dn != null && dn > 0) {
        (matching[(tool, dn, c.shortRadius, key.$4)] ??= []).add(c);
      }
    }

    // Only offer the fitter one unambiguous measured value. Never silently
    // change a saved elbow or merge a manually separated group.
    final joinable = <TextEditingController, List<_Comp>>{};
    for (final group in matching.values) {
      final missing = group.where((c) => !c.hasElbowDimension);
      final recorded = group.where((c) => c.hasElbowDimension);
      if (missing.isEmpty || recorded.isEmpty ||
          recorded.map((c) => c.cteMm).toSet().length != 1 ||
          group.any((c) => c.elbowSubtype == null || c.elbowSubtype!.tool != c.t)) {
        continue;
      }
      joinable[compControllers[missing.first]!] = group;
    }
    final originalControllers = compControllers.values.toSet();
    Future<dynamic>? sheetClosed;

    try {
      final saved = await showOwnerBoundBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        builder: (sheetCtx) {
          sheetClosed ??= ModalRoute.of(sheetCtx)?.completed;
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(sheetCtx).viewInsets.bottom,
            ),
            child: _DimensionsSheet(
              scanDao: IsoScanDao(captureOwner: () => _drawingOwner),
              endsFor: (seg) {
                final comps = _comps.toList(growable: false);
                final tolerance = _s * .45;
                final old = seg.calc;
                if (old?.needsCheck == true || old?.isReference == true ||
                    old?.hasDeducts == true || sketchRefUnconfirmed(seg, comps, tolerance)) {
                  return null;
                }
                final a = sketchEndKindAt(seg.a, comps, tolerance);
                final b = sketchEndKindAt(seg.b, comps, tolerance);
                var stops = sketchDefaultStops(seg, comps, tolerance);
                if (old != null && old.hasStops) {
                  stops = (a: old.stopA!, b: old.stopB!);
                } else if (old != null && old.ref != DimRef.centreToCentre) {
                  final resolved = sketchCutBreakdown(seg, comps,
                      tol: tolerance, gapMm: _gapMm, pipes: pipes);
                  if (resolved?.stopA == null || resolved?.stopB == null) return null;
                  stops = (a: resolved!.stopA!, b: resolved.stopB!);
                }
                return (a: (kind: a, stop: stops.a), b: (kind: b, stop: stops.b));
              },
              segments: pipes,
              controllers: controllers,
              components: components,
              componentControllers: compControllers,
              joinable: joinable,
              tr: (pl, en) => sheetCtx.tr(pl: pl, en: en),
              compName: (t) => compName(t, sheetCtx.language == AppLanguage.pl),
              dnOf: _dnForComp,
            ),
          );
        },
      );

      if (saved == true && mounted) {
        _push();
        _mutate(() {
          for (final entry in controllers.entries) {
            final txt = entry.value.text.trim();
            final idx = _items.indexOf(entry.key);
            if (idx < 0) continue;
            if (txt.isEmpty) {
              _items[idx] = entry.key.withCalc(null);
            } else {
              // Keep what the dimension already carried (typed rows, the
              // reference). A new one at a flange / valve starts from the
              // builder's per-end default, never from centre–centre.
              final old = entry.key.calc;
              final tol = _s * 0.45;
              final comps = _comps.toList(growable: false);
              bool bodied(Offset p) {
                final k = sketchEndKindAt(p, comps, tol);
                return k == SketchEndKind.flange || k == SketchEndKind.body;
              }

              final seg = entry.key;
              final needsStops = bodied(seg.a) || bodied(seg.b);
              final def = sketchDefaultStops(seg, comps, tol);
              _items[idx] = seg.withCalc(old != null
                  ? _CutCalc(txt,
                      needsCheck: old.needsCheck,
                      deducts: old.deducts,
                      ref: old.ref,
                      stopA: old.stopA,
                      stopB: old.stopB)
                  : _CutCalc(txt,
                      ref: needsStops
                          ? (_dimRefForStops(def.a, def.b) ??
                              DimRef.centreToCentre)
                          : DimRef.centreToCentre,
                      stopA: needsStops ? def.a : null,
                      stopB: needsStops ? def.b : null));
            }

          }
          for (final entry in compControllers.entries) {
            final raw = entry.value.text.trim();
            if (raw.isEmpty) continue;
            final v = int.tryParse(raw);
            if (v == null || v <= 0) continue;
            final idx = _items.indexOf(entry.key);
            if (idx < 0) continue;
            final c = entry.key;
            if (c.hasElbowDimension && c.cteMm == v) continue;
            final dn = _dnForComp(c);
            // Cache the value so any other same-(type, DN) components
            // placed later in this session pre-fill with it.
            if (dn != null && !c.shortRadius) _rememberCompDim(c.dimensionTool, dn, v);
            if (c.isElbow) {
              _items[idx] = c.withElbowSpec(
                dn: dn,
                subtype: c.elbowSubtype,
                cte: v,
              );
            } else if (_isAxialTool(c.t)) {
              // Tee / olet: the typed number is a CENTRE-TO-END take-out, not
              // a body length. Routing it through withPhysicalSpec (as the
              // single else-branch used to) parked it in a field the axial
              // deduct path never reads — the value vanished on save.
              _items[idx] = c.withAxialSpec(dn: dn, cte: v);
            } else {
              _items[idx] = c.withPhysicalSpec(
                dn: dn,
                dnOut: c.dnOut,
                physicalLengthMm: v,
                endA: c.endA,
                endB: c.endB,
              );
            }
          }
        });
        if (mounted) await _showCutListResult();
      }
    } finally {
      // The pop result arrives before the dismiss animation finishes.
      // Focus and keyboard changes can still rebuild the form until then.
      await sheetClosed;
      for (final c in controllers.values) {
        c.dispose();
      }
      for (final c in {...originalControllers, ...compControllers.values}) {
        c.dispose();
      }
    }
  }

  /// Result panel shown after the fitter hits "Oblicz cut list". Renders
  /// the same lines the copy-summary path produces, plus a "Kopiuj" action
  /// so the brygadzista can paste the list into a message / order to the
  /// prefab shop.
  Future<void> _showCutListResult() async {
    final drawingId = _drawingId;
    double lastOffset = 0;
    while (mounted && !_sessionFrozen && drawingId == _drawingId) {
      final version = _version;
      if (_hasCutBatch && _dirty) {
        if (!await _flushSave()) return;
        if (!mounted || _sessionFrozen || version != _version) return;
      }
      final rows = _checkedCuts;
      if (rows.isEmpty) return;
      final saved = _savedDrawing;
      IsoCutProgress? linked;
      var unavailable = false;
      final progress = <_Seg, IsoPipeProgress>{};
      if (_hasCutBatch && saved != null) {
        final pipes = _pipes;
        try {
          final owner = await _drawingOwner;
          if (!mounted || _sessionFrozen || version != _version || !owner.isCurrent) return;
          linked = await _cutSource(saved, pipes).load(() => _planCuts(pipes), owner: owner);
          if (!mounted || !owner.isCurrent || _sessionFrozen || version != _version) return;
          if (linked != null) {
            for (final entry in linked.pipes.entries) {
              progress[pipes[entry.key]] = entry.value;
            }
          }
        } catch (e) {
          debugPrint('ISO: could not read cutting progress (${e.runtimeType})');
          unavailable = true;
        }
      }
      if (!mounted || _sessionFrozen || version != _version) return;
      final project = linked?.project;
      final ready = <(_Seg, String, double)>[];
      final references = <String>[];
      final review = <(_Seg, String, String)>[];
      final missingByReason = <String, List<String>>{};
      final reducerPoints = <Offset, String>{};
      final pipes = rows.keys.toList(growable: false);
      Offset? selectedJoint;
      var hasOtherIssues = false;
      var index = 0;
      for (final entry in rows.entries) {
        final pipe = entry.key;
        final label = sketchPipeLabel(++index);
        final issue = entry.value.issue;
        if (pipe.calc?.needsCheck == true ||
            entry.value.breakdown?.size.issue == SketchSizeIssue.unconnectedSizes) {
          for (final end in [pipe.a, pipe.b]) {
            final joint = sketchBareTransition(end, _comps, _s * .45, pipes);
            if (joint == null || !identical(joint.largePipe, pipe)) continue;
            final next = sketchPipeLabel(pipes.indexWhere((p) => identical(p, joint.smallPipe)) + 1);
            reducerPoints[end] = '$label / $next';
          }
        }
        if (pipe.calc?.isReference == true) {
          references.add('$label · ${pipe.calc!.iso}');
        } else if (pipe.calc?.needsCheck == true && issue != null) {
          review.add((pipe, label, _tr(issue.pl, issue.en)));
        } else if (issue != null) {
          if (entry.value.breakdown?.size.issue != SketchSizeIssue.unconnectedSizes) {
            hasOtherIssues = true;
          }
          (missingByReason[_tr(issue.pl, issue.en)] ??= []).add(label);
        } else {
          ready.add((pipe, label, entry.value.breakdown!.cutMm));
        }
      }
      // A typed expression may already include a unit. Show the same ISO
      // value the engine used, keeping the original in the editor.
      String isoText(_Seg pipe) {
        final raw = pipe.calc!.iso.trim();
        try {
          final mm = rows[pipe]?.breakdown?.isoMm ?? parseIsoExpression(raw);
          return mm > 0 && mm.isFinite ? '${isoLengthExpression(mm)} mm' : raw;
        } on FormatException {
          return raw;
        }
      }

      _Seg? selectedPipe;
      var restoreScroll = lastOffset > 0;
      String? details;
      String detailText() {
        if (details != null) return details!;
        final coverage = _coverage;
        return details = [
          if (coverage.partial) coverage.warning(english: !_isPl),
          ..._cutListLines(),
        ].join('\n');
      }
      final pending = [
        for (final entry in missingByReason.entries) '${entry.value.join(', ')} · ${entry.key}',
      ];
      final pendingTitle = _tr('Do uzupełnienia przed cięciem', 'Complete before cutting');
      if (!mounted) return;
      final action = await showOwnerBoundBottomSheet<_CutListAction>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) {
          final cs = Theme.of(ctx).colorScheme;
          final compact = project != null && (MediaQuery.sizeOf(ctx).height < 740 ||
              MediaQuery.textScalerOf(ctx).scale(16) > 20);
          return DraggableScrollableSheet(
            initialChildSize: compact || MediaQuery.sizeOf(ctx).height < 680
                ? .94 : ready.length >= 5 ? .87 : .7,
            maxChildSize: 0.95,
            minChildSize: 0.4,
            expand: false,
            builder: (ctx2, scroll) {
              if (restoreScroll) {
                restoreScroll = false;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!ctx2.mounted || !scroll.hasClients) return;
                  scroll.jumpTo(lastOffset.clamp(0, scroll.position.maxScrollExtent).toDouble());
                });
              }
              return Material(
                color: cs.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                      child: Row(
                        children: [
                          Icon(Icons.content_cut, color: cs.primary),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_tr('Lista cięć', 'Cut list'),
                                    style: Theme.of(ctx2).textTheme.titleMedium),
                                if (ready.isNotEmpty)
                                  Text('CUT ${ready.length}/${rows.length} · ${_cutTotalText(ready.fold<double>(0, (sum, r) => sum + r.$3))}',
                                      key: const Key('iso-ready-total'),
                                      style: Theme.of(ctx2).textTheme.labelMedium?.copyWith(
                                          color: cs.primary, fontWeight: FontWeight.w700)),
                              ],
                            ),
                          ),
                          if (rows.length > 1)
                            IconButton(
                              tooltip: _tr('Znajdź odcinek na szkicu', 'Find a pipe on the sketch'),
                              icon: const Icon(Icons.manage_search_outlined),
                              onPressed: () {
                                lastOffset = scroll.offset;
                                Navigator.pop(ctx2, _CutListAction.find);
                              },
                            ),
                          IconButton(
                            icon: const Icon(Icons.copy_outlined),
                            tooltip: _tr('Kopiuj', 'Copy'),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: detailText()),
                              );
                              if (!ctx2.mounted) return;
                              ScaffoldMessenger.of(ctx2).showSnackBar(SnackBar(
                                content: Text(_tr(
                                    'Skopiowano do schowka',
                                    'Copied to clipboard')),
                                duration: const Duration(seconds: 2),
                              ));
                            },
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: scroll,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        children: [
                          if (project != null)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton.icon(
                                icon: const Icon(Icons.folder_open_outlined),
                                onPressed: () => Navigator.pop(ctx2, _CutListAction.existing),
                                label: Text('${_tr("Otwórz projekt", "Open project")} · ${project.name ?? "CUT"}'),
                              ),
                            ),
                          if (unavailable || linked?.changed == true)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(unavailable
                                  ? _tr('Nie udało się odczytać postępu cięcia.', 'Could not load cutting progress.')
                                  : _tr('Szkic i projekt różnią się. Postęp widać tylko przy zgodnych odcinkach.',
                                      'Sketch and project differ. Only matching pipes show progress.')),
                            ),
                          for (final (pipe, label, cut) in ready)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text('$label · ${compact ? "CUT" : _tr("Do cięcia", "Cut length")} '
                                  '${_fmtMm(cut)} mm', style: Theme.of(ctx2).textTheme.titleMedium),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text('${pipe.photoNumber == null ? "" : _tr("Skan #${pipe.photoNumber} · ", "Scan #${pipe.photoNumber} · ")}'
                                      '${compact || pipe.photoNumber != null ? "ISO" : _tr("Wymiar ISO", "ISO measurement")} '
                                      '${isoText(pipe)}'
                                      '${rows[pipe]?.breakdown?.size.dn == null ? "" : " · DN${rows[pipe]!.breakdown!.size.dn}"}'
                                      '${_pipeProgressText(ctx2, progress[pipe])}'),
                                  if (_cutEnds(pipe, rows[pipe]!.breakdown!) case final ends?)
                                    Text(ends, key: ValueKey('iso-cut-ends-$label'),
                                        style: Theme.of(ctx2).textTheme.bodySmall?.copyWith(
                                            color: cs.onSurfaceVariant)),
                                ],
                              ),
                              trailing: IconButton(
                                tooltip: _tr('Pokaż $label na szkicu', 'Show $label on the sketch'),
                                icon: const Icon(Icons.my_location_outlined),
                                onPressed: () {
                                  selectedPipe = pipe;
                                  Navigator.pop(ctx2, _CutListAction.locate);
                                },
                              ),
                              onTap: () {
                                lastOffset = scroll.offset;
                                selectedPipe = pipe;
                                Navigator.pop(ctx2, _CutListAction.edit);
                              },
                            ),
                          if (review.isNotEmpty) ...[
                            Text(_tr('Sprawdź przed cięciem', 'Verify before cutting'),
                                style: Theme.of(ctx2).textTheme.titleSmall),
                            for (final (pipe, label, reason) in review)
                              ListTile(
                                key: ValueKey('iso-check-$label'),
                                contentPadding: EdgeInsets.zero,
                                title: Text('$label · ISO ${isoText(pipe)}'),
                                subtitle: Text(reason, style: TextStyle(color: cs.error)),
                                trailing: IconButton(
                                  tooltip: _tr('Pokaż $label na szkicu', 'Show $label on the sketch'),
                                  icon: const Icon(Icons.my_location_outlined),
                                  onPressed: () {
                                    selectedPipe = pipe;
                                    Navigator.pop(ctx2, _CutListAction.locate);
                                  },
                                ),
                                onTap: () {
                                  lastOffset = scroll.offset;
                                  selectedPipe = pipe;
                                  Navigator.pop(ctx2, _CutListAction.edit);
                                },
                              ),
                          ],
                          if (pending.isNotEmpty) ...[
                            Text(pendingTitle,
                                style: Theme.of(ctx2).textTheme.titleSmall),
                            for (final row in pending) Text(row),
                            if (reducerPoints.isEmpty || hasOtherIssues)
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: TextButton.icon(
                                  onPressed: () => Navigator.pop(ctx2, _CutListAction.dimensions),
                                  icon: const Icon(Icons.edit_outlined),
                                  label: Text(_tr('Uzupełnij wymiary', 'Enter missing dimensions')),
                                ),
                              ),
                          ],
                          for (final joint in reducerPoints.entries)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton.icon(
                                onPressed: () {
                                  selectedJoint = joint.key;
                                  lastOffset = scroll.offset;
                                  Navigator.pop(ctx2, _CutListAction.reducer);
                                },
                                icon: const Icon(Icons.add),
                                label: Text(_tr('Dodaj redukcję · ${joint.value}',
                                    'Add reducer · ${joint.value}')),
                              ),
                            ),
                          if (references.isNotEmpty) ...[
                            Text(_tr('Wymiary odniesienia', 'Reference dimensions'),
                                style: Theme.of(ctx2).textTheme.titleSmall),
                            for (final label in references) Text(label),
                          ],
                          if (ready.isNotEmpty) ...[
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton.icon(
                                onPressed: () => Navigator.pop(ctx2, _CutListAction.project),
                                icon: const Icon(Icons.folder_open_outlined),
                                label: Text(project == null
                                    ? _tr('Utwórz projekt CUT', 'Create CUT project')
                                    : _tr('Utwórz nowy projekt CUT', 'Create new CUT project')),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(top: 4, bottom: 8),
                              child: FitterHandoverBar(
                                onQuote: () =>
                                    Navigator.pop(ctx2, _CutListAction.quote),
                                onJournal: () =>
                                    Navigator.pop(ctx2, _CutListAction.journal),
                              ),
                            ),
                          ],
                          ExpansionTile(
                            title: Text(_tr('Szczegóły szkicu', 'Sketch details')),
                            childrenPadding: const EdgeInsets.all(12),
                            children: [Builder(builder: (_) => SelectableText(
                              detailText(),
                              style: const TextStyle(
                                fontFamily: kWorkshopFontFamily,
                                fontSize: 13,
                                height: 1.4,
                              ),
                            ))],
                          ),
                        ],
                      ),
                    ),
                    SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () => Navigator.pop(ctx2),
                            child: Text(_tr('Zamknij', 'Close')),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );

      if (!mounted || _sessionFrozen || drawingId != _drawingId || action == null) return;
      switch (action) {
        case _CutListAction.edit:
          final pipe = selectedPipe;
          if (pipe != null && _items.contains(pipe)) await _editPipeDimension(pipe);
        case _CutListAction.locate:
          final pipe = selectedPipe;
          if (pipe != null) _locatePipe(pipe, progress[pipe]);
          return;
        case _CutListAction.find:
          final match = await showOwnerBoundBottomSheet<_Seg>(
            context: context,
            isScrollControlled: true,
            builder: (ctx) => _PipeLocator(rows: rows, progress: progress),
          );
          if (!mounted || _sessionFrozen || drawingId != _drawingId) return;
          if (match != null) {
            _locatePipe(match, progress[match]);
            return;
          }
        case _CutListAction.reducer:
          final point = selectedJoint;
          if (point == null || version != _version) return;
          if (await _addReducerAt(point)) return;
        case _CutListAction.dimensions:
          await _enterAllDimensions();
          return;
        case _CutListAction.existing:
          if (project == null) return;
          setState(() => _locatedProgress = null);
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => FitterScreen(projectId: project.id),
          ));
        case _CutListAction.project:
          await _createProjectFromSketch();
          return;
        case _CutListAction.quote:
          await _handoverSketch(toJournal: false);
          return;
        case _CutListAction.journal:
          await _handoverSketch(toJournal: true);
          return;
      }
    }
  }

  // Prefix catalogue — kept in sync with the early-return branches in _drawNote.
  // Order matches the painting precedence (HT- before HT, etc.).
  static const List<({String prefix, String pl, String en})> _kNotePrefixes = [
    (prefix: 'EL', pl: 'Rzędna — chip z trójkątną flagą i wartością',           en: 'Elevation tag — chip with triangle flag and value'),
    (prefix: "CONT'D",
        pl: 'Kontynuacja linii — strzałka "→" przed tekstem',
        en: 'Continuation — leading arrow "→" before text'),
    (prefix: 'WALL / FLOOR / CEILING',
        pl: 'Przejście przez przegrodę — kreskowany pasek',
        en: 'Penetration through wall/floor/ceiling — hatched bar'),
    (prefix: 'TIE / TIE-IN',
        pl: 'Punkt przyłączenia — okrąg z krzyżem',
        en: 'Tie-in point — circle with cross'),
    (prefix: 'BL',
        pl: 'Battery limit — pionowa linia łańcuchowa',
        en: 'Battery limit — vertical chain-dashed line'),
    (prefix: 'MATCH',
        pl: 'Match line — gruba przerywana z etykietą',
        en: 'Match line — thick dashed with label'),
    (prefix: 'EQ / VESSEL / TANK / PUMP',
        pl: 'Symbol urządzenia — prostokąt + ikona',
        en: 'Equipment symbol — rectangle with icon'),
    (prefix: 'HT',
        pl: 'Heat trace — falista linia obok rury',
        en: 'Heat trace — wavy line beside the pipe'),
    (prefix: 'STEAM / WATER / GAS / AIR / OIL / N2',
        pl: 'Medium procesowe — kolorowy chip z nazwą',
        en: 'Process medium — coloured chip with name'),
    (prefix: 'SCALE',
        pl: 'Skala rysunku — pasek z krzyżykami jak na linijce',
        en: 'Drawing scale — bar with ruler-style cross-hairs'),
    (prefix: 'DWG ID',
        pl: 'Numer rysunku — chip w stylu title-block',
        en: 'Drawing ID — title-block style chip'),
    (prefix: 'TITLE / REV / DATE / BY',
        pl: 'Pola title-block — etykieta : wartość',
        en: 'Title-block fields — label : value layout'),
    (prefix: 'INS',
        pl: 'Izolacja — gruba podwójna linia wokół rury',
        en: 'Insulation — thick double line around the pipe'),
    (prefix: 'DRAIN / DR',
        pl: 'Spust — strzałka skierowana w dół',
        en: 'Drain — downward arrow marker'),
    (prefix: 'VENT / VT',
        pl: 'Odpowietrznik — strzałka skierowana w górę',
        en: 'Vent — upward arrow marker'),
    (prefix: 'PR',
        pl: 'Pressure rating — chip ze stopniem ciśnienia',
        en: 'Pressure rating — chip with class'),
    (prefix: 'TP',
        pl: 'Test pressure — chip z ciśnieniem próby',
        en: 'Test pressure — chip with test value'),
    (prefix: 'SCH',
        pl: 'Schedule rury — kompaktowy chip',
        en: 'Pipe schedule — compact chip'),
    (prefix: 'CS / SS / DSS / ALU / TI / CU',
        pl: 'Materiał — chip z kodem materiału',
        en: 'Material — chip with material code'),
    (prefix: 'HT-####',
        pl: 'Numer wytopu — chip z prefiksem certyfikatu',
        en: 'Mill heat number — certificate-style chip'),
    (prefix: 'ACT',
        pl: 'Napęd zaworu — chip z symbolem siłownika (M/MOV/PV/EHV)',
        en: 'Valve actuator — chip with actuator glyph (M/MOV/PV/EHV)'),
    (prefix: 'HOLD / H#',
        pl: 'Wstrzymanie — czerwony heksagon z "H" obok wiadomości (nie spawać!)',
        en: 'Hold flag — red hexagon with "H" beside the note (do not fabricate)'),
  ];

  void _showNotePrefixHelp(BuildContext context) {
    showOwnerBoundBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final isPl = context.language == AppLanguage.pl;
        return DraggableScrollableSheet(
          initialChildSize: 0.7,
          minChildSize: 0.4,
          maxChildSize: 0.95,
          expand: false,
          builder: (_, scrollCtrl) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.label_outline, color: cs.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _tr('Prefiksy notatek (NOTE)',
                            'Note prefixes (NOTE tool)'),
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: _tr('Zamknij', 'Close'),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _tr(
                    'Zaczynając notatkę od któregokolwiek z poniższych prefiksów, Zeszyt ISO rysuje dedykowany symbol zamiast zwykłego tekstu.',
                    'Starting a note with any of the prefixes below makes the ISO Notebook draw a dedicated symbol instead of plain text.',
                  ),
                  style:
                      Theme.of(ctx).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView.separated(
                    controller: scrollCtrl,
                    itemCount: _kNotePrefixes.length,
                    separatorBuilder: (_, __) => Divider(
                      height: 1,
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                    itemBuilder: (_, i) {
                      final row = _kNotePrefixes[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 120,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  row.prefix,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12.5,
                                    color: cs.onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  isPl ? row.pl : row.en,
                                  style: const TextStyle(fontSize: 13, height: 1.4),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── app-bar actions ─────────────────────────────────────────────────────────
  //
  // Twelve actions are 576 dp of icons. On a 360–412 dp phone the row slid
  // under the Back button (which then could not be tapped) and its right
  // half fell off the screen. When the bar is too narrow, the least-used
  // actions move — same handlers, same enabled state — into a „Więcej”
  // menu; on a wide screen the bar is exactly as before.

  /// „Szkice”: CUT project, weld gap, new sketch, saved sketches.
  List<PopupMenuEntry<String>> _sketchMenuItems(int pipeCount) => [
        PopupMenuItem<String>(
          value: 'project',
          enabled: pipeCount > 0,
          child: Row(children: [
            const Icon(Icons.content_cut, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(_tr('Utwórz projekt CUT…', 'Create CUT project…')),
            ),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'quote',
          enabled: pipeCount > 0,
          child: Row(children: [
            const Icon(Icons.request_quote_outlined, size: 20),
            const SizedBox(width: 8),
            Flexible(child: Text(_tr('Do wyceny', 'To quote'))),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'journal',
          enabled: pipeCount > 0,
          child: Row(children: [
            const Icon(Icons.menu_book_outlined, size: 20),
            const SizedBox(width: 8),
            Flexible(
                child: Text(_tr('Do dziennika spoin', 'To weld journal'))),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'gap',
          child: Row(children: [
            const Icon(Icons.compare_arrows, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(_tr('Szczelina spoiny: ${sketchGapText(_gapMm)} mm…',
                  'Weld gap: ${sketchGapText(_gapMm)} mm…')),
            ),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'site',
          key: const ValueKey('iso-site-photo'),
          child: Row(children: [
            Icon(_hasSitePhoto ? Icons.photo_outlined : Icons.add_a_photo_outlined, size: 20),
            const SizedBox(width: 8),
            Flexible(child: Text(_tr('Zdjęcie miejsca', 'Site photo'))),
          ]),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'new',
          child: Row(children: [
            const Icon(Icons.note_add_outlined, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Nowy szkic', 'New sketch')),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'open',
          child: Row(children: [
            const Icon(Icons.folder_open, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Zapisane szkice…', 'Saved sketches…')),
          ]),
        ),
      ];

  Future<void> _openSitePhoto() async {
    if (_openingSite || _sessionFrozen) return;
    _openingSite = true;
    final id = _drawingId;
    bool current() => mounted && !_sessionFrozen && _drawingId == id;
    try {
      final owner = await _drawingOwner;
      if (!current() || !owner.isCurrent) return;
      _sketchController._finishNow();
      if (!_drawingStored) {
        // Persist an empty destination before Android can kill the process
        // in the camera. The result belongs to this drawing only.
        _drawingStored = true;
        _markEdited();
      }
      if (!await _flushSave() || !current() || !owner.isCurrent) return;
      final seen = await _drawingDao.getById(id);
      if (!current() || !owner.isCurrent || !mounted) return;
      if (seen == null) throw StateError('Drawing unavailable');
      final attached = await showOwnerBoundBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        builder: (_) => IsoSitePhoto(drawing: seen, owner: owner),
      );
      if (!current() || !owner.isCurrent || attached == null) return;
      setState(() => _hasSitePhoto = attached);
      _snack(attached
          ? _tr('Zapisano zdjęcie miejsca.', 'Site photo saved.')
          : _tr('Usunięto zdjęcie ze szkicu.', 'Photo removed from sketch.'));
    } catch (_) {
      if (current()) _snack(_tr('Nie udało się otworzyć zdjęcia.', 'Could not open the photo.'));
    } finally {
      _openingSite = false;
    }
  }

  void _onSketchMenu(String key) {
    switch (key) {
      case 'site':
        unawaited(_openSitePhoto());
        break;
      case 'new':
        unawaited(_newSketch());
        break;
      case 'open':
        unawaited(_openSavedSketches());
        break;
      case 'project':
        unawaited(_createProjectFromSketch());
        break;
      case 'quote':
        unawaited(_handoverSketch(toJournal: false));
        break;
      case 'journal':
        unawaited(_handoverSketch(toJournal: true));
        break;
      case 'gap':
        unawaited(_editGap());
        break;
    }
  }

  /// „Widok”: pan, zoom, overlays, paper mode.
  List<PopupMenuEntry<String>> _viewMenuItems() => [
        CheckedPopupMenuItem<String>(
          value: 'pan',
          checked: _panMode,
          child: Text(_tr('Przesuń arkusz (pan)', 'Pan canvas')),
        ),
        PopupMenuItem<String>(
          value: 'zoom_in',
          child: Row(children: [
            const Icon(Icons.zoom_in, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Powiększ', 'Zoom in')),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'zoom_out',
          child: Row(children: [
            const Icon(Icons.zoom_out, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Pomniejsz', 'Zoom out')),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'fit_view',
          enabled: _items.isNotEmpty,
          child: Row(children: [
            const Icon(Icons.fit_screen_outlined, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Pokaż cały szkic', 'Fit drawing')),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'reset_view',
          child: Row(children: [
            const Icon(Icons.center_focus_strong, size: 20),
            const SizedBox(width: 8),
            Text(_tr('Resetuj widok', 'Reset view')),
          ]),
        ),
        PopupMenuItem<String>(
          value: 'preview_3d',
          enabled: _pipes.isNotEmpty,
          child: Row(children: [
            const Icon(Icons.view_in_ar_outlined, size: 20),
            const SizedBox(width: 8),
            Flexible(child: Text(_tr('Podgląd 3D rurociągu', '3D pipe preview'))),
          ]),
        ),
        const PopupMenuDivider(),
        CheckedPopupMenuItem<String>(
          value: 'axis',
          checked: _showAxisCompass,
          child: Text(_tr('Panel kierunkowy (OSIE)', 'Direction legend (AXES)')),
        ),
        CheckedPopupMenuItem<String>(
          value: 'status',
          checked: _showStatusBox,
          child: Text(_tr('Panel statusu (ISO/SEG/CUT)', 'Status panel')),
        ),
        // P2-04: dedicated toggle for the on-canvas color legend so
        // users can hide it once they've memorised the I/II/III key.
        CheckedPopupMenuItem<String>(
          value: 'legend',
          checked: _showColorLegend,
          child: Text(_tr('Pokaż legendę kolorów', 'Show color legend')),
        ),
        CheckedPopupMenuItem<String>(
          value: 'paper',
          checked: _paperMode,
          child: Text(_tr('Tryb papierowy (jasny)', 'Paper mode (light)')),
        ),
      ];

  void _onViewMenu(String key) {
    switch (key) {
      case 'axis':
        _setShowAxisCompass(!_showAxisCompass);
        break;
      case 'status':
        _setShowStatusBox(!_showStatusBox);
        break;
      case 'paper':
        _setPaperMode(!_paperMode);
        break;
      case 'legend':
        // P2-04: explicit user toggle wins over the auto-hide
        // heuristic (which only kicks in above the segment
        // threshold and only when this preference is already on).
        _setShowColorLegend(!_showColorLegend);
        break;
      case 'pan':
        setState(() => _panMode = !_panMode);
        break;
      case 'zoom_in':
        _zoomBy(1.25);
        break;
      case 'zoom_out':
        _zoomBy(0.8);
        break;
      case 'fit_view':
        _fitDrawing();
        break;
      case 'reset_view':
        setState(() {
          _viewOffset = Offset.zero;
          _viewScale = 1.0;
        });
        break;
      case 'preview_3d':
        _open3dPreview();
        break;
    }
  }

  PipeScene _notebookScene() => _sceneForSketch(
      _items, _gapMm, _checkedCuts, _reversedForReading,
      english: context.language == AppLanguage.en,
      title: _projectName.isEmpty ? _tr('Zeszyt ISO', 'ISO notebook') : _projectName);

  void _open3dPreview() {
    var scene = _notebookScene();
    var version = _version;
    var editing = false;
    Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => StatefulBuilder(builder: (ctx, refresh) {
        VoidCallback? enterMissing(String id) {
          if (!scene.dimensionWarnings.containsValue(id) ||
              scene.runs.any((run) => run.id == id)) {
            return null;
          }
          final number = int.tryParse(id.substring(1));
          if (number == null || number < 1 || number > _pipes.length) return null;
          return () async {
            if (editing || !mounted || !ctx.mounted || _sessionFrozen ||
                version != _version || ModalRoute.of(ctx)?.isCurrent != true) {
              return;
            }
            editing = true;
            try {
              await _editPipeDimension(_pipes[number - 1],
                  pipeLabel: sketchPipeLabel(number));
              if (!mounted || !ctx.mounted || _sessionFrozen ||
                  ModalRoute.of(ctx)?.isCurrent != true || version == _version) {
                return;
              }
              version = _version;
              refresh(() => scene = _notebookScene());
            } finally {
              editing = false;
            }
          };
        }
        return Iso3dPreviewScreen(scene: scene, actionForRun: enterMissing);
      }),
    ));
  }

  // On phones the tooltip only fires on long-press, so most users never see
  // what the lock actually changed. A short SnackBar names the new mode and
  // explains the practical effect.
  void _toggleAxisLock() {
    final next = !_axisLock;
    _setAxisLock(next);
    // ignore: deprecated_member_use
    SemanticsService.announce(
      next
          ? _tr('Blokada osi włączona', 'Axis lock on')
          : _tr('Blokada osi wyłączona', 'Axis lock off'),
      Directionality.of(context),
    );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(next
            ? _tr('Blokada osi: WŁ. — rury trzymają się 3 osi izo',
                'Axis lock: ON — pipes snap to the 3 iso axes')
            : _tr('Blokada osi: WYŁ. — wolne rysowanie pod kątem (slope)',
                'Axis lock: OFF — free-angle drawing (slope)')),
        duration: const Duration(seconds: 2),
      ));
  }

  void _toggleFullscreen() {
    final next = !_fullscreen;
    _setFullscreen(next);
    // ignore: deprecated_member_use
    SemanticsService.announce(
      next
          ? _tr('Tryb pełnoekranowy włączony', 'Fullscreen mode on')
          : _tr('Tryb pełnoekranowy wyłączony', 'Fullscreen mode off'),
      Directionality.of(context),
    );
  }

  List<Widget> _barActions({required int pipeCount, required bool hasComp, required int slots}) {
    _BarAction plain({
      required int rank,
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
    }) =>
        _BarAction(
          rank: rank,
          button: IconButton(
              icon: Icon(icon), tooltip: tooltip, onPressed: onPressed),
          icon: icon,
          label: tooltip,
          onMenu: onPressed == null ? null : (_) => onPressed(),
        );

    final axisLockTip = _axisLock
        ? _tr('Wyłącz blokadę osi (slope)', 'Disable axis lock (slope)')
        : _tr('Włącz blokadę osi', 'Enable axis lock');
    final fullscreenTip = _fullscreen
        ? _tr('Wyjdź z pełnego ekranu', 'Exit fullscreen')
        : _tr('Pełny ekran', 'Fullscreen');

    // Bar order as it always was; `rank` only decides what stays on a
    // narrow bar (lower = stays longer).
    final feedback = toolFeedbackButton(context, feedbackId: 'iso_notebook');
    final all = <_BarAction>[
      // The sketch saves itself; this menu starts another one or goes
      // back to an earlier one.
      _BarAction(
        rank: 2,
        button: PopupMenuButton<String>(
          icon: const Icon(Icons.folder_open_outlined),
          tooltip: _tr('Szkice', 'Sketches'),
          onSelected: _onSketchMenu,
          itemBuilder: (ctx) => _sketchMenuItems(pipeCount),
        ),
        icon: Icons.folder_open_outlined,
        label: _tr('Szkice', 'Sketches'),
        onMenu: (anchor) => unawaited(_showSubmenu(
            anchor, _sketchMenuItems(pipeCount), _onSketchMenu)),
      ),
      // Help never leaves the bar (no menu row).
      _BarAction(rank: 0, button: HelpButton(help: kHelpIsoNotebook)),
      plain(
        rank: 10,
        icon: Icons.label_outline,
        tooltip: _tr('Prefiksy notatek', 'Note prefixes'),
        onPressed: () => _showNotePrefixHelp(context),
      ),
      plain(
        rank: 3,
        icon: Icons.straighten,
        tooltip: _tr('Wprowadź wymiary', 'Enter dimensions'),
        onPressed: pipeCount == 0 ? null : _enterAllDimensions,
      ),
      plain(
        rank: 6,
        icon: Icons.copy_all_outlined,
        tooltip: _tr('Kopiuj zestawienie', 'Copy summary'),
        onPressed: (pipeCount == 0 && !hasComp) ? null : _copySummary,
      ),
      plain(
        rank: 1,
        icon: Icons.undo,
        tooltip: _tr('Cofnij', 'Undo'),
        onPressed: _undo.isEmpty ? null : _undoAction,
      ),
      // P1-46: axis-lock IconButton gets `toggled` semantics + a
      // SemanticsService.announce so screen readers hear the new state.
      _BarAction(
        rank: 4,
        button: Semantics(
          toggled: _axisLock,
          button: true,
          label: _tr('Blokada osi izometrycznej', 'Isometric axis lock'),
          child: IconButton(
            icon: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              transitionBuilder: (child, anim) => ScaleTransition(
                scale: anim,
                child: FadeTransition(opacity: anim, child: child),
              ),
              child: Icon(
                _axisLock ? Icons.lock : Icons.lock_open,
                key: ValueKey<bool>(_axisLock),
              ),
            ),
            tooltip: axisLockTip,
            onPressed: _toggleAxisLock,
          ),
        ),
        icon: _axisLock ? Icons.lock : Icons.lock_open,
        label: axisLockTip,
        onMenu: (_) => _toggleAxisLock(),
      ),
      // P2-04: fullscreen toggle — collapses toolbar + summary to a 40 dp
      // strip so the canvas grabs the rest of the screen. Tooltip flips
      // PL/EN. Semantics mirrors a toggle for screen readers.
      _BarAction(
        rank: 7,
        button: Semantics(
          toggled: _fullscreen,
          button: true,
          label: _tr('Tryb pełnoekranowy', 'Fullscreen mode'),
          child: IconButton(
            icon: Icon(
                _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
            tooltip: fullscreenTip,
            onPressed: _toggleFullscreen,
          ),
        ),
        icon: _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        label: fullscreenTip,
        onMenu: (_) => _toggleFullscreen(),
      ),
      plain(
        rank: 8,
        icon: Icons.picture_as_pdf_outlined,
        tooltip: _tr('Eksportuj PDF', 'Export PDF'),
        onPressed: _items.isEmpty || _exportingPdf ? null : _exportPdf,
      ),
      plain(
        rank: 9,
        icon: _hintHidden ? Icons.help_outline : Icons.help_outlined,
        tooltip: _tr('Pokaż instrukcję', 'Show hint'),
        onPressed: () => _setHintHidden(false),
      ),
      plain(
        rank: 11,
        icon: Icons.delete_sweep_outlined,
        tooltip: _tr('Wyczyść', 'Clear all'),
        onPressed: _items.isEmpty ? null : _clear,
      ),
      if (feedback != null)
        plain(
          rank: 12,
          icon: Icons.feedback_outlined,
          tooltip: feedback.tooltip!,
          onPressed: feedback.onPressed,
        ),
      // Overlay + appearance toggles. Single popup keeps app bar from
      // crowding past the safe-area on small phones. State changes are
      // persisted so the fitter's preferred view sticks across sessions.
      _BarAction(
        rank: 5,
        button: PopupMenuButton<String>(
          icon: const Icon(Icons.tune),
          tooltip: _tr('Widok', 'View'),
          onSelected: _onViewMenu,
          itemBuilder: (ctx) => _viewMenuItems(),
        ),
        icon: Icons.tune,
        label: _tr('Widok', 'View'),
        onMenu: (anchor) =>
            unawaited(_showSubmenu(anchor, _viewMenuItems(), _onViewMenu)),
      ),
    ];
    if (all.length <= slots) return [for (final a in all) a.button];
    final byRank = [...all]..sort((a, b) => a.rank.compareTo(b.rank));
    final shown = <_BarAction>{
      ...byRank.take(math.max(slots - 1, 0)),
      ...all.where((a) => a.label == null),
    };
    final hidden = [for (final a in all) if (!shown.contains(a)) a];
    return [
      for (final a in all)
        if (shown.contains(a)) a.button,
      if (hidden.isNotEmpty) _moreButton(hidden),
    ];
  }

  AppBar _notebookBar({required int pipeCount, required bool hasComp}) {
    final defaultTitle = _tr('Zeszyt ISO', 'ISO Notebook');
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    final titleStyle = theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge!;
    final narrow = media.size.width < 360 && media.textScaler.scale(14) > 17;
    final labelStyle = narrow
        ? titleStyle.copyWith(fontSize: math.min(titleStyle.fontSize ?? 18, 18.0))
        : titleStyle;
    final title = TextPainter(
      text: TextSpan(text: defaultTitle, style: labelStyle),
      textScaler: media.textScaler,
      textDirection: Directionality.of(context),
      maxLines: _projectName.isEmpty ? 2 : 1,
    )..layout();
    // Back, title gutters, edit pencil and its gap. The other actions can
    // move into More, leaving the canvas as tall as possible.
    final space = media.size.width - media.padding.horizontal - 56 - 32 - 16 - 6;
    const slot = kMinInteractiveDimension;
    final slots = ((space - title.width.ceil()) / slot).floor();
    final actions = _barActions(pipeCount: pipeCount, hasComp: hasComp, slots: slots);
    title.layout(maxWidth: math.max(1.0, space - actions.length * slot));
    final height = math.max(kToolbarHeight, title.height.ceilToDouble() + 8);
    title.dispose();
    return AppBar(
        toolbarHeight: height,
        titleSpacing: narrow ? 8 : null,
        title: Tooltip(
          message: _tr(
              'Dotknij, aby zmienić nazwę projektu',
              'Tap to rename the project'),
          child: InkWell(
            onTap: _editName,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
                minWidth: kMinInteractiveDimension,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      _projectName.isEmpty ? defaultTitle : _projectName,
                      style: narrow ? labelStyle : null,
                      maxLines: _projectName.isEmpty ? 2 : 1,
                      softWrap: _projectName.isEmpty,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.edit_outlined, size: 16, color: theme.colorScheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
        actions: actions,
    );
  }

  Widget _moreButton(List<_BarAction> hidden) => Builder(
        builder: (anchor) => PopupMenuButton<int>(
          icon: const Icon(Icons.more_vert),
          tooltip: _tr('Więcej', 'More'),
          onSelected: (i) => hidden[i].onMenu?.call(anchor),
          itemBuilder: (ctx) => [
            for (var i = 0; i < hidden.length; i++)
              PopupMenuItem<int>(
                value: i,
                enabled: hidden[i].onMenu != null,
                child: Row(children: [
                  Icon(hidden[i].icon, size: 20),
                  const SizedBox(width: 8),
                  Flexible(child: Text(hidden[i].label!)),
                ]),
              ),
          ],
        ),
      );

  /// Opens the „Szkice” / „Widok” menu from the „Więcej” button when the
  /// bar had no room for its own button.
  Future<void> _showSubmenu(
    BuildContext anchor,
    List<PopupMenuEntry<String>> items,
    ValueChanged<String> onSelected,
  ) async {
    if (!anchor.mounted) return;
    final box = anchor.findRenderObject();
    final overlay = Navigator.of(anchor).overlay?.context.findRenderObject();
    if (box is! RenderBox || overlay is! RenderBox) return;
    final rect = Rect.fromPoints(
      box.localToGlobal(Offset.zero, ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    final key = await showMenu<String>(
      context: anchor,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      items: items,
    );
    if (key != null && mounted) onSelected(key);
  }

  // ── build ───────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    _debugBuilds++;
    final cs = Theme.of(context).colorScheme;
    // The title block, pipe labels and summary share the same approved cuts.
    final pipes = _pipes;
    final pipeCount = pipes.length;
    final located = _locatedPipe;
    final locatedIndex = located == null ? -1 : pipes.indexOf(located);
    final locator = located != null && locatedIndex >= 0
        ? _LocatedPipeActions(
            key: const ValueKey('iso-located-dock'),
            label: sketchPipeLabel(locatedIndex + 1),
            progress: _locatedProgress,
            onEdit: () => _editPipeDimension(located),
            onFit: () {
              setState(() => _locatedPipe = null);
              _fitDrawing();
            },
          )
        : null;
    final (cutBySeg, doubtful, hasUnconfirmedCuts) = _drawingDimensions();
    int dimensioned = 0;
    double totalMm = 0;
    for (final s in pipes) {
      final v = cutBySeg[s];
      if (v == null || s.calc?.needsCheck == true || doubtful.contains(s)) continue;
      dimensioned++;
      if (v.isFinite && v >= 0) totalMm += v;
    }
    final hasComp = _items.any((it) => it is _Comp || it is _Note);
    final mapping = _currentMapping;
    final canvas = Expanded(
            child: ClipRect(child: LayoutBuilder(builder: (context, constraints) {
              _fitOnLayout(constraints.biggest);
              final compass = _showAxisCompass && locatedIndex < 0
                  ? _compassArea(constraints.biggest)
                  : null;
              return Stack(children: [
                Positioned.fill(
                      child: Listener(
                        // ScaleStart reports the current focal point after slop;
                        // retain the actual touch-down so endpoint joins stay exact.
                        onPointerDown: (e) => _canvasPointerStarts[e.pointer] = e.localPosition,
                        onPointerUp: (e) => _canvasPointerStarts.remove(e.pointer),
                        onPointerCancel: (e) => _canvasPointerStarts.remove(e.pointer),
                        child: GestureDetector(
                          excludeFromSemantics: true,
                          // Scale = one-finger drag (draw / scroll) + two-finger
                          // pinch-zoom and pan; see _scaleStart.
                          onScaleStart: _scaleStart,
                          onScaleUpdate: _scaleUpdate,
                          onScaleEnd: _scaleEnd,
                          onTapUp: _tapUp,
                          onLongPressStart: _longPress,
                          child: RepaintBoundary(
                            key: _canvasKey,
                            // P1-46: canvas Semantics declares itself a button with
                            // explicit onTap/onLongPress actions so screen readers
                            // and Switch Access can trigger the same gestures used
                            // by the GestureDetector above. Tap centres on the
                            // visible canvas viewport; long-press fires delete-at-
                            // centre to match the on-screen long-press behaviour.
                            child: Semantics(
                              label: _tr(
                                'Płótno szkicu izometrycznego — przeciągnij aby rysować, dotknij aby wybrać',
                                'Isometric sketch canvas — drag to draw, tap to select',
                              ),
                              button: true,
                              container: true,
                              onTap: () => _semanticCanvasTap(),
                              onLongPress: () => _semanticCanvasLongPress(),
                              child: CustomPaint(
                                foregroundPainter: located != null && locatedIndex >= 0
                                    ? _LocatedPipeHighlight(located, _viewOffset, _viewScale)
                                    : null,
                                painter: _Painter(
                                  items: _items,
                                  focusedPipe: locatedIndex >= 0 ? _framedPipe : null,
                                  version: _version,
                                  dragA: _dragA,
                                  dragB: _dragB,
                                  tool: _tool,
                                  s: _s,
                                  cs: cs,
                                  mapping: mapping,
                                  projectName: _projectName,
                                  reversedForReading: _reversedForReading,
                                  cutBySeg: cutBySeg,
                                  displayedDn: _displayedDn,
                                  doubtful: doubtful,
                                  hasUnconfirmedCuts: hasUnconfirmedCuts,
                                  english: !_isPl,
                                  // Ghost extension shows which iso axis the snap is
                                  // locked to — only meaningful for the pipe tool with
                                  // axis-lock on. Other line tools fall back to free
                                  // grid snap, so the hint would be misleading.
                                  axisLock: _axisLock && _tool == _Tool.pipe,
                                  compassArea: compass,
                                  showStatusBox: _showStatusBox && locatedIndex < 0,
                                  // P2-04: legend auto-hides above the threshold
                                  // (the user has plainly learned the colour key by
                                  // then) and otherwise honours the persisted
                                  // preference.
                                  showColorLegend: _items.isNotEmpty && locatedIndex < 0 && _showColorLegend &&
                                      pipeCount < _kColorLegendAutoHideThreshold,
                                  slopeKeyLabel: _tr('spadek', 'slope'),
                                  paperMode: _paperMode,
                                  viewOffset: _viewOffset,
                                  viewScale: _viewScale,
                                ),
                                size: Size.infinite,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                // Voice-command preview on its own layer: it repaints on
                // every animation step without a rebuild of this screen or
                // a repaint of the drawing. Touches pass through.
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _GhostPainter(
                            ghost: _ghost,
                            viewOffset: _viewOffset,
                            viewScale: _viewScale,
                            primary: cs.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Compass legend — fixed top-right, pass-through taps below.
                // Hidden via app-bar "Widok" menu when the fitter wants
                // the canvas un-occluded for a busy iso.
                if (compass != null)
                  Positioned.fromRect(
                    rect: compass,
                    child: IgnorePointer(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8, right: 8),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topRight,
                          child: _AxisCompass(
                            cs: cs,
                            mapping: mapping,
                            compact: compass.size == _compactCompassSize,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_items.isEmpty && _hintLoaded && !_hintHidden && !_fullscreen)
                  Positioned(
                    bottom: 12, left: 16, right: 16,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(child: FilledButton.icon(
                          key: const ValueKey('iso-first-pipe'),
                          icon: const Icon(Icons.add),
                          label: Text(_tr('Dodaj pierwszy odcinek', 'Add first pipe')),
                          onPressed: _addGuidedPipe,
                        )),
                        IconButton(
                          tooltip: _tr('Ukryj podpowiedź', 'Hide hint'),
                          onPressed: () => _setHintHidden(true),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                  ),
              ],
            );
            })),
          );
    Widget summary({bool side = false}) => _SummaryBar(
              side: side,
              locator: side ? null : locator,
              tool: _tool,
              pipeCount: pipeCount,
              onAddPipe: _addGuidedPipe,
              onCutList: _showCutListResult,
              showAdd: pipeCount > 0 || _items.isNotEmpty || _hintHidden,
              dimensioned: dimensioned,
              totalCut: hasUnconfirmedCuts
                  ? _tr('do uzupełnienia', 'incomplete')
                  : pipeCount > 0 && pipes.every((p) => p.calc?.isReference == true)
                      ? _tr('tylko odniesienia', 'references only')
                      : _cutTotalText(totalMm),
              cs: cs,
            );

    // Short, wide phones otherwise leave as little as 65 dp for the sketch.
    // Keep tool selection and CUT beside it without changing fullscreen prefs.
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_handleLeave());
      },
      child: Scaffold(
      appBar: _notebookBar(pipeCount: pipeCount, hasComp: hasComp),
      body: LayoutBuilder(builder: (context, space) {
        final side = !_fullscreen && space.maxWidth >= 470 &&
            space.maxWidth > space.maxHeight && space.maxHeight < 420;
        if (side) {
          return SafeArea(top: false, child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: (space.maxWidth * .32).clamp(170.0, 204.0),
                child: ColoredBox(
                  color: cs.surfaceContainerHigh,
                  child: SingleChildScrollView(
                    key: const ValueKey('iso-side-controls'),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (_exportingPdf)
                        LinearProgressIndicator(semanticsLabel: _tr('Zapisywanie PDF', 'Saving PDF')),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: FilledButton.tonalIcon(
                          key: const ValueKey('iso-select-tool'),
                          icon: const Icon(Icons.expand_more),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          onPressed: _pickLandscapeTool,
                          label: Text(_FullscreenStrip._toolLabel(context, _tool),
                              textAlign: TextAlign.center),
                        ),
                      ),
                      if (locator != null) locator,
                      summary(side: true),
                    ]),
                  ),
                ),
              ),
              canvas,
            ],
          ));
        }
        return Column(
        children: [
          if (_exportingPdf)
            LinearProgressIndicator(semanticsLabel: _tr('Zapisywanie PDF', 'Saving PDF')),
          // P2-04: in fullscreen mode the full toolbar collapses to a 40 dp
          // strip with a tap-to-expand affordance. The slim strip still shows
          // the active tool so the welder doesn't lose context.
          if (_fullscreen)
            _FullscreenStrip(
              tool: _tool,
              cs: cs,
              onExpand: () => _setFullscreen(false),
            )
          else
            _Toolbar(
                tool: _tool,
                onTool: (t) => setState(() => _tool = t),
                cs: cs),
          canvas,
          if (_fullscreen && locator != null)
            SafeArea(top: false, child: locator),
          if (!_fullscreen) summary(),
        ],
      );
      }),
    ),
    );
  }

  Future<void> _pickLandscapeTool() async {
    final picked = await showOwnerBoundBottomSheet<_Tool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .92),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 18, end: 6),
              child: Row(children: [
                Expanded(child: Text(_tr('Narzędzia ISO', 'ISO tools'),
                    style: Theme.of(ctx).textTheme.titleMedium)),
                IconButton(
                  key: const ValueKey('iso-close-tools'),
                  tooltip: _tr('Zamknij', 'Close'),
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close),
                ),
              ]),
            ),
            Flexible(child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              child: _Toolbar(tool: _tool, cs: Theme.of(ctx).colorScheme,
                  expanded: true, onTool: (value) => Navigator.pop(ctx, value)),
            )),
          ]),
        ),
      ),
    );
    if (mounted && !_sessionFrozen && picked != null) {
      setState(() => _tool = picked);
    }
  }

  // ── P1-46 — Semantic gesture proxies ────────────────────────────────────────
  //
  // The canvas Semantics node exposes button-like onTap / onLongPress so
  // screen readers and Switch Access can drive the same gestures the welder
  // would normally use with a finger. We map both to the centre of the
  // rendered canvas because the assistive event has no localPosition.

  Offset? _semanticCanvasCentre() {
    final ctx = _canvasKey.currentContext;
    final renderObj = ctx?.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final size = renderObj.size;
    return Offset(size.width / 2, size.height / 2);
  }

  void _semanticCanvasTap() {
    final centre = _semanticCanvasCentre();
    if (centre == null) return;
    _tapUp(TapUpDetails(
      kind: PointerDeviceKind.touch,
      localPosition: centre,
    ));
  }

  void _semanticCanvasLongPress() {
    final centre = _semanticCanvasCentre();
    if (centre == null) return;
    _longPress(LongPressStartDetails(
      localPosition: centre,
      globalPosition: centre,
    ));
  }
}

// ─── P2-04 — Slim fullscreen toolbar strip ──────────────────────────────────
//
// 40 dp tall replacement for [_Toolbar] when fullscreen is on. Shows the
// active tool's icon + label and a tap target that exits fullscreen so the
// welder can swap tools without diving into the popup.
class _FullscreenStrip extends StatelessWidget {
  final _Tool tool;
  final ColorScheme cs;
  final VoidCallback onExpand;
  const _FullscreenStrip({
    required this.tool,
    required this.cs,
    required this.onExpand,
  });

  @override
  Widget build(BuildContext context) {
    final label = _toolLabel(context, tool);
    return Semantics(
      button: true,
      label: context.tr(
          pl: 'Rozwiń pasek narzędzi — aktywne: $label',
          en: 'Expand toolbar — active: $label'),
      child: InkWell(
        onTap: onExpand,
        child: Container(
          height: 40,
          color: cs.surfaceContainerHigh,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(Icons.fullscreen_exit,
                  size: 18, color: cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                context.tr(pl: 'Aktywne:', en: 'Active:'),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                context.tr(
                    pl: 'Dotknij aby rozwinąć',
                    en: 'Tap to expand'),
                style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _toolLabel(BuildContext context, _Tool t) {
    switch (t) {
      case _Tool.pipe:
        return context.tr(pl: 'Rura', en: 'Pipe');
      case _Tool.thin:
        return context.tr(pl: 'Linia', en: 'Line');
      case _Tool.dashed:
        return context.tr(pl: 'Ukryta', en: 'Hidden');
      case _Tool.elbow90:
        return context.tr(pl: 'Kolano 90°', en: 'Elbow 90°');
      case _Tool.elbow45:
        return context.tr(pl: 'Kolano 45°', en: 'Elbow 45°');
      case _Tool.tee:
        return context.tr(pl: 'Trójnik', en: 'Tee');
      case _Tool.olet:
        return context.tr(pl: 'Olet', en: 'Olet');
      case _Tool.reducer:
        return context.tr(pl: 'Redukcja', en: 'Reducer');
      case _Tool.flange:
        return context.tr(pl: 'Kołnierz', en: 'Flange');
      case _Tool.blindFlange:
        return context.tr(pl: 'Ślepy', en: 'Blind');
      case _Tool.cap:
        return context.tr(pl: 'Zaślepka', en: 'Cap');
      case _Tool.gateValve:
        return context.tr(pl: 'Zasuwa', en: 'Gate valve');
      case _Tool.ballValve:
        return context.tr(pl: 'Kulowy', en: 'Ball valve');
      case _Tool.checkValve:
        return context.tr(pl: 'Zwrotny', en: 'Check valve');
      case _Tool.globeValve:
        return context.tr(pl: 'Grzybek', en: 'Globe valve');
      case _Tool.butterflyValve:
        return context.tr(pl: 'Motylek', en: 'Butterfly');
      case _Tool.weld:
        return context.tr(pl: 'Spoina W', en: 'Shop weld');
      case _Tool.fieldWeld:
        return context.tr(pl: 'Spoina M', en: 'Field weld');
      case _Tool.support:
        return context.tr(pl: 'Podpora', en: 'Support');
      case _Tool.instrument:
        return context.tr(pl: 'Instrument', en: 'Instrument');
      case _Tool.spoolBreak:
        return context.tr(pl: 'Podział', en: 'Spool break');
      case _Tool.northArrow:
        return context.tr(pl: 'Północ', en: 'North');
      case _Tool.flowArrow:
        return context.tr(pl: 'Przepływ', en: 'Flow');
      case _Tool.text:
        return context.tr(pl: 'Tekst', en: 'Text');
    }
  }
}

// ─── Toolbar ──────────────────────────────────────────────────────────────────

class _Toolbar extends StatelessWidget {
  final _Tool tool;
  final ValueChanged<_Tool> onTool;
  final ColorScheme cs;
  final bool expanded;
  const _Toolbar({required this.tool, required this.onTool, required this.cs, this.expanded = false});

  @override
  Widget build(BuildContext context) {
    final lineItems = <(_Tool, IconData, String)>[
      (_Tool.pipe,   Icons.remove,          context.tr(pl: 'Rura',   en: 'Pipe')),
      (_Tool.thin,   Icons.horizontal_rule, context.tr(pl: 'Linia',  en: 'Line')),
      (_Tool.dashed, Icons.more_horiz,      context.tr(pl: 'Ukryta', en: 'Hidden')),
    ];
    final fittingItems = <(_Tool, IconData, String)>[
      (_Tool.elbow90,        Icons.turn_right,            context.tr(pl: 'Kolano 90°', en: 'Elbow 90°')),
      (_Tool.elbow45,        Icons.turn_slight_right,     context.tr(pl: 'Kolano 45°', en: 'Elbow 45°')),
      (_Tool.tee,            Icons.call_split,            context.tr(pl: 'Trójnik',    en: 'Tee')),
      (_Tool.olet,           Icons.arrow_drop_up,         context.tr(pl: 'Olet',       en: 'Olet')),
      (_Tool.reducer,        Icons.compress,              context.tr(pl: 'Redukcja',   en: 'Reducer')),
      (_Tool.flange,         Icons.view_column_outlined,  context.tr(pl: 'Kołnierz',   en: 'Flange')),
      (_Tool.blindFlange,    Icons.stop_circle_outlined,  context.tr(pl: 'Ślepy',      en: 'Blind')),
      (_Tool.cap,            Icons.crop_square,           context.tr(pl: 'Zaślepka',   en: 'Cap')),
      (_Tool.gateValve,      Icons.settings_input_svideo, context.tr(pl: 'Zasuwa',     en: 'Gate v.')),
      (_Tool.ballValve,      Icons.circle,                context.tr(pl: 'Kulowy',     en: 'Ball v.')),
      (_Tool.checkValve,     Icons.play_arrow,            context.tr(pl: 'Zwrotny',    en: 'Check v.')),
      (_Tool.globeValve,     Icons.adjust,                context.tr(pl: 'Grzybek',    en: 'Globe v.')),
      (_Tool.butterflyValve, Icons.disc_full,             context.tr(pl: 'Motylek',    en: 'Butterfly')),
      (_Tool.weld,           Icons.radio_button_unchecked,context.tr(pl: 'Spoina W',   en: 'Shop weld')),
      (_Tool.fieldWeld,      Icons.radio_button_checked,  context.tr(pl: 'Spoina M',   en: 'Field weld')),
      (_Tool.support,        Icons.change_history,        context.tr(pl: 'Podpora',    en: 'Support')),
      (_Tool.instrument,     Icons.circle_outlined,       context.tr(pl: 'Instrument', en: 'Instrument')),
      (_Tool.spoolBreak,     Icons.content_cut,           context.tr(pl: 'Podział',    en: 'Spool brk')),
    ];
    final annoItems = <(_Tool, IconData, String)>[
      (_Tool.northArrow, Icons.navigation, context.tr(pl: 'Północ',   en: 'North')),
      (_Tool.flowArrow,  Icons.east,       context.tr(pl: 'Przepływ', en: 'Flow')),
      (_Tool.text,       Icons.text_fields,context.tr(pl: 'Tekst',    en: 'Text')),
    ];

    Widget chip((_Tool, IconData, String) e) {
      final sel = tool == e.$1;
      // P1-46: wrap each toolbar chip in `Semantics(selected, button)` so
      // screen readers announce "wybrane / selected" on the active tool.
      return Semantics(
        selected: sel,
        button: true,
        label: e.$3,
        child: GestureDetector(
          onTap: () => onTool(e.$1),
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            // 48 dp touch target — the chips were ~27 dp tall, too small for
            // a gloved finger.
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            alignment: expanded ? null : Alignment.center,
            decoration: BoxDecoration(
              color: sel ? cs.primaryContainer : Colors.transparent,
              // const-hoisted: chip radius is fixed, avoid 24x BorderRadius
              // re-allocations per toolbar rebuild.
              borderRadius: const BorderRadius.all(Radius.circular(20)),
              border: Border.all(
                color: sel ? cs.primary : cs.outlineVariant,
                width: sel ? 1.5 : 1.0,
              ),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              // P1-46: chip glyph is decorative — the label conveys identity
              // to assistive tech, so silence the icon.
              ExcludeSemantics(
                child: Icon(e.$2,
                    size: 20,
                    color: sel ? cs.primary : cs.onSurfaceVariant),
              ),
              const SizedBox(width: 6),
              Text(e.$3,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: sel ? FontWeight.bold : FontWeight.normal,
                  color: sel ? cs.primary : cs.onSurface,
                )),
            ]),
          ),
        ),
      );
    }

    Widget groupLabel(String s) => Semantics(
          header: true,
          child: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Text(s,
                style: TextStyle(
                    fontSize: 10,
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w700)),
          ),
        );

    if (expanded) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        groupLabel(context.tr(pl: 'LINIE', en: 'LINES')),
        Wrap(children: lineItems.map(chip).toList()),
        const SizedBox(height: 8),
        groupLabel(context.tr(pl: 'KSZTAŁTKI', en: 'FITTINGS')),
        Wrap(children: fittingItems.map(chip).toList()),
        const SizedBox(height: 8),
        groupLabel(context.tr(pl: 'OPISY', en: 'ANNOTATIONS')),
        Wrap(children: annoItems.map(chip).toList()),
      ]);
    }

    // P1-06 — Right-edge fade gradient on horizontal toolbar scroll strips
    // signals there's more content off-screen (Duplex/Inconel chips hidden
    // beyond the viewport never gate safety checks otherwise). ShaderMask
    // with BlendMode.dstIn keeps the content where the shader alpha is high
    // and fades it out toward the right edge.
    Widget fadeRight(Widget child) => ShaderMask(
          shaderCallback: (Rect bounds) => const LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            stops: [0.0, 0.88, 1.0],
            colors: [Colors.black, Colors.black, Colors.transparent],
          ).createShader(bounds),
          blendMode: BlendMode.dstIn,
          child: child,
        );

    return Container(
      color: cs.surfaceContainerHigh,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        fadeRight(
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(8, 5, 8, 2),
            child: Row(children: [
              groupLabel(context.tr(pl: 'LINIE', en: 'LINES')),
              ...lineItems.map(chip),
              const SizedBox(width: 10),
              Container(width: 1, height: 20, color: cs.outlineVariant),
              const SizedBox(width: 10),
              groupLabel(context.tr(pl: 'KSZTAŁTKI', en: 'FITTINGS')),
              ...fittingItems.map(chip),
            ]),
          ),
        ),
        fadeRight(
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 5),
            child: Row(children: [
              groupLabel(context.tr(pl: 'OPISY', en: 'ANNOTATIONS')),
              ...annoItems.map(chip),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ─── App-bar action ───────────────────────────────────────────────────────────

/// One app-bar action: the button the bar shows, and how it reads as a row
/// of the „Więcej” menu when a narrow bar has no room for it.
class _BarAction {
  const _BarAction({
    required this.rank,
    required this.button,
    this.icon,
    this.label,
    this.onMenu,
  });

  /// Lower stays on a narrow bar longer.
  final int rank;
  final Widget button;
  final IconData? icon;

  /// Menu row text; null = the action never leaves the bar.
  final String? label;

  /// Runs the action from the menu ([anchor] = the „Więcej” button);
  /// null = disabled, exactly when the button is.
  final void Function(BuildContext anchor)? onMenu;
}

// ─── Summary bar ──────────────────────────────────────────────────────────────

class _SummaryBar extends StatelessWidget {
  final Widget? locator;
  final _Tool tool;
  final int pipeCount;
  final VoidCallback onAddPipe;
  final VoidCallback onCutList;
  final bool showAdd;
  final int dimensioned;
  final String totalCut;
  final ColorScheme cs;
  final bool side;
  const _SummaryBar({
    required this.side,
    required this.locator,
    required this.tool,
    required this.pipeCount,
    required this.onAddPipe,
    required this.onCutList,
    required this.showAdd,
    required this.dimensioned,
    required this.totalCut,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final String hint;
    if (tool.isLine) {
      hint = context.tr(
          pl: 'Przeciągnij i wpisz ISO. Dotknij, by edytować. Przytrzymaj, by usunąć.',
          en: 'Drag and enter ISO. Tap to edit. Hold to remove.');
    } else if (tool.isText) {
      hint = context.tr(
          pl: 'Dotknij, by dodać lub edytować tekst. Przytrzymaj, by usunąć.',
          en: 'Tap to add or edit text. Hold to remove.');
    } else if (tool == _Tool.spoolBreak) {
      hint = context.tr(
          pl: 'Postaw na rurze, by podzielić rurociąg na spoole (SP-001…) wysyłane osobno do montażu',
          en: 'Place on a pipe to split the route into spools (SP-001…) shipped separately to the site');
    } else if (tool == _Tool.elbow90) {
      hint = context.tr(
          pl: 'Dotknij końca rury, wybierz wylot i dotknij kolana, by ustawić DN.',
          en: 'Tap a pipe end, choose the outlet and tap the elbow to set DN.');
    } else if (tool == _Tool.elbow45) {
      // Re-tapping a placed elbow opens its DN/type/CTE spec sheet
      // (needed for the CUT take-out), NOT the generic rotate-again
      // behaviour — without this hint the spec dialog feels hidden.
      hint = context.tr(
          pl: 'Dotknij, by dodać. Dotknij ponownie, by ustawić DN i typ (CTE). Przytrzymaj, by usunąć.',
          en: 'Tap to place. Tap again to set DN and type (CTE). Hold to remove.');
    } else if (tool == _Tool.reducer) {
      hint = context.tr(
          pl: 'Dotknij redukcji, by zmienić DN, długość, typ lub obrót.',
          en: 'Tap a reducer to change its sizes, length, type or rotation.');
    } else if (tool == _Tool.tee) {
      hint = context.tr(
          pl: 'Dotknij, by dodać. Dotknij ponownie, by ustawić DN przelotu i odgałęzienia (C/M) lub obrót. Przytrzymaj, by usunąć.',
          en: 'Tap to place. Tap again to set run and branch DN (C/M) or rotate. Hold to remove.');
    } else {
      hint = context.tr(
          pl: 'Dotknij, by dodać. Dotknij ponownie, by obrócić. Przytrzymaj, by usunąć.',
          en: 'Tap to place. Tap again to rotate. Hold to remove.');
    }

    final inset = MediaQuery.paddingOf(context);
    return Container(
      color: cs.surfaceContainerHigh,
      padding: EdgeInsets.fromLTRB(12 + inset.left, 6, 12 + inset.right, 6 + inset.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pipeCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              // One line with the total pushed right when both fit; on a
              // narrow phone or with large text the total moves to its own
              // line instead of overflowing. Never truncated — it is the
              // number the fitter saws from.
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 2,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.content_cut, size: 14, color: cs.primary),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '${context.tr(pl: 'Odcinki', en: 'Segments')}: '
                            '$dimensioned/$pipeCount',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '${context.tr(pl: 'Suma CUT', en: 'Total CUT')}: '
                      '$totalCut',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: cs.primary),
                    ),
                  ],
                ),
              ),
            ),
          // Never cover a dimension or an elbow label with the editing
          // controls. Share the existing action row on narrow devices.
          if (locator != null)
            Row(children: [
              Expanded(flex: 2, child: locator!),
              IconButton(
                tooltip: context.tr(pl: 'Dodaj odcinek', en: 'Add pipe'),
                onPressed: onAddPipe,
                icon: const Icon(Icons.add),
              ),
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  onPressed: onCutList,
                  child: Text(context.tr(pl: 'Lista cięć', en: 'Cut list'),
                      textAlign: TextAlign.center),
                ),
              ),
            ])
          else if (showAdd)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: onAddPipe,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(context.tr(pl: 'Dodaj odcinek', en: 'Add pipe')),
                ),
                if (pipeCount > 0)
                  TextButton.icon(
                    onPressed: onCutList,
                    icon: const Icon(Icons.content_cut, size: 18),
                    label: Text(context.tr(pl: 'Lista cięć', en: 'Cut list')),
                  ),
              ],
            ),
          if (!showAdd || !tool.isLine)
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(
              tool.isComp ? Icons.info_outline : Icons.touch_app_outlined,
              size: 14,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, anim) =>
                    FadeTransition(opacity: anim, child: child),
                child: Text(hint,
                  key: ValueKey<String>(hint),
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  maxLines: side ? null : MediaQuery.sizeOf(context).height > 500 ? 3 : 2,
                  textAlign: TextAlign.center,
                  overflow: side ? TextOverflow.visible : TextOverflow.ellipsis),
              ),
            ),
          ]),
        ],
      ),
    );
  }
}

// ─── Painter ──────────────────────────────────────────────────────────────────

/// A pipe stroke in [color]. A faint tint matches the axis tag colour so
/// I/II/III are distinguishable from a quick visual scan even without
/// reading the chips; an off-axis line tints with [primary].
void _paintPipeStroke(
    Canvas canvas, Offset a, Offset b, Color color, Color primary) {
  final axis = _classifyAxis(a, b);
  final tint = axis == _Axis.off ? primary : axis.ink(Brightness.dark);
  // Mix tint with primary so it's only a subtle cast.
  final strokeColor = Color.lerp(color, tint, 0.35) ?? color;
  canvas.drawLine(
      a,
      b,
      Paint()
        ..color = strokeColor
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round);
  canvas.drawCircle(a, 5.5, Paint()..color = strokeColor);
  canvas.drawCircle(b, 5.5, Paint()..color = strokeColor);
}

/// The voice-command preview: the pipe being drawn, half-transparent, with a
/// dot on its growing end. Its own layer, repainted straight from
/// [ghost] — a preview step neither rebuilds the screen nor repaints the
/// drawing under it.
class _GhostPainter extends CustomPainter {
  _GhostPainter({
    required this.ghost,
    required this.viewOffset,
    required this.viewScale,
    required this.primary,
  }) : super(repaint: ghost);

  final ValueListenable<(Offset, Offset)?> ghost;
  final Offset viewOffset;
  final double viewScale;
  final Color primary;

  /// Paint calls, for the test that the preview actually animates.
  static int debugPaints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    final g = ghost.value;
    if (g == null) return;
    debugPaints++;
    final (a, b) = g;
    canvas.save();
    canvas.translate(viewOffset.dx, viewOffset.dy);
    canvas.scale(viewScale);
    _paintPipeStroke(canvas, a, b, primary.withValues(alpha: 0.5), primary);
    canvas.drawCircle(b, 6.5, Paint()..color = primary.withValues(alpha: 0.75));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GhostPainter old) =>
      !identical(ghost, old.ghost) ||
      viewOffset != old.viewOffset ||
      viewScale != old.viewScale ||
      primary != old.primary;
}

/// Avoid attaching a catalogue radius to a custom or unconfirmed take-out.
int? isoMatchedElbowRadiusMm(int dn, String subtype, int? cteMm) {
  if (cteMm == null || cteMm <= 0 ||
      cteMm != isoStandardElbowCteMm(dn, subtype)) {
    return null;
  }
  final family = subtype == 'lr90' || subtype == 'lr45' ? 'lr90' : 'sr90';
  final radius = isoStandardElbowCteMm(dn, family);
  return radius > 0 ? radius : null;
}

/// A manual CTE is sufficient to calculate the cut even without DN. Distinguish
/// missing identification from missing take-out data in the sketch and PDF.
String? isoElbowWarning({required int? dn, required int? cteMm, required bool english}) {
  final hasSize = dn != null && dn > 0;
  if (cteMm == null || cteMm <= 0) {
    if (hasSize) return english ? 'Missing CTE' : 'Brak CTE';
    return english ? 'Missing DN and CTE' : 'Brak DN i CTE';
  }
  if (hasSize) return null;
  return english ? 'Missing DN' : 'Brak DN';
}

/// A dimension can still intersect a corner panel when every candidate
/// location is occupied. Prefer hiding that panel to hiding a digit of CUT.
bool isoOverlayObscuresLabels(
  Rect panel,
  Iterable<Rect> labels, {
  required double scale,
  required Offset offset,
}) {
  final worldPanel = ((panel.topLeft - offset) / scale) & (panel.size / scale);
  return labels.any(worldPanel.inflate(2).overlaps);
}

/// Checks the stroke, including segments crossing the panel with both
/// endpoints outside. A diagonal's bounding box alone hides too many panels.
bool isoOverlayObscuresPipe(Rect panel, Offset a, Offset b, {
  required double scale,
  required Offset offset,
  bool insulated = false,
}) {
  final bounds = panel.inflate((insulated ? 11 : 6) * scale);
  final start = a * scale + offset;
  final delta = (b - a) * scale;
  var first = 0.0;
  var last = 1.0;
  bool clip(double origin, double step, double low, double high) {
    if (step == 0) return origin >= low && origin <= high;
    final t1 = (low - origin) / step;
    final t2 = (high - origin) / step;
    first = math.max(first, math.min(t1, t2));
    last = math.min(last, math.max(t1, t2));
    return first <= last;
  }
  return clip(start.dx, delta.dx, bounds.left, bounds.right) &&
      clip(start.dy, delta.dy, bounds.top, bounds.bottom);
}

class _Painter extends CustomPainter {
  final List<_Item> items;
  final int version; // ticks on every mutation so shouldRepaint catches it
  final Offset? dragA, dragB;
  final _Tool tool;
  final double s;
  final ColorScheme cs;
  final _AxisMapping? mapping;
  final String projectName;
  final bool axisLock;
  final bool showStatusBox;
  final bool showColorLegend;
  final Rect? compassArea;
  final String slopeKeyLabel;
  final bool paperMode;
  final bool printMode;
  final Offset viewOffset;
  final double viewScale;

  /// CUT length per pipe segment, in millimetres, already resolved by
  /// [prefab.PrefabEngine] in the screen state.
  ///
  /// WHY IT IS PASSED IN: the painter has no access to `_items`-wide context
  /// (auto take-outs, DimRef, mid-run components), so it used to run its OWN
  /// shorter formula — ISO minus hand-typed deducts minus elbow CTEs. The
  /// drawing and the cut list under it therefore disagreed, and the PDF
  /// export put both numbers on one sheet: 2000 on the dimension line, 1696
  /// in the table. There is now exactly one calculation and the painter only
  /// renders its result. Missing key ⇒ nothing to render, never a fallback
  /// formula.
  final Map<_Seg, double> cutBySeg;
  final Map<_Seg, int> displayedDn;
  final Set<int> reversedForReading;

  /// Segments whose CUT is drawn but not yet to be trusted (a reference
  /// never picked at a flange / valve, a header drawn in two at an olet):
  /// painted in the warning colour with a "?".
  final Set<_Seg> doubtful;
  final bool hasUnconfirmedCuts;

  final bool english;

  // At the automatic close-up only the requested run gets numbers.
  // Panning, zooming, fitting the whole sketch and export show all runs.
  final _Seg? focusedPipe;

  const _Painter({
    required this.items,
    this.focusedPipe,
    required this.version,
    required this.dragA,
    required this.dragB,
    required this.tool,
    required this.s,
    required this.cs,
    required this.mapping,
    required this.projectName,
    required this.cutBySeg,
    required this.displayedDn,
    required this.reversedForReading,
    this.doubtful = const {},
    this.hasUnconfirmedCuts = false,
    required this.english,
    this.axisLock = false,
    this.showStatusBox = true,
    this.showColorLegend = true,
    this.compassArea,
    this.slopeKeyLabel = 'slope',
    this.paperMode = false,
    this.printMode = false,
    this.viewOffset = Offset.zero,
    this.viewScale = 1.0,
  });

  /// Background colour — white in paper mode, theme surface otherwise.
  /// Centralised so every paint path uses the same lookup; lets the rest of
  /// the painter stay agnostic about which mode it is rendering in.
  Color get _bgColor =>
      printMode ? Colors.white : paperMode ? const Color(0xFFFAF9F2) : cs.surface;

  /// Foreground "ink" colour — black-ish in paper mode for classic engineering
  /// paper look; theme primary in dark mode.
  Color get _inkColor =>
      paperMode ? const Color(0xFF1A1A1A) : cs.primary;

  /// Grid colour — soft gray in paper mode, theme onSurface low alpha
  /// in dark mode.
  Color get _gridColor =>
      paperMode
          ? const Color(0x33606060)
          : cs.onSurface.withValues(alpha: 0.10);

  static const _sqrt3 = 1.7320508075688772;

  @override
  void paint(Canvas canvas, Size size) {
    _drawBg(canvas, size);
    // World-space layers go through the viewport transform so pan / zoom
    // moves the drawing under the fixed overlays (status box + legend stay
    // anchored to screen edges in their original screen coords).
    canvas.save();
    canvas.translate(viewOffset.dx, viewOffset.dy);
    canvas.scale(viewScale);
    if (!printMode) _drawGrid(canvas, size);
    final labels = _drawItems(canvas, size);
    if (dragA != null && dragB != null) _drawPreview(canvas);
    canvas.restore();
    bool clear(Rect panel) => !isoOverlayObscuresLabels(
          panel, labels, scale: viewScale, offset: viewOffset);
    if (_statusFits(size) && clear(_statusArea(size))) {
      _drawTitleBlock(canvas, size);
    }
    // P2-04: legend visibility now driven by the user toggle + the
    // auto-hide threshold computed in the parent build().
    if (_legendFits(size) && clear(_legendArea(size))) {
      _drawColorLegend(canvas, size);
    }
  }

  // Let the sketch take priority if a pipe or fitting would be hidden under a
  // fixed overlay. The summary remains available below the canvas.
  bool _coversSketch(Rect area) {
    for (final item in items) {
      if (item is _Comp && area.inflate(18 * viewScale)
          .contains(item.pos * viewScale + viewOffset)) {
        return true;
      }
      if (item is _Seg && item.t == _Tool.pipe &&
          isoOverlayObscuresPipe(area, item.a, item.b,
              scale: viewScale, offset: viewOffset, insulated: item.insulated)) {
        return true;
      }
    }
    return false;
  }

  Rect _statusArea(Size size) => Rect.fromLTWH(0, size.height - 110, 184, 110);
  Rect _legendArea(Size size) =>
      Rect.fromLTWH(size.width - 80, size.height - 88, 80, 88);

  bool _statusFits(Size size) => showStatusBox && size.width >= 184 && size.height >= 110 && !_coversSketch(_statusArea(size));
  bool _legendFits(Size size) => showColorLegend && size.width >= 80 && size.height >= 88 && !_coversSketch(_legendArea(size));

  void _drawColorLegend(Canvas canvas, Size size) {
    const boxW = 60.0;
    const boxH = 72.0;
    const margin = 12.0;
    final ox = size.width - boxW - margin;
    final oy = size.height - boxH - margin;
    final rect = Rect.fromLTWH(ox, oy, boxW, boxH);

    canvas.drawRect(rect, Paint()..color = cs.surface.withValues(alpha: 0.9));
    canvas.drawRect(
      rect,
      Paint()
        ..color = cs.primary.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final rows = [
      for (final axis in const [_Axis.i, _Axis.ii, _Axis.iii])
        (axis.ink(cs.brightness), axis.label),
    ];
    const pad = 6.0;
    const rowH = 14.0;
    const barW = 12.0;
    const barH = 3.0;
    for (int i = 0; i < rows.length; i++) {
      final (color, label) = rows[i];
      final yMid = oy + pad + i * rowH + rowH / 2;
      canvas.drawRect(
        Rect.fromLTWH(ox + pad, yMid - barH / 2, barW, barH),
        Paint()..color = color,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 9,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(ox + pad + barW + 4, yMid - tp.height / 2));
      tp.dispose();
    }
    // Slope row uses error colour to match _drawSlope chip.
    final yMid = oy + pad + rows.length * rowH + rowH / 2;
    canvas.drawRect(
      Rect.fromLTWH(ox + pad, yMid - barH / 2, barW, barH),
      Paint()..color = cs.error,
    );
    final tpSlope = TextPainter(
      text: TextSpan(
        text: slopeKeyLabel,
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: cs.onSurface,
          fontSize: 9,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tpSlope.paint(canvas, Offset(ox + pad + barW + 4, yMid - tpSlope.height / 2));
    tpSlope.dispose();
  }

  /// Title block in the bottom-left corner of the canvas. Real iso drawings
  /// always have one in the corner with the line number, date, sheet number
  /// and total. We get it for free in the PDF export this way (the title
  /// block is part of the painter, not a Flutter widget overlay).
  void _drawTitleBlock(Canvas canvas, Size size) {
    // Single pass over `items` — was three lazy chains (whereType+where+toList
    // for pipes, whereType+where+length for comps). Painter runs on every
    // frame the canvas needs repainting (drag, snap preview, axis lock
    // toggle), so the per-frame allocations added up on routes with 100+
    // items.
    var pipeCount = 0;
    var dimensioned = 0;
    var compCount = 0;
    var hasCut = false;
    double total = 0;
    for (final it in items) {
      if (it is _Seg) {
        if (it.t != _Tool.pipe) continue;
        pipeCount++;
        final c = it.calc;
        if (c == null || c.needsCheck || doubtful.contains(it)) continue;
        dimensioned++;
        // Same engine result the cut list and the summary bar print. The
        // legacy `c.cutMm` shortcut here is what made the title block on the
        // exported PDF disagree with the table printed beneath it. Negative /
        // non-finite rows are excluded from the printed total.
        final v = cutBySeg[it];
        if (v != null && v.isFinite && v > 0) {
          hasCut = true;
          total += v;
        }
      } else if (it is _Comp) {
        if (it.t == _Tool.northArrow || it.t == _Tool.flowArrow) continue;
        compCount++;
      }
    }
    if (pipeCount == 0 && projectName.isEmpty) return;

    final now = DateTime.now();
    final dateStamp =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    final lines = <(String, String)>[
      (projectName.isEmpty ? 'ISO' : 'LINE', projectName.isEmpty ? '—' : projectName),
      ('DATE', dateStamp),
      ('SEG', '$dimensioned / $pipeCount'),
      ('CUT', hasUnconfirmedCuts || !hasCut ? '—' : '${_IsoState._fmtMm(total)} mm'),
      ('BOM', '$compCount'),
    ];

    final pad = 8.0;
    final colW = 38.0;
    final lineH = 13.0;
    final boxW = 168.0;
    final boxH = lines.length * lineH + pad * 2 + 14; // +14 for title row
    final ox = pad;
    final oy = size.height - boxH - pad;
    final rect = Rect.fromLTWH(ox, oy, boxW, boxH);

    canvas.drawRect(rect, Paint()..color = cs.surface.withValues(alpha: 0.92));
    canvas.drawRect(
      rect,
      Paint()
        ..color = cs.primary.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    // Header bar
    final headerRect = Rect.fromLTWH(ox, oy, boxW, 14);
    canvas.drawRect(headerRect, Paint()..color = cs.primary.withValues(alpha: 0.18));

    final tpHeader = TextPainter(
      text: TextSpan(
        text: 'FITTER WELDER PRO · ISO',
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: cs.primary,
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 1.2,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tpHeader.paint(canvas, Offset(ox + pad, oy + 2));

    tpHeader.dispose();
    for (int i = 0; i < lines.length; i++) {
      final y = oy + 14 + pad + i * lineH;
      final tpLabel = TextPainter(
        text: TextSpan(
          text: lines[i].$1,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurfaceVariant,
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpLabel.paint(canvas, Offset(ox + pad, y));
      tpLabel.dispose();
      final tpVal = TextPainter(
        maxLines: 1,
        ellipsis: '…',
        text: TextSpan(
          text: lines[i].$2,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 10,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: boxW - colW - pad * 2);
      tpVal.paint(canvas, Offset(ox + pad + colW, y - 1));
      tpVal.dispose();
    }
  }

  void _drawBg(Canvas canvas, Size size) {
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height),
      Paint()..color = _bgColor,
    );
  }

  void _drawGrid(Canvas canvas, Size size) {
    // Far-out overviews can cover thousands of grid cells per screen pixel.
    // The snapping geometry remains available when zooming back in.
    if (s * viewScale < 6) return;
    final dy = s * _sqrt3 / 2.0;
    final cStep = _sqrt3 * s;
    final gridPaint = Paint()
      ..color = _gridColor
      ..strokeWidth = 0.65;

    // World-space bounds of the currently-visible canvas. The painter was
    // already transformed (translate + scale) before _drawGrid runs, so we
    // paint in world coords here. Drawing the grid over [wL..wR] × [wT..wB]
    // — instead of the screen-fixed [0..w] × [0..h] — fills the entire
    // visible area no matter how far the user has panned or zoomed out.
    // A small margin (one grid step) ensures lines don't visibly clip at
    // the viewport edge when the user pans mid-render.
    final wL = -viewOffset.dx / viewScale - cStep;
    final wT = -viewOffset.dy / viewScale - dy;
    final wR = wL + size.width / viewScale + cStep * 2;
    final wB = wT + size.height / viewScale + dy * 2;

    // Horizontal lines — snap to whole dy steps so the rows line up with
    // the dot lattice regardless of pan position.
    final yStart = (wT / dy).floor() * dy;
    for (double y = yStart; y <= wB; y += dy) {
      canvas.drawLine(Offset(wL, y), Offset(wR, y), gridPaint);
    }

    // Positive-slope diagonals (+60°): y = sqrt3 * x + c, c = y − sqrt3 * x.
    // c at the world corners gives us the range to iterate.
    {
      final cAtTopRight = wT - _sqrt3 * wR;
      final cAtBottomLeft = wB - _sqrt3 * wL;
      int k = (cAtTopRight / cStep).floor();
      while (k * cStep <= cAtBottomLeft) {
        final c = k * cStep;
        // Solve for the two intersections with the world rectangle and
        // clip to the rectangle.
        double x1 = wL, y1 = _sqrt3 * wL + c;
        double x2 = wR, y2 = _sqrt3 * wR + c;
        if (y1 < wT) { y1 = wT; x1 = (wT - c) / _sqrt3; }
        else if (y1 > wB) { y1 = wB; x1 = (wB - c) / _sqrt3; }
        if (y2 < wT) { y2 = wT; x2 = (wT - c) / _sqrt3; }
        else if (y2 > wB) { y2 = wB; x2 = (wB - c) / _sqrt3; }
        if (x1 <= wR && x2 >= wL) {
          canvas.drawLine(Offset(x1, y1), Offset(x2, y2), gridPaint);
        }
        k++;
      }
    }

    // Negative-slope diagonals (−60°): y = −sqrt3 * x + c.
    {
      final cAtTopLeft = wT + _sqrt3 * wL;
      final cAtBottomRight = wB + _sqrt3 * wR;
      int k = (cAtTopLeft / cStep).floor();
      while (k * cStep <= cAtBottomRight) {
        final c = k * cStep;
        double x1 = wL, y1 = -_sqrt3 * wL + c;
        double x2 = wR, y2 = -_sqrt3 * wR + c;
        if (y1 < wT) { y1 = wT; x1 = (c - wT) / _sqrt3; }
        else if (y1 > wB) { y1 = wB; x1 = (c - wB) / _sqrt3; }
        if (y2 < wT) { y2 = wT; x2 = (c - wT) / _sqrt3; }
        else if (y2 > wB) { y2 = wB; x2 = (c - wB) / _sqrt3; }
        if (x1 <= wR && x2 >= wL) {
          canvas.drawLine(Offset(x1, y1), Offset(x2, y2), gridPaint);
        }
        k++;
      }
    }

    // Dot lattice — also covers the world bounds so dots don't disappear
    // when the user pans away from the origin.
    final dotPaint = Paint()
      ..color = paperMode
          ? const Color(0x66606060)
          : cs.onSurface.withValues(alpha: 0.22)
      ..strokeCap = StrokeCap.round;
    final rowStart = (wT / dy).floor();
    final rowEnd = (wB / dy).ceil();
    final colStart = (wL / s).floor() - 1;
    final colEnd = (wR / s).ceil() + 1;
    for (int row = rowStart; row <= rowEnd; row++) {
      final y = row * dy;
      final xOff = (row.abs() % 2 == 0) ? 0.0 : s / 2.0;
      for (int col = colStart; col <= colEnd; col++) {
        canvas.drawCircle(Offset(col * s + xOff, y), 1.5, dotPaint);
      }
    }
  }

  Iterable<Rect> _drawItems(Canvas canvas, Size size) {
    final viewport = (-viewOffset / viewScale) & (size / viewScale);
    final chain = items.whereType<_Seg>().where((p) => p.t == _Tool.pipe).length >= 4 &&
        items.whereType<_Comp>().where((c) => c.t == _Tool.elbow90 || c.t == _Tool.elbow45).length >= 2;
    final compact = chain || displayedDn.length >= 4 || items.whereType<_Seg>().any(
        (p) => p.t == _Tool.pipe && (p.b - p.a).distance <= s * 2.01);
    final occupied = <Rect>[
      if (compassArea case final area?)
        ((area.topLeft - viewOffset) / viewScale) & (area.size / viewScale),
      // A dimension belongs next to its pipe. On the phone let paint()
      // hide optional panels instead of pushing it across another run.
      if ((printMode || compact) && _statusFits(size))
        Rect.fromLTWH(viewport.left, viewport.bottom - 110 / viewScale,
            184 / viewScale, 110 / viewScale),
      if ((printMode || compact) && _legendFits(size))
        Rect.fromLTWH(viewport.right - 80 / viewScale, viewport.bottom - 88 / viewScale,
            80 / viewScale, 88 / viewScale),
      for (final c in items.whereType<_Comp>())
        if (c.t.isWeld)
          Rect.fromCircle(center: c.pos, radius: 6)
        else ...[
          Rect.fromCircle(center: c.pos, radius: 16),
          if (!c.hasScanTag) Rect.fromCircle(center: _jointPoint(c), radius: 9),
        ],
    ];
    for (final it in items) {
      if (it is _Seg) _drawSeg(canvas, it.a, it.b, it.t, alpha: 1.0);
    }
    // Skip reserved panels and fitting anchors, retaining actual label
    // positions chosen below, including any least-overlap fallback.
    final firstLabel = occupied.length;
    // Insulation overlay — drawn after main pipes so cladding sits outside.
    for (final it in items) {
      if (it is _Seg && it.t == _Tool.pipe && it.insulated) {
        _drawInsulationOverlay(canvas, it);
      }
    }
    // Auto-weld marker — small open circle at every collinear pipe junction
    // (two pipe segments end at the same point with no fitting between them).
    // Tells the fitter "here goes a shop butt weld" without forcing them to
    // place a weld component manually.
    _drawAutoWelds(canvas);
    // Axis label on every pipe — small chip at midpoint, opposite side from
    // the dimension chip if the segment has one. Off-axis lines get a warning
    // colour to flag drafting errors (sloped pipes are rare in iso).
    final pipes = items.whereType<_Seg>().where((p) => p.t == _Tool.pipe).indexed.toList();
    // Give branches first choice of space beside a horizontal header.
    // Keep the original route numbering regardless of paint order.
    if (compact && displayedDn.isNotEmpty && !chain) {
      pipes.sort((a, b) {
        bool level(_Seg p) => (p.a.dy - p.b.dy).abs() < .01;
        if (level(a.$2) == level(b.$2)) return a.$1.compareTo(b.$1);
        return level(a.$2) ? 1 : -1;
      });
    }
    bool showDimensions(_Seg pipe) =>
        focusedPipe == null || identical(pipe, focusedPipe);
    for (final (index, it) in pipes) {
      if (!showDimensions(it)) continue;
      if (compact && it.calc != null) {
        _drawDim(canvas, it, occupied, viewport, pipeNumber: index + 1);
      } else {
        _drawAxisTag(canvas, it, index + 1, occupied);
      }
    }
    for (final it in items) {
      if (it is _Seg && showDimensions(it) &&
          it.calc != null && (!compact || it.t != _Tool.pipe)) {
        _drawDim(canvas, it, occupied, viewport);
      }
    }
    for (final it in items) {
      if (it is _Seg && showDimensions(it) && it.hasSlope) _drawSlope(canvas, it);
    }
    for (final it in items.whereType<_Comp>()) {
      _drawComp(canvas, it);
    }
    // Never pull an off-screen fitting's label into the close-up of
    // another pipe. Its leader has no visible anchor there and the box
    // can cover the selected ISO or CUT. Keep every item for export.
    final visibleFittings = items.whereType<_Comp>().where(
        (part) => printMode || viewport.contains(part.pos));
    // Reserve room beside the weld before placing the larger fitting cards.
    for (final it in visibleFittings) {
      if (it.t.isWeld && it.label.isNotEmpty) {
        _drawCompLabel(canvas, it, viewport, occupied);
      }
    }
    for (final it in visibleFittings) {
      if (it.hasScanTag && !it.isElbow) {
        _drawScanJunction(canvas, it, viewport, occupied);
      } else if (!it.t.isWeld && it.label.isNotEmpty && !it.hasScanTag) {
        _drawCompLabel(canvas, it, viewport, occupied);
      }
      if (it.isElbow && (it.dn ?? 0) > 0) {
        _drawElbowSpecLabel(canvas, it, viewport, occupied);
      }
      _drawMissingDataRing(canvas, it, viewport, occupied);
    }
    _drawJointLabels(canvas);
    _drawSpoolNumbers(canvas);
    for (final it in items) {
      if (it is _Note) _drawNote(canvas, it);
    }
    return occupied.skip(firstLabel);
  }

  /// Sequential SP-001, SP-002 … tags on every spool break so the prefab
  /// shop can track each spool through fabrication. Same reading-order sort
  /// as _drawJointLabels; chip sits ABOVE the symbol to clear any joint
  /// circle that lives in the lower-left.
  void _drawSpoolNumbers(Canvas canvas) {
    final breaks = <_Comp>[];
    for (final it in items) {
      if (it is _Comp && it.t == _Tool.spoolBreak) breaks.add(it);
    }
    if (breaks.isEmpty) return;
    breaks.sort((a, b) {
      final dy = a.pos.dy.compareTo(b.pos.dy);
      if (dy != 0) return dy;
      return a.pos.dx.compareTo(b.pos.dx);
    });
    for (int i = 0; i < breaks.length; i++) {
      final c = breaks[i];
      final label = 'SP-${(i + 1).toString().padLeft(3, '0')}';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.tertiary,
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.3,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = c.pos + Offset(0, -s * 0.55);
      final rect = Rect.fromCenter(
          center: pos, width: tp.width + 6, height: tp.height + 3);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = cs.surface,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()
          ..color = cs.tertiary.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }
  }

  /// Auto-derived alphabetic joint labels (A, B, C … Z, AA, AB …) sitting in
  /// a tiny circle next to every non-weld, non-arrow component. Mirrors the
  /// way a real ASME iso tags joints for cross-referencing with the BOM and
  /// weld map. Sort order is top-to-bottom, left-to-right so the alphabet
  /// runs across the drawing in reading order. Index-based assignment is
  /// recomputed every frame — no storage on _Comp.
  Offset _jointPoint(_Comp c) {
    // Keep the letter off both legs, especially an open outlet pointing
    // down-left. There is no pipe beyond that stub to reveal its direction.
    final downLeft = c.isElbow && (c.dir == 4 || c.dir2 == 4);
    final downRight = c.isElbow && (c.dir == 5 || c.dir2 == 5);
    return c.pos + (downLeft && downRight
        ? Offset(0, -s * .5)
        : Offset(s * (downLeft ? .42 : -.42), s * .4));
  }

  void _drawJointLabels(Canvas canvas) {
    final tagged = <_Comp>[];
    for (final it in items) {
      if (it is! _Comp) continue;
      if (it.t.isWeld) continue;
      if (it.t == _Tool.northArrow ||
          it.t == _Tool.flowArrow ||
          it.t == _Tool.text) {
        continue;
      }
      tagged.add(it);
    }
    tagged.sort((a, b) {
      final dy = a.pos.dy.compareTo(b.pos.dy);
      if (dy != 0) return dy;
      return a.pos.dx.compareTo(b.pos.dx);
    });

    for (int i = 0; i < tagged.length; i++) {
      final c = tagged[i];
      // Imported fittings already carry their scan ID on the callout.
      // Keep other joints in their existing reading order.
      if (c.hasScanTag) continue;
      final letter = _alphaLabel(i);
      final pos = _jointPoint(c);
      const r = 7.5;
      canvas.drawCircle(pos, r, Paint()..color = cs.surface);
      canvas.drawCircle(
        pos,
        r,
        Paint()
          ..color = cs.primary.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: letter,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.primary,
            fontSize: 9,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }
  }

  /// 0 → A, 25 → Z, 26 → AA, 27 → AB, etc. Base-26 numeric labelling so
  /// drawings with >26 components keep producing unique tags without
  /// rolling over.
  static String _alphaLabel(int i) {
    var n = i;
    final buf = StringBuffer();
    while (true) {
      buf.write(String.fromCharCode(65 + (n % 26)));
      n = n ~/ 26 - 1;
      if (n < 0) break;
    }
    return buf.toString().split('').reversed.join();
  }

  /// Slope tag chip on a sloped pipe — text chip with a tiny downhill-arrow
  /// glyph PLUS short perpendicular hash marks along the segment to call
  /// attention to the fact that this run is intentionally off-level (drain
  /// side, vent etc.). Matches the ASME convention of hatching a sloped
  /// pipe so it can't be confused with horizontal lines on a busy iso.
  void _drawSlope(Canvas canvas, _Seg seg) {
    final d = seg.b - seg.a;
    final len = d.distance;
    if (len < s * 0.6) return;
    final norm = Offset(-d.dy / len, d.dx / len);
    final anchor = seg.a + d * 0.25;
    final pos = anchor + norm * 15;
    final color = cs.error;

    // Hash marks: 4 short ticks perpendicular to the segment, equally
    // spaced along the middle 50% of the run so they don't crowd the
    // endpoints. Each tick straddles the centreline by ±0.16 * s.
    final hashPaint = Paint()
      ..color = color.withValues(alpha: 0.65)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    const ticks = 4;
    for (int i = 0; i < ticks; i++) {
      final t = 0.30 + (i / (ticks - 1)) * 0.40;
      final centre = seg.a + d * t;
      final off = Offset(norm.dx * s * 0.18, norm.dy * s * 0.18);
      canvas.drawLine(centre - off, centre + off, hashPaint);
    }

    // Reversed-fall tag: monter can flip the downhill arrow toward the
    // opposite end by tagging the slope with "REV" or a leading "-".
    final raw = seg.slope;
    final revRe = RegExp(r'^\s*-\s*|\bREV(?:ERSED)?\b\s*', caseSensitive: false);
    final reversed = revRe.hasMatch(raw);
    final cleaned = raw.replaceAll(revRe, '').trim();
    final arrow = reversed ? '↙' : '↘';
    final text = '$arrow $cleaned';
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final rect = Rect.fromCenter(
        center: pos, width: tp.width + 10, height: tp.height + 4);
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
    canvas.drawRRect(rr, Paint()..color = cs.surface);
    canvas.drawRRect(
      rr,
      Paint()
        ..color = color.withValues(alpha: 0.6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
    tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
  }

  /// Tiny coloured chip with the axis Roman numeral ("I", "II", "III") so the
  /// monter sees at a glance which 3D direction this pipe runs in. Drawn on
  /// the opposite side from the dim chip to avoid overlap.
  String _pipeIdentifier(_Seg seg, int pipeNumber) {
    // The workshop typeface has no dependable vertical arrow glyphs.
    final axisText = switch (_pipeAxisTagText(seg, mapping,
        reversed: reversedForReading.contains(pipeNumber - 1))) {
      '↑' => english ? 'UP' : 'GÓRA',
      '↓' => english ? 'DOWN' : 'DÓŁ',
      final tag => english ? tag : tag.replaceAll('UP', 'GÓRA').replaceAll('DOWN', 'DÓŁ'),
    };
    final dn = displayedDn[seg] ?? seg.pipeDn;
    final size = dn == null ? '' : ' · DN$dn';
    return '${sketchPipeLabel(pipeNumber)} · $axisText$size${seg.sourceTag}';
  }

  // Keep the paired CUT/ISO readings legible in a fitted phone view.
  // Limit growth on dense sheets and keep print scale independent of zoom.
  double get _labelScale =>
      printMode ? 1.0 : (.98 / viewScale).clamp(1.0, 1.7).toDouble();

  void _drawAxisTag(Canvas canvas, _Seg seg, int pipeNumber, List<Rect> occupied) {
    final axis = _hasSpatialSlope(seg) ? _Axis.off : _classifyAxis(seg.a, seg.b);
    final mid = (seg.a + seg.b) / 2;
    final d = seg.b - seg.a;
    final len = d.distance;
    if (len == 0 || (!printMode && len < s * 0.6)) return;
    final norm = Offset(-d.dy / len, d.dx / len);
    // On paper, keep the identifiers in one lane even if a measurement is missing.
    final side = printMode || seg.calc != null ? -1.0 : 1.0;

    // Print uses the bright tint and darkens it below, as on previous PDFs.
    final brightness = printMode
        ? Brightness.dark
        : (paperMode ? Brightness.light : cs.brightness);
    final color = axis == _Axis.off
        ? (seg.spatialDirection != null ? cs.secondary : cs.error)
        : axis.ink(brightness);
    final text = _pipeIdentifier(seg, pipeNumber);
    final ink = printMode ? Color.alphaBlend(Colors.black54, color) : color;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: ink,
          fontSize: 10 * _labelScale,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.5,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final clearance = (norm.dx.abs() * (tp.width + 8) +
        norm.dy.abs() * (tp.height + 3)) / 2;
    final pos = mid + norm * (clearance + 5).clamp(15.0, double.infinity) * side;
    final rect = Rect.fromCenter(
        center: pos, width: tp.width + 8, height: tp.height + 3);
    occupied.add(rect);
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
    canvas.drawRRect(
      rr,
      Paint()..color = printMode ? Colors.white : color.withValues(alpha: 0.14),
    );
    canvas.drawRRect(
      rr,
      Paint()
        ..color = ink.withValues(alpha: printMode ? 0.65 : 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
  }

  void _drawSeg(Canvas canvas, Offset a, Offset b, _Tool t, {double alpha = 1.0}) {
    final color = cs.primary.withValues(alpha: alpha);
    switch (t) {
      case _Tool.pipe:
        _paintPipeStroke(canvas, a, b, color, cs.primary);
      case _Tool.thin:
        canvas.drawLine(a, b,
          Paint()..color = color..strokeWidth = 1.5..strokeCap = StrokeCap.round);
      case _Tool.dashed:
        _dashed(canvas, a, b,
          Paint()..color = color..strokeWidth = 2.0..strokeCap = StrokeCap.round);
      default: break;
    }
  }

  /// Auto-weld pass: every grid point where two pipe segments meet, with
  /// no component already there and no elbow/tee already inserted, gets a
  /// small open circle marking a shop butt weld. The marker is purely
  /// visual — it does NOT add a `_Comp` to [items], so the BOM/weld count
  /// stays under the user's manual control.
  void _drawAutoWelds(Canvas canvas) {
    // Bucket endpoints by snapped grid position. We compare positions with
    // a tolerance of s*0.25 (same as junction detection elsewhere).
    final endpoints = <Offset>[];
    final compPositions = <Offset>[];
    for (final it in items) {
      if (it is _Seg && it.t == _Tool.pipe) {
        endpoints.add(it.a);
        endpoints.add(it.b);
      }
      if (it is _Comp) compPositions.add(it.pos);
    }
    bool nearAny(Offset p, List<Offset> list) {
      for (final q in list) {
        if ((q - p).distance < s * 0.45) return true;
      }
      return false;
    }

    final junctionPaint = Paint()
      ..color = cs.tertiary
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final junctionFill = Paint()..color = cs.surface;

    // For each unique endpoint, count how many other endpoints land within
    // tolerance. Skip points that already host a fitting.
    final seen = <Offset>[];
    for (final p in endpoints) {
      if (nearAny(p, seen)) continue;
      seen.add(p);
      if (nearAny(p, compPositions)) continue;
      var count = 0;
      for (final q in endpoints) {
        if ((q - p).distance < s * 0.45) count++;
      }
      // count is 2+ when two segments share this point. count==1 is a free
      // end (open pipe stub or connection to equipment); skip those.
      if (count >= 2) {
        canvas.drawCircle(p, 5.0, junctionFill);
        canvas.drawCircle(p, 5.0, junctionPaint);
      }
    }
  }

  /// Parallel dashed lines flanking an insulated pipe. Drawn AFTER the main
  /// pipe so the cladding sits visually outside the carrier; offset matches
  /// roughly the line weight so the insulation reads at a glance.
  void _drawInsulationOverlay(Canvas canvas, _Seg seg) {
    final d = seg.b - seg.a;
    final len = d.distance;
    if (len < 1) return;
    final norm = Offset(-d.dy / len, d.dx / len);
    const off = 7.0; // ~ pipe stroke width + a margin
    final colour = cs.primary.withValues(alpha: 0.55);
    final p = Paint()
      ..color = colour
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    _dashed(canvas, seg.a + norm * off, seg.b + norm * off, p);
    _dashed(canvas, seg.a - norm * off, seg.b - norm * off, p);
  }

  void _dashed(Canvas canvas, Offset a, Offset b, Paint p) {
    const dash = 8.0, gap = 6.0;
    final total = (b - a).distance;
    if (total < 1) return;
    final dir = (b - a) / total;
    double pos = 0;
    bool on = true;
    while (pos < total) {
      final len = math.min(on ? dash : gap, total - pos);
      if (on) canvas.drawLine(a + dir * pos, a + dir * (pos + len), p);
      pos += len;
      on = !on;
    }
  }

  /// Dimension line drawn the same way a draughtsman plots an iso:
  ///   1. thin extension lines from each pipe endpoint, perpendicular to
  ///      the pipe, offset OUTWARD slightly,
  ///   2. dim line parallel to the pipe, between the extensions,
  ///   3. 30° tick-marks at both ends (iso convention — not arrows),
  ///   4. the dimension value centred on the dim line with a small surface
  ///      backdrop so it stays legible over the grid.
  void _drawDim(Canvas canvas, _Seg seg, List<Rect> occupied, Rect viewport,
      {int? pipeNumber}) {
    final c = seg.calc!;
    final d = seg.b - seg.a;
    final len = d.distance;
    if (len < 1) return;
    final unit = Offset(d.dx / len, d.dy / len);
    final norm = Offset(-unit.dy, unit.dx);

    // The CUT rendered here is the engine's, handed down in `cutBySeg`.
    // The painter used to recompute it from ISO minus elbow CTEs and typed
    // deducts only, which ignored DimRef, mid-run bodies and flange/valve
    // lengths — that is the discrepancy the PDF export put on one page.
    final cutMm = cutBySeg[seg] ?? double.nan;
    // ISO as typed, for the secondary line. Parse failure only costs the
    // "ISO ####" caption; it never feeds the CUT.
    double base;
    try {
      base = parseIsoExpression(c.iso);
    } catch (e) {
      debugPrint('_drawDim ISO parse failed for "${c.iso}": $e');
      base = double.nan;
    }
    final isoTrim = c.iso.trim();
    // "(1500)" — a reference dimension. Never a cut target, so it resolves to
    // NaN by design and must NOT be painted as a fault.
    final isRef = c.isReference;
    // A value that differs from the raw ISO is a CUT, not a plain dimension
    // — colour it as such regardless of WHICH deduct produced the difference.
    final isCut = c.hasDeducts ||
        (base.isFinite && cutMm.isFinite && (base - cutMm).abs() > 0.05);
    // Non-finite OR non-positive: the engine could not produce a length a
    // saw can cut. The old label printed the negative millimetres straight
    // onto the drawing while the table beside it said "(nieczytelne)".
    final cutUsable = !isRef && !c.needsCheck && cutMm.isFinite && cutMm > 0;
    final isDoubtful = doubtful.contains(seg);
    final accent = (!isRef && (!cutUsable || isDoubtful))
        ? cs.error
        : (isCut ? cs.tertiary : cs.primary);

    // Dim line sits ~16 px out from the pipe centreline (away from the axis
    // chip on the opposite side).
    const dimOffset = 16.0;
    final extA = seg.a + norm * dimOffset;
    final extB = seg.b + norm * dimOffset;
    // Slight extra extension so the tick marks read as terminators, not
    // overshoots.
    final beyondA = seg.a + norm * (dimOffset + 4);
    final beyondB = seg.b + norm * (dimOffset + 4);

    final thin = Paint()
      ..color = accent.withValues(alpha: 0.85)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;

    if (pipeNumber == null) {
      // 1. Extension lines.
      canvas.drawLine(seg.a + norm * 4, beyondA, thin);
      canvas.drawLine(seg.b + norm * 4, beyondB, thin);
      // 2. Dim line.
      canvas.drawLine(extA, extB, thin);
      // 3. 30° tick marks at both ends.
      final tickHalf = Offset(unit.dx + norm.dx, unit.dy + norm.dy) * 3.5;
      canvas.drawLine(extA - tickHalf, extA + tickHalf, thin);
      canvas.drawLine(extB - tickHalf, extB + tickHalf, thin);
    }

    String label;
    if (isRef) {
      label = '(REF) $isoTrim';
    } else if (!cutUsable) {
      // Unreadable expression OR a cut that came out zero/negative (deducts
      // longer than the ISO). Both mean "there is no length to saw here":
      // paint the raw ISO behind a warning glyph so the fitter sees what they
      // typed instead of a minus sign they might read as a real measurement.
      // Cap the chip width — a pasted 60-char garbled string would otherwise
      // span the whole canvas and bury adjacent labels.
      final raw = c.iso.trim();
      final shown =
          raw.isEmpty ? '?' : (raw.length > 12 ? '${raw.substring(0, 11)}…' : raw);
      label = 'ISO $shown · ?';
    } else {
      label = cutMm == cutMm.roundToDouble()
          ? cutMm.toStringAsFixed(0)
          : cutMm.toStringAsFixed(1);
      if (isDoubtful) label = '! $label ?';
    }

    // A fitter comparing the sheet with the saw list must know which
    // number includes take-outs. Never tag a reference or a guide as CUT.
    final showCut = seg.t == _Tool.pipe && cutUsable && !isDoubtful;
    final tp = TextPainter(
      text: TextSpan(
        text: showCut ? null : label,
        children: showCut
            ? [
                TextSpan(text: 'CUT ', style: TextStyle(fontSize: 10 * _labelScale)),
                TextSpan(text: label),
              ]
            : null,
        style: TextStyle(fontFamily: kWorkshopFontFamily,
          color: isRef ? cs.onSurfaceVariant : accent,
          fontSize: 13 * _labelScale,
          fontWeight: FontWeight.w900,
          fontStyle: isRef ? FontStyle.italic : FontStyle.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    // Lay out the two horizontal labels as a single block. Moving the
    // second row along the pipe normal used to cover the CUT on diagonals.
    TextPainter? sub;
    if (c.needsCheck || (seg.t == _Tool.pipe && !isRef && (!cutUsable || isDoubtful))) {
      sub = TextPainter(
        text: TextSpan(
          text: english ? 'DO NOT CUT' : 'NIE CIĄĆ',
          style: TextStyle(fontFamily: kWorkshopFontFamily, color: cs.error,
              fontSize: 10 * _labelScale, fontWeight: FontWeight.w800),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    } else if (base.isFinite && (showCut || (isCut && cutUsable && base != cutMm))) {
      final isoStr = base == base.roundToDouble()
          ? base.toStringAsFixed(0)
          : base.toStringAsFixed(1);
      sub = TextPainter(
        text: TextSpan(
          text: 'ISO $isoStr',
          style: TextStyle(
            fontFamily: kWorkshopFontFamily,
            color: cs.onSurfaceVariant,
            fontSize: 10 * _labelScale,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }
    final width = math.max(tp.width, sub?.width ?? 0.0) + 6;
    final height = tp.height + (sub?.height ?? 0.0) + 2;
    // On tightly spaced bends a detached CUT and separate axis tag can
    // suggest the wrong pipe. Keep the whole measurement on one leader.
    if (pipeNumber != null) {
      final tag = TextPainter(
        text: TextSpan(text: _pipeIdentifier(seg, pipeNumber),
            style: TextStyle(fontFamily: kWorkshopFontFamily, fontSize: 10 * _labelScale,
                fontWeight: FontWeight.w800, color: cs.onSurface)),
        textDirection: TextDirection.ltr,
      )..layout();
      final origin = (seg.a + seg.b) / 2;
      final box = _elbowLabelRect(origin, math.max(width, tag.width + 8),
          height + tag.height + 4, viewport, occupied);
      _leader(canvas, origin, box, occupied, accent);
      occupied.add(box);
      final frame = RRect.fromRectAndRadius(box, const Radius.circular(4));
      canvas.drawRRect(frame, Paint()..color = cs.surface);
      canvas.drawRRect(frame, thin..style = PaintingStyle.stroke);
      var y = box.top + 2;
      for (final row in [tag, tp, if (sub != null) sub]) {
        row.paint(canvas, Offset(box.center.dx - row.width / 2, y));
        y += row.height;
      }
      return;
    }
    final mid = (extA + extB) / 2;
    final clearance = (width * norm.dx.abs() + height * norm.dy.abs()) / 2 + 1;
    final anchor = mid + norm * clearance;
    // Keep the label on this dimension line and clear of earlier labels.
    Rect? best;
    var lowest = double.infinity;
    for (final shift in const [0.0, .18, -.18, .32, -.32]) {
      final rect = Rect.fromCenter(center: anchor + d * shift, width: width, height: height);
      var cost = 0.0;
      for (final box in occupied) {
        final overlap = rect.inflate(2).intersect(box);
        if (!overlap.isEmpty) cost += overlap.width * overlap.height;
      }
      if (cost < lowest) {
        best = rect;
        lowest = cost;
        if (cost == 0) break;
      }
    }
    var chip = best!;
    if (lowest > 0 && seg.t == _Tool.pipe) {
      // Preserve the link to this span when two dimensions compete for
      // the same space or a compass occupies the normal label position.
      chip = _elbowLabelRect(mid, width, height, viewport, occupied);
      _leader(canvas, mid, chip, occupied, accent);
    }
    canvas.drawRect(chip, Paint()..color = cs.surface.withValues(alpha: 0.95));
    occupied.add(chip);
    tp.paint(canvas, Offset(chip.center.dx - tp.width / 2, chip.top + 1));
    if (sub != null) {
      sub.paint(canvas, Offset(chip.center.dx - sub.width / 2, chip.top + 1 + tp.height));
    }
  }

  void _drawNote(Canvas canvas, _Note note) {
    // Elevation tags — text matching "EL +<num>" or "EL.+<num>" or any case
    // variant render as a tagged-flag marker (small triangle pointing at the
    // anchor point, then the EL string in a chip). Matches the look of real
    // ASME isos where every key point carries an elevation reference.
    final isEl = RegExp(r'^\s*EL\.?\s*[+-]?\s*\d', caseSensitive: false)
        .hasMatch(note.text);
    final isCont = RegExp(r"^\s*CONT'?D?\b", caseSensitive: false)
        .hasMatch(note.text);
    final isPenetration = RegExp(
            r"^\s*(WALL|FLOOR|CEILING|SCIANA|PODLOGA|SUFIT)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    final isTieIn = RegExp(r"^\s*(TIE|TIE-IN)\b", caseSensitive: false)
        .hasMatch(note.text);
    final isBatteryLimit = RegExp(
            r"^\s*(BL|BATTERY LIMIT|GRANICA)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    final isMatchLine = RegExp(
            r"^\s*(MATCH|MATCH ?LINE|LINIA)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    final isEquipment = RegExp(
            r"^\s*(EQ|VESSEL|TANK|PUMP|URZADZENIE)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    final isHeatTrace = RegExp(
            r"^\s*(HT|HEAT ?TRACE|TRACING)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    final isInsulation =
        RegExp(r"^\s*INS\b", caseSensitive: false).hasMatch(note.text);
    final mediumMatch = RegExp(
            r"^\s*(STEAM|WATER|GAS|AIR|OIL|N2|CW|HW|PARA|WODA|POWIETRZE)\b",
            caseSensitive: false)
        .firstMatch(note.text);
    final isScale =
        RegExp(r"^\s*SCALE\b", caseSensitive: false).hasMatch(note.text);
    final isDwgId = RegExp(r"^\s*(DWG|DRAWING) ?ID\b", caseSensitive: false)
        .hasMatch(note.text);
    final titleBlockMatch = RegExp(
            r"^\s*(TITLE|REV|DATE|BY|PROJECT|DOC|RYS\.|TYTUL)\s*[:=]\s*(.*)$",
            caseSensitive: false)
        .firstMatch(note.text);
    final isDrain = RegExp(r"^\s*(DRAIN|DR|SPUST)\b", caseSensitive: false)
        .hasMatch(note.text);
    final isVent = RegExp(r"^\s*(VENT|VT|ODP)\b", caseSensitive: false)
        .hasMatch(note.text);
    final isPressureRating =
        RegExp(r"^\s*PR\b", caseSensitive: false).hasMatch(note.text);
    final isTestPressure =
        RegExp(r"^\s*TP\b", caseSensitive: false).hasMatch(note.text);
    final isSch =
        RegExp(r"^\s*SCH", caseSensitive: false).hasMatch(note.text);
    final isMaterial = RegExp(
            r"^\s*(CS|SS|SS316L?|DSS|ALU|TI|CU|MAT)\b",
            caseSensitive: false)
        .hasMatch(note.text);
    // Mill heat number (HT-####) — must be checked before isHeatTrace, whose
    // "HT" branch also fires on this prefix.
    final isHeatNumber =
        RegExp(r"^\s*HT-", caseSensitive: false).hasMatch(note.text);
    // Valve actuator callout (ACT=MOV, ACT M, ACT=PV, ACT EHV…). ASME piping
    // isos mark every powered valve with the actuator type next to the body so
    // commissioning teams know whether to expect a handwheel, motor, pneumatic
    // or solenoid driver. Drawn as a small actuator glyph (square housing with
    // a top crank stub) followed by the text, in a tertiary-accent chip.
    final isActuator =
        RegExp(r"^\s*ACT\b", caseSensitive: false).hasMatch(note.text);
    // HOLD flag (HOLD / HOLD-1 / H-1 / H1). On real ASME piping isos the
    // hexagon with an "H" inside marks zones whose dimensions or specs are not
    // yet released — the fitter MUST NOT cut, bend or weld that section until
    // the hold is lifted. Drawn as an error-accent hexagon with "H" centred,
    // with any trailing text (hold number / note) floating in a chip beside
    // it. Pattern excludes HT / HW so it doesn't collide with heat-trace,
    // heat-number or hot-water callouts already handled above.
    final isHold = RegExp(r"^\s*(HOLD\b|H[-\s]?\d)", caseSensitive: false)
        .hasMatch(note.text);

    final tp = TextPainter(
      text: TextSpan(
        text: isCont ? '→ ${note.text}' : note.text,
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: cs.onSurface,
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          fontFeatures: isScale
              ? const [FontFeature.tabularFigures()]
              : null,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    if (isScale) {
      // Title-block scale entry: rectangular border (no fill) with ruler-style
      // cross-hairs at each end so the chip reads like a drafting scale bar.
      final rect = Rect.fromCenter(
          center: note.pos, width: tp.width + 18, height: tp.height + 8);
      canvas.drawRect(
        rect,
        Paint()
          ..color = cs.onSurface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      final tick = Paint()
        ..color = cs.onSurface
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2;
      const tickArm = 3.0;
      // Left cross-hair: vertical bar through edge + horizontal stub outward.
      canvas.drawLine(
        Offset(rect.left, rect.center.dy - tickArm),
        Offset(rect.left, rect.center.dy + tickArm),
        tick,
      );
      canvas.drawLine(
        Offset(rect.left - tickArm, rect.center.dy),
        Offset(rect.left + tickArm, rect.center.dy),
        tick,
      );
      canvas.drawLine(
        Offset(rect.right, rect.center.dy - tickArm),
        Offset(rect.right, rect.center.dy + tickArm),
        tick,
      );
      canvas.drawLine(
        Offset(rect.right - tickArm, rect.center.dy),
        Offset(rect.right + tickArm, rect.center.dy),
        tick,
      );
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isDwgId) {
      // Stamp-style ID chip: tabular figures so the hash reads as a fixed-pitch
      // identifier, with outlineVariant fill so it blends into the sheet like
      // a rubber stamp rather than competing with active callouts.
      final idTp = TextPainter(
        text: TextSpan(
          text: '# ${note.text}',
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 12.0,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: idTp.width + 14, height: idTp.height + 7);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rr, Paint()..color = cs.outlineVariant);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.onSurface.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
      idTp.paint(canvas, note.pos - Offset(idTp.width / 2, idTp.height / 2));
      return;
    }

    if (isSch) {
      // Pipe-schedule stamp (SCH40 / SCH80 / SCH10S …): thick square border +
      // wide letter-spacing so the chip reads like the spec stamp rolled onto
      // the pipe at the mill rather than a soft callout.
      final schTp = TextPainter(
        text: TextSpan(
          text: note.text.toUpperCase(),
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: schTp.width + 14, height: schTp.height + 7);
      canvas.drawRect(rect, Paint()..color = cs.surface);
      canvas.drawRect(
        rect,
        Paint()
          ..color = cs.onSurface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      schTp.paint(canvas, note.pos - Offset(schTp.width / 2, schTp.height / 2));
      return;
    }

    if (isMaterial) {
      // Material designation chip (CS, SS316L, DSS, ALU…): monospace tabular
      // figures so the alloy code reads as a fixed-pitch spec stamp, secondary
      // container fill to flag it as a material attribute rather than geometry.
      final matTp = TextPainter(
        text: TextSpan(
          text: note.text.toUpperCase(),
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSecondaryContainer,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: matTp.width + 16, height: matTp.height + 8);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(14));
      canvas.drawRRect(rr, Paint()..color = cs.secondaryContainer);
      matTp.paint(canvas, note.pos - Offset(matTp.width / 2, matTp.height / 2));
      return;
    }

    if (titleBlockMatch != null) {
      // Title-block entry: prefix tag (TITLE / REV / DATE / …) sits in a
      // filled sub-chip on the left, value floats to the right. Mirrors a
      // real drafting title-block row where the field label is bordered
      // off from the value cell.
      final label = titleBlockMatch.group(1)!.toUpperCase();
      final value = titleBlockMatch.group(2)!.trim();
      final labelTp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final valueTp = TextPainter(
        text: TextSpan(
          text: value.isEmpty ? '—' : value,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 12.0,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      const padX = 7.0;
      const padY = 5.0;
      final labelCellW = labelTp.width + padX * 2;
      final valueCellW = valueTp.width + padX * 2;
      final totalW = labelCellW + valueCellW;
      final totalH =
          (labelTp.height > valueTp.height ? labelTp.height : valueTp.height) +
              padY * 2;
      final rect = Rect.fromCenter(
          center: note.pos, width: totalW, height: totalH);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      final labelRect = Rect.fromLTWH(
          rect.left, rect.top, labelCellW, rect.height);
      canvas.drawRect(labelRect, Paint()..color = cs.surfaceContainerHigh);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.outlineVariant
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
      // Divider between label and value cells.
      canvas.drawLine(
        Offset(labelRect.right, rect.top),
        Offset(labelRect.right, rect.bottom),
        Paint()
          ..color = cs.outlineVariant
          ..strokeWidth = 1.0,
      );
      labelTp.paint(
        canvas,
        Offset(
          labelRect.left + padX,
          labelRect.center.dy - labelTp.height / 2,
        ),
      );
      valueTp.paint(
        canvas,
        Offset(
          labelRect.right + padX,
          rect.center.dy - valueTp.height / 2,
        ),
      );
      return;
    }

    if (isEl) {
      // Anchor triangle pointing left → at note.pos, chip floats to the
      // right so the user's tap-point doubles as the elevation datum.
      final chipCenter = note.pos + Offset(tp.width / 2 + 14, 0);
      final rect = Rect.fromCenter(
          center: chipCenter, width: tp.width + 14, height: tp.height + 8);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.tertiary.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      // Datum triangle ▶ pointing at note.pos.
      final tri = Path()
        ..moveTo(note.pos.dx, note.pos.dy)
        ..lineTo(note.pos.dx + 6, note.pos.dy - 4)
        ..lineTo(note.pos.dx + 6, note.pos.dy + 4)
        ..close();
      canvas.drawPath(
        tri,
        Paint()..color = cs.tertiary..style = PaintingStyle.fill,
      );
      tp.paint(canvas, chipCenter - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isDrain) {
      // Drain stubs on real isos pop off the bottom of a process line; the
      // leading down-arrow doubles as the flow-direction marker so the fitter
      // doesn't need to chase the routing back to read intent.
      final drainTp = TextPainter(
        text: TextSpan(
          children: [
            TextSpan(
              text: '↓ ',
              style: TextStyle(fontFamily: kWorkshopFontFamily, 
                color: cs.onSurface,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            TextSpan(
              text: note.text,
              style: TextStyle(fontFamily: kWorkshopFontFamily, 
                color: cs.onSurface,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: drainTp.width + 14, height: drainTp.height + 7);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.tertiary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      drainTp.paint(
          canvas, note.pos - Offset(drainTp.width / 2, drainTp.height / 2));
      return;
    }

    if (isVent) {
      // High-point vents sit on the top of a horizontal run; the up-arrow
      // glyph mirrors the drain chip so the fitter parses vent-vs-drain at a
      // glance without re-reading the prefix.
      final ventTp = TextPainter(
        text: TextSpan(
          children: [
            TextSpan(
              text: '↑ ',
              style: TextStyle(fontFamily: kWorkshopFontFamily, 
                color: cs.onSurface,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            TextSpan(
              text: note.text,
              style: TextStyle(fontFamily: kWorkshopFontFamily, 
                color: cs.onSurface,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: ventTp.width + 14, height: ventTp.height + 7);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = const Color(0xFF4A9EFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      ventTp.paint(
          canvas, note.pos - Offset(ventTp.width / 2, ventTp.height / 2));
      return;
    }

    if (isCont) {
      // Continuation tags ("CONT'D ON DWG-…" / "CONT'D FROM DWG-…") sit on the
      // page edge in real isos; render as an outlined chip whose left edge
      // carries a small ">" arrowhead pointing INTO the chip, signalling the
      // flow crosses to another drawing.
      final rect = Rect.fromCenter(
          center: note.pos, width: tp.width + 16, height: tp.height + 8);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(5));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      final ax = rect.left;
      final ay = rect.center.dy;
      final arrow = Path()
        ..moveTo(ax - 5, ay - 4)
        ..lineTo(ax + 1, ay)
        ..lineTo(ax - 5, ay + 4);
      canvas.drawPath(
        arrow,
        Paint()
          ..color = cs.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round,
      );
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isPenetration) {
      // ASME convention: pipes passing through walls/floors/ceilings are
      // marked with a hatched rectangle around the callout, so the fitter
      // knows the structure must be drilled / sleeved at that station.
      final rect = Rect.fromCenter(
          center: note.pos, width: tp.width + 16, height: tp.height + 10);
      canvas.drawRect(rect, Paint()..color = cs.surface);
      final hatchPaint = Paint()
        ..color = cs.onSurfaceVariant.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9;
      canvas.save();
      canvas.clipRect(rect);
      const step = 6.0;
      // 45° hatch lines stepping across the rectangle's diagonal extent.
      final diag = rect.width + rect.height;
      for (double off = -rect.height; off < diag; off += step) {
        final x0 = rect.left + off;
        final y0 = rect.top;
        final x1 = x0 + rect.height;
        final y1 = rect.bottom;
        canvas.drawLine(Offset(x0, y0), Offset(x1, y1), hatchPaint);
      }
      canvas.restore();
      canvas.drawRect(
        rect,
        Paint()
          ..color = cs.onSurface.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      // Solid backdrop behind the text so the hatch doesn't muddy the label.
      final textBg = Rect.fromCenter(
          center: note.pos, width: tp.width + 6, height: tp.height + 2);
      canvas.drawRect(textBg, Paint()..color = cs.surface);
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isTieIn) {
      // Standard ASME iso tie-in symbol: circle with an X through it placed
      // at the connection point to existing piping, with the callout chip
      // floating above so the marker itself stays unobstructed.
      final radius = s * 0.35;
      final accent = Paint()
        ..color = cs.error
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      canvas.drawCircle(note.pos, radius, Paint()..color = cs.surface);
      canvas.drawCircle(note.pos, radius, accent);
      final d = radius * 0.7071; // cos 45° — X arms end on the circle
      canvas.drawLine(
        Offset(note.pos.dx - d, note.pos.dy - d),
        Offset(note.pos.dx + d, note.pos.dy + d),
        accent,
      );
      canvas.drawLine(
        Offset(note.pos.dx - d, note.pos.dy + d),
        Offset(note.pos.dx + d, note.pos.dy - d),
        accent,
      );
      final chipCenter =
          note.pos - Offset(0, radius + tp.height / 2 + 6);
      final chipRect = Rect.fromCenter(
          center: chipCenter, width: tp.width + 12, height: tp.height + 7);
      final chipRR = RRect.fromRectAndRadius(chipRect, const Radius.circular(4));
      canvas.drawRRect(chipRR, Paint()..color = cs.surface);
      canvas.drawRRect(
        chipRR,
        Paint()
          ..color = cs.error.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      tp.paint(canvas, chipCenter - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isBatteryLimit) {
      // ASME plot-plan convention: a battery-limit / scope boundary is drawn
      // as a long vertical dashed line at the station where the contractor's
      // scope ends; the label chip floats to one side so the line itself
      // stays the dominant visual cue.
      final half = s * 1.5 / 2;
      final blPaint = Paint()
        ..color = cs.tertiary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      const dash = 4.0;
      const gap = 4.0;
      for (double y = -half; y < half; y += dash + gap) {
        final y0 = note.pos.dy + y;
        final y1 = note.pos.dy + math.min(y + dash, half);
        canvas.drawLine(Offset(note.pos.dx, y0), Offset(note.pos.dx, y1), blPaint);
      }
      final chipCenter = note.pos + Offset(tp.width / 2 + 12, 0);
      final chipRect = Rect.fromCenter(
          center: chipCenter, width: tp.width + 12, height: tp.height + 7);
      final chipRR = RRect.fromRectAndRadius(chipRect, const Radius.circular(4));
      canvas.drawRRect(chipRR, Paint()..color = cs.surface);
      canvas.drawRRect(
        chipRR,
        Paint()
          ..color = cs.tertiary.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      tp.paint(canvas, chipCenter - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isMatchLine) {
      // ASME match-line convention: when the run continues on another sheet
      // along this break, draw a sawtooth across note.pos so the fitter sees
      // the seam itself, with the label parked below.
      final amp = s * 0.20;
      final len = s * 1.4;
      final half = len / 2;
      final mlPaint = Paint()
        ..color = cs.secondary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeJoin = StrokeJoin.round;
      const segs = 4;
      final step = len / segs;
      final path = Path()..moveTo(note.pos.dx - half, note.pos.dy);
      for (int i = 0; i < segs; i++) {
        final x = note.pos.dx - half + step * (i + 1);
        final y = note.pos.dy + (i.isEven ? -amp : amp);
        path.lineTo(x, y);
      }
      canvas.drawPath(path, mlPaint);

      final chipCenter = note.pos + Offset(0, amp + tp.height / 2 + 6);
      final chipRect = Rect.fromCenter(
          center: chipCenter, width: tp.width + 12, height: tp.height + 7);
      final chipRR = RRect.fromRectAndRadius(chipRect, const Radius.circular(4));
      canvas.drawRRect(chipRR, Paint()..color = cs.surface);
      canvas.drawRRect(
        chipRR,
        Paint()
          ..color = cs.secondary.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      tp.paint(canvas, chipCenter - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isEquipment) {
      // ASME convention: a connection to vessels / pumps / tanks is shown as a
      // dashed boundary box at the equipment nozzle, signalling the iso scope
      // ends at the flange face of out-of-scope equipment.
      final rect = Rect.fromCenter(
          center: note.pos,
          width: math.max(80.0, tp.width + 14),
          height: math.max(40.0, tp.height + 14));
      canvas.drawRect(rect, Paint()..color = cs.surface);
      final eqPaint = Paint()
        ..color = cs.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      const dash = 5.0;
      const gap = 3.0;
      // Walk the perimeter clockwise from top-left, alternating ink and gap.
      void dashEdge(Offset a, Offset b) {
        final total = (b - a).distance;
        final dir = (b - a) / total;
        double pos = 0;
        bool on = true;
        while (pos < total) {
          final len = math.min(on ? dash : gap, total - pos);
          if (on) {
            canvas.drawLine(a + dir * pos, a + dir * (pos + len), eqPaint);
          }
          pos += len;
          on = !on;
        }
      }
      dashEdge(rect.topLeft, rect.topRight);
      dashEdge(rect.topRight, rect.bottomRight);
      dashEdge(rect.bottomRight, rect.bottomLeft);
      dashEdge(rect.bottomLeft, rect.topLeft);
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isHeatNumber) {
      // Mill heat number stamp (HT-####): tabular figures so the trace ID
      // reads as fixed-pitch, dashed thin border drawn from short segments to
      // signal "traceability record" without competing with active callouts.
      final htTp = TextPainter(
        text: TextSpan(
          text: note.text.toUpperCase(),
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = Rect.fromCenter(
          center: note.pos, width: htTp.width + 14, height: htTp.height + 7);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rr, Paint()..color = cs.outlineVariant);
      final border = Paint()
        ..color = cs.onSurface.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9;
      const dash = 3.5;
      const gap = 2.5;
      void dashEdge(Offset a, Offset b) {
        final total = (b - a).distance;
        final dir = (b - a) / total;
        double pos = 0;
        bool on = true;
        while (pos < total) {
          final len = math.min(on ? dash : gap, total - pos);
          if (on) {
            canvas.drawLine(a + dir * pos, a + dir * (pos + len), border);
          }
          pos += len;
          on = !on;
        }
      }
      dashEdge(rect.topLeft, rect.topRight);
      dashEdge(rect.topRight, rect.bottomRight);
      dashEdge(rect.bottomRight, rect.bottomLeft);
      dashEdge(rect.bottomLeft, rect.topLeft);
      htTp.paint(canvas, note.pos - Offset(htTp.width / 2, htTp.height / 2));
      return;
    }

    if (isHeatTrace) {
      // Heat-tracing callouts get a warm-orange chip with a dashed-line glyph
      // ("- - -") to the left of the text — the dash marks evoke the trace
      // cable itself, so the insulation contractor spots the tagged segment
      // at a glance.
      const trace = Color(0xFFE8954B);
      const dashGlyph = '- - - ';
      final glyphTp = TextPainter(
        text: const TextSpan(
          text: dashGlyph,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: trace,
            fontSize: 12.5,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final width = glyphTp.width + tp.width + 14;
      final height = math.max(glyphTp.height, tp.height) + 8;
      final rect = Rect.fromCenter(
          center: note.pos, width: width, height: height);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = trace
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      final innerLeft = rect.left + 7;
      glyphTp.paint(
        canvas,
        Offset(innerLeft, rect.center.dy - glyphTp.height / 2),
      );
      tp.paint(
        canvas,
        Offset(innerLeft + glyphTp.width, rect.center.dy - tp.height / 2),
      );
      return;
    }

    if (isInsulation) {
      // Insulation thickness callout (INS-50, INS-100…): chip with a leading
      // "parallel-lines" glyph — two short horizontal bars stacked like a
      // jacket cross-section — and a dashed border so insulator scope reads
      // distinct from heat-trace and medium chips.
      const iconW = 11.0;
      const iconGap = 6.0;
      final width = iconW + iconGap + tp.width + 14;
      final height = tp.height + 8;
      final rect = Rect.fromCenter(
          center: note.pos, width: width, height: height);
      canvas.drawRect(rect, Paint()..color = cs.surface);
      final accent = Paint()
        ..color = cs.secondary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3;
      const dash = 4.0;
      const gap = 3.0;
      void dashEdge(Offset a, Offset b) {
        final total = (b - a).distance;
        final dir = (b - a) / total;
        double pos = 0;
        bool on = true;
        while (pos < total) {
          final len = math.min(on ? dash : gap, total - pos);
          if (on) {
            canvas.drawLine(a + dir * pos, a + dir * (pos + len), accent);
          }
          pos += len;
          on = !on;
        }
      }
      dashEdge(rect.topLeft, rect.topRight);
      dashEdge(rect.topRight, rect.bottomRight);
      dashEdge(rect.bottomRight, rect.bottomLeft);
      dashEdge(rect.bottomLeft, rect.topLeft);
      // Two stacked horizontal bars — the jacket cross-section glyph.
      final iconLeft = rect.left + 7;
      final iconRight = iconLeft + iconW;
      final barPaint = Paint()
        ..color = cs.secondary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(iconLeft, rect.center.dy - 3),
        Offset(iconRight, rect.center.dy - 3),
        barPaint,
      );
      canvas.drawLine(
        Offset(iconLeft, rect.center.dy + 3),
        Offset(iconRight, rect.center.dy + 3),
        barPaint,
      );
      tp.paint(
        canvas,
        Offset(iconRight + iconGap, rect.center.dy - tp.height / 2),
      );
      return;
    }

    if (isPressureRating) {
      // Pressure-rating chips (PR=10 bar, PR=ANSI150, …) get a shield glyph so
      // the fitter parses "rated component" at a glance — shields are the
      // industry-standard mark for ASME / EN pressure classes on iso sheets.
      const iconW = 11.0;
      const iconH = 13.0;
      const iconGap = 6.0;
      final width = iconW + iconGap + tp.width + 14;
      final height = math.max(iconH, tp.height) + 8;
      final rect = Rect.fromCenter(
          center: note.pos, width: width, height: height);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surfaceContainerHighest);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      // Pentagon shield: flat top, sides taper down to a centred point.
      final iconLeft = rect.left + 7;
      final iconCx = iconLeft + iconW / 2;
      final iconTop = rect.center.dy - iconH / 2;
      final shoulder = iconTop + iconH * 0.55;
      final shield = Path()
        ..moveTo(iconLeft, iconTop)
        ..lineTo(iconLeft + iconW, iconTop)
        ..lineTo(iconLeft + iconW, shoulder)
        ..lineTo(iconCx, iconTop + iconH)
        ..lineTo(iconLeft, shoulder)
        ..close();
      canvas.drawPath(
        shield,
        Paint()..color = cs.primary.withValues(alpha: 0.18),
      );
      canvas.drawPath(
        shield,
        Paint()
          ..color = cs.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..strokeJoin = StrokeJoin.round,
      );
      tp.paint(
        canvas,
        Offset(iconLeft + iconW + iconGap, rect.center.dy - tp.height / 2),
      );
      return;
    }

    if (isTestPressure) {
      // Hydrostatic test-pressure tags (TP=15 bar, TP 30 bar…): italicised so
      // the QA team distinguishes test conditions from operating pressure (PR),
      // with a leading test-bench glyph — gauge triangle flanked by two stub
      // pipe sections — drawn fresh because the chip uses italic + tertiary
      // accents that the shared `tp` painter does not carry.
      final italicTp = TextPainter(
        text: TextSpan(
          text: note.text,
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurface,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            fontStyle: FontStyle.italic,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      const iconW = 14.0;
      const iconH = 10.0;
      const iconGap = 6.0;
      final width = iconW + iconGap + italicTp.width + 14;
      final height = math.max(iconH, italicTp.height) + 8;
      final rect = Rect.fromCenter(
          center: note.pos, width: width, height: height);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.tertiary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      final iconLeft = rect.left + 7;
      final iconCy = rect.center.dy;
      final accent = Paint()
        ..color = cs.tertiary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      const stubLen = 3.5;
      const triHalfW = 3.0;
      final triTop = iconCy - iconH / 2;
      final triBot = iconCy + iconH / 2;
      final triCx = iconLeft + iconW / 2;
      // Left pipe stub.
      canvas.drawLine(
        Offset(iconLeft, iconCy),
        Offset(iconLeft + stubLen, iconCy),
        accent,
      );
      // Right pipe stub.
      canvas.drawLine(
        Offset(iconLeft + iconW - stubLen, iconCy),
        Offset(iconLeft + iconW, iconCy),
        accent,
      );
      // Central gauge triangle (apex up).
      final tri = Path()
        ..moveTo(triCx, triTop)
        ..lineTo(triCx + triHalfW, triBot)
        ..lineTo(triCx - triHalfW, triBot)
        ..close();
      canvas.drawPath(
        tri,
        Paint()..color = cs.tertiary.withValues(alpha: 0.2),
      );
      canvas.drawPath(tri, accent);
      italicTp.paint(
        canvas,
        Offset(iconLeft + iconW + iconGap, iconCy - italicTp.height / 2),
      );
      return;
    }

    if (mediumMatch != null) {
      // Service-medium callouts mirror site colour-banding tape: a small chip
      // tinted by fluid so the fitter / insulator spots STEAM vs WATER vs GAS
      // without reading the label. CW / HW / PARA / WODA / POWIETRZE alias to
      // their parent medium colours.
      final key = mediumMatch.group(1)!.toUpperCase();
      final medium = switch (key) {
        'STEAM' || 'PARA' => const Color(0xFFE85B5B),
        'WATER' || 'WODA' || 'CW' || 'HW' => const Color(0xFF4A9EFF),
        'GAS' => const Color(0xFFE8C14B),
        'AIR' || 'POWIETRZE' => const Color(0xFF6CE0E0),
        'OIL' => const Color(0xFF8B5A2B),
        'N2' => const Color(0xFFA67BFF),
        _ => cs.secondary,
      };
      final rect = Rect.fromCenter(
          center: note.pos, width: tp.width + 14, height: tp.height + 8);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rr, Paint()..color = medium.withValues(alpha: 0.55));
      canvas.drawRRect(
        rr,
        Paint()
          ..color = medium
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isHold) {
      // ASME HOLD flag: regular hexagon enclosing a bold "H", error-accent
      // outline so the fitter sees from a meter away that fabrication of
      // that segment is suspended. The full note text (e.g. "HOLD-2 awaiting
      // stress calc") floats in a chip to the right so the hex stays a clean
      // status badge rather than competing with the message.
      const hexR = 11.0;
      final hexCenter = Offset(note.pos.dx - tp.width / 2 - hexR - 4, note.pos.dy);
      final hex = Path();
      for (int i = 0; i < 6; i++) {
        // Flat-top hexagon (real HOLD stamps are flat-top, not pointy-top).
        final a = math.pi / 3 * i;
        final p = Offset(
          hexCenter.dx + hexR * math.cos(a),
          hexCenter.dy + hexR * math.sin(a),
        );
        if (i == 0) {
          hex.moveTo(p.dx, p.dy);
        } else {
          hex.lineTo(p.dx, p.dy);
        }
      }
      hex.close();
      canvas.drawPath(hex, Paint()..color = cs.surface);
      canvas.drawPath(
        hex,
        Paint()
          ..color = cs.error
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8,
      );
      final hTp = TextPainter(
        text: TextSpan(
          text: 'H',
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.error,
            fontSize: 13,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      hTp.paint(canvas, hexCenter - Offset(hTp.width / 2, hTp.height / 2));
      // Message chip beside the hexagon.
      final rect = Rect.fromCenter(
          center: note.pos, width: tp.width + 12, height: tp.height + 7);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.error.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
      return;
    }

    if (isActuator) {
      // Square housing with a short stem + crank stub on top — the schematic
      // shape used on ASME piping isos to mark valve actuator type. The text
      // (ACT=MOV / ACT M / ACT PV / ACT EHV) sits in a tertiary-accent chip
      // so commissioning teams pick it out from neighbouring valve labels.
      const iconW = 12.0;
      const iconH = 10.0;
      const iconGap = 6.0;
      const stemH = 4.0;
      final width = iconW + iconGap + tp.width + 14;
      final height = math.max(iconH + stemH + 2, tp.height) + 8;
      final rect = Rect.fromCenter(
          center: note.pos, width: width, height: height);
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rr, Paint()..color = cs.surface);
      canvas.drawRRect(
        rr,
        Paint()
          ..color = cs.tertiary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      final iconLeft = rect.left + 7;
      final iconCx = iconLeft + iconW / 2;
      // Housing centred vertically; stem rises above it so the icon reads as
      // "driver on top of the valve".
      final housingTop = rect.center.dy - iconH / 2 + stemH / 2;
      final housingRect = Rect.fromLTWH(iconLeft, housingTop, iconW, iconH);
      canvas.drawRect(
        housingRect,
        Paint()..color = cs.tertiary.withValues(alpha: 0.18),
      );
      canvas.drawRect(
        housingRect,
        Paint()
          ..color = cs.tertiary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      // Stem + crank stub on top — the classic actuator marker.
      final stem = Paint()
        ..color = cs.tertiary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(iconCx, housingTop),
        Offset(iconCx, housingTop - stemH),
        stem,
      );
      canvas.drawLine(
        Offset(iconCx - iconW * 0.25, housingTop - stemH),
        Offset(iconCx + iconW * 0.25, housingTop - stemH),
        stem,
      );
      tp.paint(
        canvas,
        Offset(iconLeft + iconW + iconGap, rect.center.dy - tp.height / 2),
      );
      return;
    }

    final rect = Rect.fromCenter(
      center: note.pos, width: tp.width + 12, height: tp.height + 7);
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(5));
    canvas.drawRRect(rr, Paint()..color = cs.secondaryContainer);
    canvas.drawRRect(
      rr,
      Paint()
        ..color = cs.secondary.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    tp.paint(canvas, note.pos - Offset(tp.width / 2, tp.height / 2));
  }

  void _drawPreview(Canvas canvas) {
    canvas.drawCircle(dragA!, 7.0, Paint()..color = cs.primary);
    _drawSeg(canvas, dragA!, dragB!, tool, alpha: 0.45);
    canvas.drawCircle(dragB!, 5.5,
      Paint()..color = cs.primary.withValues(alpha: 0.6));

    // Ghost-line indicator: when axis-lock is on, sketch a thin dashed
    // extension past dragB along the locked iso axis so the user sees which
    // heading the snap will commit to before lifting the finger.
    if (!axisLock) return;
    final delta = dragB! - dragA!;
    final len = delta.distance;
    if (len < s * 0.5) return;
    final unit = Offset(delta.dx / len, delta.dy / len);
    final tail = dragB! + unit * (s * 2.0);
    final ghost = Paint()
      ..color = cs.primary.withValues(alpha: 0.28)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    const dash = 4.0;
    const gap = 4.0;
    final segLen = (tail - dragB!).distance;
    var t = 0.0;
    while (t < segLen) {
      final a = dragB! + unit * t;
      final b = dragB! + unit * math.min(t + dash, segLen);
      canvas.drawLine(a, b, ghost);
      t += dash + gap;
    }
  }

  void _drawComp(Canvas canvas, _Comp c) {
    canvas.save();
    canvas.translate(c.pos.dx, c.pos.dy);
    // Elbow with two specific legs renders along the actual iso headings of
    // the connected pipes (no canvas rotation) — for every other symbol the
    // legacy 60°-step rotation still applies.
    if (c.t == _Tool.tee && c.spatialTee != null) {
      final tee=c.spatialTee!;
      final rays=[tee.run,tee.run * -1,if(tee.branch!=null) tee.branch!];
      final projected=rays.map((v)=>v.projected).toList();
      final scale=s*.46/projected.map((v)=>math.sqrt(v.x*v.x+v.y*v.y)).reduce(math.max);
      for(final v in projected) { canvas.drawLine(Offset.zero,Offset(v.x,v.y)*scale,_pipePaint); }
      canvas.drawCircle(Offset.zero,4.5,Paint()..color=cs.secondary);
      if(tee.branch==null) {
        final text=TextPainter(text:TextSpan(text:'?',style:TextStyle(fontFamily: kWorkshopFontFamily, color:cs.secondary,fontSize:12)),textDirection:TextDirection.ltr)..layout();
        text.paint(canvas,const Offset(5,5));
      }
      canvas.restore();return;
    }
    if (c.isElbow && c.spatialBend != null) {
      _symSpatialElbow(canvas, s * .46, c.spatialBend!);
      canvas.restore();
      return;
    }
    if (c.t == _Tool.elbow90 && c.dir2 != null) {
      _symElbowIso(canvas, s * 0.46, c.dir, c.dir2!);
      canvas.restore();
      return;
    }
    if (c.t == _Tool.tee && c.dir2 != null) {
      final r = s * .46;
      for (final g in [c.dir, c.dir2!, (c.dir2! + 3) % 6]) {
        final h = _isoHeadings[g];
        canvas.drawLine(Offset.zero, Offset(h.dx * r, h.dy * r), _pipePaint);
      }
      canvas.drawCircle(Offset.zero, 4.5, Paint()..color = cs.secondary);
      canvas.restore();
      return;
    }
    final spatial = c.spatialDirection?.projected;
    canvas.rotate(spatial == null ? -c.dir * math.pi / 3.0 : math.atan2(spatial.y, spatial.x));
    final r = s * 0.46;
    switch (c.t) {
      case _Tool.elbow90:         _symElbow90(canvas, r);   break;
      case _Tool.elbow45:         _symElbow45(canvas, r);   break;
      case _Tool.tee:             _symTee(canvas, r);       break;
      case _Tool.olet:            _symOlet(canvas, r);      break;
      case _Tool.reducer:
        // ECC↑ = flat top (steam mains), ECC↓ = flat bottom (pump suction).
        // Otherwise concentric — kept as the default symmetric trapezoid.
        final ecc = c.label.contains('ECC↑')
            ? 1
            : c.label.contains('ECC↓')
                ? -1
                : 0;
        _symReducer(canvas, r, ecc);
        break;
      case _Tool.flange:          _symFlange(canvas, r);    break;
      case _Tool.blindFlange:     _symBlind(canvas, r);     break;
      case _Tool.cap:             _symCap(canvas, r);       break;
      case _Tool.gateValve:       _symGate(canvas, r);      break;
      case _Tool.ballValve:       _symBall(canvas, r);      break;
      case _Tool.checkValve:      _symCheck(canvas, r);     break;
      case _Tool.globeValve:      _symGlobe(canvas, r);     break;
      case _Tool.butterflyValve:  _symButterfly(canvas, r); break;
      case _Tool.weld:            _symWeld(canvas, r, false); break;
      case _Tool.fieldWeld:       _symWeld(canvas, r, true);  break;
      case _Tool.support:         _symSupport(canvas, r);   break;
      case _Tool.instrument:      _symInstrument(canvas, r);break;
      case _Tool.spoolBreak:      _symSpoolBreak(canvas, r);break;
      case _Tool.northArrow:      _symNorth(canvas, r);     break;
      case _Tool.flowArrow:       _symFlow(canvas, r);      break;
      default: break;
    }
    canvas.restore();
  }

  /// Red dashed ring around any component whose cut-list spec is incomplete:
  /// an elbow without DN, or a physical fitting without a recorded length.
  /// Surfaces missing data visually so the fitter notices it before BOM export.
  void _drawMissingDataRing(Canvas canvas, _Comp c, Rect viewport, List<Rect> occupied) {
    final elbowWarning = c.isElbow
        ? isoElbowWarning(dn: c.dn, cteMm: c.cteMm, english: english)
        : null;
    bool missing = elbowWarning != null;
    // Tee / olet: no take-out means it contributed 0 mm to every cut around
    // it. Previously nothing on the canvas said so — the fitting looked as
    // finished as a fully specced elbow while quietly leaving its CTE out of
    // the maths.
    if (_isAxialTool(c.t) && _axialTakeoutOf(c) == null) missing = true;
    try {
      if (ComponentClassification.isPhysical(c.t.name) &&
          c.physicalLengthMm == null) {
        missing = true;
      }
    } catch (e) {
      // P0r-07: isPhysical throw here means the missing-data dashed-marker
      // is NOT drawn on the canvas — the welder doesn't see that the
      // component needs a body length entered. Log to surface the silent
      // corruption.
      debugPrint('missingMarker isPhysical threw: $e');
    }
    if (!missing) return;
    final radius = s * 0.52;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = cs.error;
    const dashOn = 4.0;
    const dashOff = 3.0;
    final circumference = 2 * math.pi * radius;
    final step = dashOn + dashOff;
    final n = (circumference / step).floor();
    final sweepOn = (dashOn / radius);
    final sweepStep = (step / radius);
    final rect = Rect.fromCircle(center: c.pos, radius: radius);
    for (int i = 0; i < n; i++) {
      canvas.drawArc(rect, i * sweepStep, sweepOn, false, paint);
    }
    // If DN is known, the elbow spec already names the missing CTE.
    if (c.isElbow && (c.dn ?? 0) > 0) return;
    // Keep an entered CTE separate from the missing DN warning.
    final cte = c.isElbow ? _axialTakeoutOf(c) : null;
    final tp = TextPainter(
      text: TextSpan(
        text: elbowWarning ?? (english ? 'no dimension' : 'brak wymiaru'),
        children: [
          if (cte != null)
            TextSpan(
              text: '\nCTE $cte mm',
              style: TextStyle(color: cs.tertiary),
            ),
        ],
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: cs.error,
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.2,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final chip = c.isElbow
        ? _elbowLabelRect(c.pos, tp.width + 6, tp.height + 2, viewport, occupied)
        : Rect.fromCenter(
            center: c.pos + Offset(0, radius + tp.height * 0.65 + 1),
            width: tp.width + 6,
            height: tp.height + 2,
          );
    occupied.add(chip);
    if (c.isElbow) {
      final delta = chip.center - c.pos;
      canvas.drawLine(
        c.pos + delta * (radius / delta.distance),
        chip.center,
        Paint()..color = cs.error.withValues(alpha: 0.6)..strokeWidth = 0.9,
      );
    }
    canvas.drawRect(
      chip,
      Paint()..color = _bgColor.withValues(alpha: 0.92),
    );
    tp.paint(canvas, Offset(chip.left + 3, chip.top + 1));
  }

  // Choose a clear side of the bend. Work in drawing coordinates so the
  // same labels also avoid welds, dimensions and other bends in the PDF.
  Rect _elbowLabelRect(Offset point, double width, double height,
      Rect viewport, List<Rect> occupied) {
    Iterable<Offset> candidates() sync* {
      for (final gap in const [20.0, 36.0, 52.0, 70.0, 92.0, 116.0]) {
        final x = width / 2 + gap, y = height / 2 + gap;
        yield* [Offset(0, -y), Offset(0, y), Offset(x, 0), Offset(-x, 0),
          Offset(x, -y), Offset(x, y), Offset(-x, -y), Offset(-x, y),
          Offset(x / 2, -y), Offset(-x / 2, -y), Offset(x / 2, y), Offset(-x / 2, y),
          Offset(x, -y / 2), Offset(-x, -y / 2), Offset(x, y / 2), Offset(-x, y / 2)];
      }
      // A phone can leave a slot between a CUT and the legend narrower
      // than the fixed steps above. Slide along the neighbouring card's
      // edge before accepting an overlap. Keep the leader near its joint.
      final x = width / 2 + 20, y = height / 2 + 20;
      final nearby = Rect.fromCenter(center: point,
          width: 2 * (width + 32), height: 2 * (height + 32));
      for (final box in occupied.reversed) {
        if (!nearby.overlaps(box)) continue;
        for (final gap in {(6 / viewScale).clamp(4.0, 12.0), 4.0}) {
          for (final dx in [box.left - point.dx - width / 2 - gap,
                            box.right - point.dx + width / 2 + gap]) {
            if (dx.abs() > x) continue;
            yield Offset(dx, y);
            yield Offset(dx, -y);
          }
          for (final dy in [box.top - point.dy - height / 2 - gap,
                            box.bottom - point.dy + height / 2 + gap]) {
            if (dy.abs() > y) continue;
            yield Offset(x, dy);
            yield Offset(-x, dy);
          }
        }
      }
    }
    Rect? best;
    var lowest = double.infinity;
    for (final offset in candidates()) {
      final rect = Rect.fromCenter(center: point + offset, width: width, height: height);
      final padded = rect.inflate(2);
      var cost = viewport.contains(padded.topLeft) && viewport.contains(padded.bottomRight)
          ? 0.0 : 1000.0;
      final line = Rect.fromPoints(point, rect.center).inflate(1);
      for (final box in occupied) {
        if (padded.overlaps(box)) {
          cost += 10;
        } else if (!box.contains(point) && line.overlaps(box)) {
          // A leader crossing a different label makes the callout ambiguous.
          final delta = box.center - point;
          if ((delta.dx * offset.dy - delta.dy * offset.dx).abs() <=
              offset.dy.abs() * box.width / 2 + offset.dx.abs() * box.height / 2) {
            cost += 1;
          }
        }
      }
      for (final pipe in items.whereType<_Seg>()) {
        final d = pipe.b - pipe.a;
        // Prefer a leader on the same side of each neighbouring run.
        final cross = offset.dx * d.dy - offset.dy * d.dx;
        if (cross.abs() > 1e-6) {
          final r = pipe.a - point;
          final t = (r.dx * d.dy - r.dy * d.dx) / cross;
          final u = (r.dx * offset.dy - r.dy * offset.dx) / cross;
          if (t > .01 && t < 1 && u >= 0 && u <= 1) cost += 5;
        }
        if (!Rect.fromPoints(pipe.a, pipe.b).inflate(3).overlaps(padded)) continue;
        // Project both the label and the pipe onto the pipe normal.
        final delta = rect.center - pipe.a;
        if ((delta.dx * d.dy - delta.dy * d.dx).abs() <=
            d.dy.abs() * (width / 2 + 5) + d.dx.abs() * (height / 2 + 5)) {
          cost += 100;
        }
      }
      if (cost < lowest) {
        best = rect;
        lowest = cost;
        if (cost == 0) break;
      }
    }
    return best!;
  }

  /// Elbow identification and take-out:
  ///   line 1 — DN + NPS                    (e.g. "DN50  2"")
  ///   line 2 — subtype + CTE in mm         (e.g. "90° LR · 76 mm")
  /// CTE shown in accent so the fitter spots the deducted value at a glance.
  void _drawElbowSpecLabel(Canvas canvas, _Comp c, Rect viewport, List<Rect> occupied) {
    final dn = c.dn;
    if (dn == null) return;
    final row = elbowTakeoutForDn(dn);
    final subtype = c.elbowSubtype;
    final angle = c.t == _Tool.elbow45 ? '45°' : '90°';
    // The automatic cut only uses a confirmed take-out. A catalogue suggestion
    // belongs in the editor and must not read like an applied deduction here.
    final cte = _axialTakeoutOf(c) ?? 0;

    final scale = _labelScale;
    final tag = c.hasScanTag ? '${c.scanRef} · ' : '';
    final line1 = TextSpan(
      text: row == null ? '${tag}DN$dn' : '${tag}DN$dn  ${row.nps}"',
      style: TextStyle(fontFamily: kWorkshopFontFamily, 
        color: cs.onSurface,
        fontSize: 9.5 * scale,
        fontWeight: FontWeight.w800,
      ),
    );
    final line2 = TextSpan(
      children: [
        TextSpan(
          text: '${subtype?.label ?? angle}  ',
          style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.onSurfaceVariant,
            fontSize: 9 * scale,
          ),
        ),
        TextSpan(
          text: cte > 0
              ? 'CTE $cte mm'
              : isoElbowWarning(dn: dn, cteMm: cte, english: english),
          style: TextStyle(fontFamily: kWorkshopFontFamily,
            color: cte > 0 ? cs.tertiary : cs.error,
            fontSize: 9.5 * scale,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
    final isLR = subtype == _ElbowSubtype.lr90 || subtype == _ElbowSubtype.lr45;
    // Bend radius of a B16.9 elbow = the 90° centre-to-end A of its family
    // (LR: 1.5 × NPS, SR: 1 × NPS) — NOT 1.5 × DN in millimetres, which put
    // DN100 at 150 instead of 152 and DN20 at 30 instead of 38.
    final radiusMm = subtype == null ? null : isoMatchedElbowRadiusMm(dn, subtype.name, cte);
    final line3 = TextSpan(
      text: radiusMm == null
          ? (english ? 'Check radius' : 'Sprawdź promień')
          : isLR
              ? 'R=1.5D · R=$radiusMm mm'
              : 'R=1.0D · R=$radiusMm mm',
      style: TextStyle(fontFamily: kWorkshopFontFamily, 
        color: cs.onSurfaceVariant,
        fontSize: 8.5 * scale,
      ),
    );
    final tp1 = TextPainter(text: line1, textDirection: TextDirection.ltr)
      ..layout();
    final tp2 = TextPainter(text: line2, textDirection: TextDirection.ltr)
      ..layout();
    final tp3 = TextPainter(text: line3, textDirection: TextDirection.ltr)
      ..layout();
    final w = math.max(math.max(tp1.width, tp2.width), tp3.width) + 8;
    final h = tp1.height + tp2.height + tp3.height + 5;
    final rect = _elbowLabelRect(c.pos, w, h, viewport, occupied);
    _leader(canvas, c.pos, rect, occupied, cs.tertiary);
    occupied.add(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = cs.surface.withValues(alpha: 0.95),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()
        ..color = cs.tertiary.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    tp1.paint(canvas, Offset(rect.left + 4, rect.top + 1));
    tp2.paint(canvas, Offset(rect.left + 4, rect.top + tp1.height + 2));
    tp3.paint(
        canvas, Offset(rect.left + 4, rect.top + tp1.height + tp2.height + 3));
  }

  void _leader(Canvas canvas, Offset anchor, Rect box, List<Rect> occupied, Color color) {
    final delta = box.center - anchor;
    final bounds = Rect.fromPoints(anchor, box.center).inflate(1);
    canvas.save();
    for (final obstacle in occupied) {
      if (!obstacle.contains(anchor) && obstacle.overlaps(bounds)) {
        canvas.clipRect(obstacle, clipOp: ui.ClipOp.difference);
      }
    }
    canvas.drawLine(anchor + delta * (5 / delta.distance), box.center,
        Paint()..color = color.withValues(alpha: .9)..strokeWidth = 1.35);
    canvas.restore();
  }

  void _drawScanJunction(Canvas canvas, _Comp c, Rect viewport, List<Rect> occupied) {
    final reducer = c.t == _Tool.reducer;
    final type = reducer
        ? (english ? 'Reducer' : 'Redukcja')
        : (english ? 'Tee' : 'Trójnik');
    final outlet = c.dnOut ?? (reducer ? null : c.dn);
    final sizes = 'DN${c.dn} / ${outlet == null ? '?' : 'DN$outlet'}';
    final length = c.physicalLengthMm;
    final tp = TextPainter(
      text: TextSpan(
        style: TextStyle(fontFamily: kWorkshopFontFamily, color: cs.onSurface,
            fontWeight: FontWeight.w800, fontSize: 9.5 * _labelScale),
        children: [
          TextSpan(text: '${c.scanRef} · $type\n'),
          TextSpan(text: sizes),
          if (reducer && length != null && length > 0)
            TextSpan(text: '\nH $length mm', style: TextStyle(color: cs.tertiary)),
        ],
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _drawPartTag(canvas, c, tp, viewport, occupied);
    tp.dispose();
  }

  void _drawCompLabel(Canvas canvas, _Comp c, Rect viewport, List<Rect> occupied) {
    // Weld labels may carry an NDT inspection suffix (RT/UT/PT/MT/VT) that
    // a fitter appends to flag which method qualified the weld. Render the
    // suffix italic + accent so it reads as metadata, not part of the W-N tag.
    if (c.t.isWeld) {
      final ndt = RegExp(r"\b(RT|UT|PT|MT|VT)\b").firstMatch(c.label);
      if (ndt != null) {
        final prefix = c.label.substring(0, ndt.start);
        final suffix = c.label.substring(ndt.start, ndt.end);
        final tail = c.label.substring(ndt.end);
        final tpNdt = TextPainter(
          text: TextSpan(
            style: TextStyle(fontFamily: kWorkshopFontFamily, 
              color: cs.error,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
            ),
            children: [
              TextSpan(text: prefix),
              TextSpan(
                text: suffix,
                style: const TextStyle(fontFamily: kWorkshopFontFamily, fontStyle: FontStyle.italic),
              ),
              if (tail.isNotEmpty) TextSpan(text: tail),
            ],
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        _drawPartTag(canvas, c, tpNdt, viewport, occupied);
        return;
      }
    }
    final tp = TextPainter(
      text: TextSpan(
        text: c.t == _Tool.reducer
            ? c.label.replaceAll('→', '/').replaceAll('ECC↑', english ? 'flat top' : 'góra')
                .replaceAll('ECC↓', english ? 'flat bottom' : 'dół')
            : c.label,
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: c.t.isWeld ? cs.error : cs.onSurface,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    if (c.t == _Tool.reducer || c.t.isWeld) {
      _drawPartTag(canvas, c, tp, viewport, occupied);
      return;
    }
    final pos = c.t == _Tool.instrument
        ? c.pos
        : c.pos + Offset(s * 0.32, -s * 0.36);
    if (c.t != _Tool.instrument) {
      final rect = Rect.fromCenter(
        center: pos, width: tp.width + 6, height: tp.height + 3);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = cs.surface,
      );
    }
    tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
  }

  void _drawPartTag(Canvas canvas, _Comp c, TextPainter tp,
      Rect viewport, List<Rect> occupied) {
    final box = _elbowLabelRect(c.pos, tp.width + 8, tp.height + 5, viewport, occupied);
    _leader(canvas, c.pos, box, occupied, c.t.isWeld ? cs.error : cs.tertiary);
    occupied.add(box);
    final card = RRect.fromRectAndRadius(box, const Radius.circular(3));
    canvas.drawRRect(card, Paint()..color = cs.surface);
    if (c.hasScanTag) {
      canvas.drawRRect(card, Paint()
        ..color = cs.tertiary.withValues(alpha: .55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .9);
    }
    tp.paint(canvas, box.topLeft + const Offset(4, 2.5));
  }

  Paint get _pipePaint => Paint()
    ..color = _inkColor
    ..strokeWidth = 5.0
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;

  Paint get _symPaint => Paint()
    ..color = paperMode ? const Color(0xFF333333) : cs.secondary
    ..strokeWidth = 2.8
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;

  Paint get _symFill => Paint()
    ..color = paperMode ? const Color(0xFF333333) : cs.secondary
    ..style = PaintingStyle.fill;

  /// Elbow rendered with two stubs along the actual iso headings of the
  /// connected pipes. [legA] / [legB] are indices into `_isoHeadings`
  /// (0..5 ↔ +I, −III, −II, −I, +III, +II). The arc bridges the angle
  /// between the two stubs at a small radius; the centre dot marks the
  /// elbow's CTE (centre-to-end) reference for the take-out.
  void _symElbowIso(Canvas canvas, double r, int legA, int legB) {
    final a = _isoHeadings[legA] * r;
    final b = _isoHeadings[legB] * r;
    // The grid intersection is the dimension origin, not a sharp corner.
    // Replace the short pipe stubs by a curve tangent to both legs.
    canvas.drawCircle(Offset.zero, r * .8, Paint()..color = _bgColor);
    final curve = Path()
      ..moveTo(a.dx, a.dy)
      ..lineTo(a.dx * .8, a.dy * .8)
      ..quadraticBezierTo(0, 0, b.dx * .8, b.dy * .8)
      ..lineTo(b.dx, b.dy);
    canvas.drawPath(curve, _pipePaint..color = cs.secondary..strokeWidth = 6);
  }

  void _symSpatialElbow(Canvas canvas, double r, IsoSpatialElbow bend) {
    final a=bend.incoming.projected,b=bend.outgoing.projected;
    final pa=Offset(a.x,a.y),pb=Offset(b.x,b.y);
    final physicalStub=r/math.max(pa.distance,pb.distance);
    final tangent=physicalStub*.55;
    final arc=bend.projectedArc(tangentMm:tangent);
    canvas.drawLine(-pa*physicalStub,Offset(arc.first.x,arc.first.y),_pipePaint);
    final path=Path()..moveTo(arc.first.x,arc.first.y);
    for(final point in arc.skip(1)) { path.lineTo(point.x,point.y); }
    canvas.drawPath(path,_pipePaint);
    canvas.drawLine(Offset(arc.last.x,arc.last.y),pb*physicalStub,_pipePaint);
    canvas.drawCircle(Offset.zero,4.5,Paint()..color=cs.secondary);
  }

  void _symElbow90(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset.zero, p);
    canvas.drawLine(Offset.zero, Offset(0, r), p);
    final arcR = r * 0.45;
    canvas.drawArc(
      Rect.fromCircle(center: Offset(-arcR, arcR), radius: arcR),
      -math.pi / 2, math.pi / 2, false,
      Paint()..color = cs.secondary..strokeWidth = 2.5..style = PaintingStyle.stroke);
    canvas.drawCircle(Offset.zero, 4.5, Paint()..color = cs.secondary);
  }

  void _symElbow45(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset.zero, p);
    canvas.drawLine(Offset.zero, Offset(r * 0.5, r * 0.866), p);
    canvas.drawCircle(Offset.zero, 4.5, Paint()..color = cs.secondary);
  }

  void _symTee(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(r, 0), p);
    canvas.drawLine(Offset.zero, Offset(0, -r),
      Paint()..color = cs.secondary..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round..style = PaintingStyle.stroke);
    canvas.drawCircle(Offset.zero, 5.0, Paint()..color = cs.secondary);
  }

  /// [ecc] — 0 = concentric (symmetric trapezoid), +1 = eccentric flat-top
  /// (top edge horizontal, taper on the bottom — used on steam mains to drain
  /// condensate), -1 = eccentric flat-bottom (bottom edge horizontal — used on
  /// horizontal pump suction to prevent vapour pockets).
  void _symReducer(Canvas canvas, double r, [int ecc = 0]) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.28, 0), p);
    canvas.drawLine(Offset(r * 0.12, 0), Offset(r, 0),
      Paint()..color = cs.primary..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round..style = PaintingStyle.stroke);
    // Concentric: top + bottom both taper symmetrically. Flat-top: top edge
    // stays horizontal at the large radius; small bore is pinned to the top.
    // Flat-bottom mirrors that. Small-bore diameter (smB - smT) is preserved
    // so the small end still reads as the right relative size.
    const lgY = 0.38; // large radius (×r), top is -lgY
    const smY = 0.18; // small radius (×r), top is -smY
    final xL = -r * 0.28; // large face x
    final xS =  r * 0.12; // small face x
    Path path;
    if (ecc > 0) {
      // Flat top: top runs straight from large face to small face.
      path = Path()
        ..moveTo(xL, -r * lgY)
        ..lineTo(xS, -r * lgY)
        ..lineTo(xS, -r * lgY + r * 2 * smY)
        ..lineTo(xL,  r * lgY)
        ..close();
    } else if (ecc < 0) {
      // Flat bottom: bottom runs straight.
      path = Path()
        ..moveTo(xL, -r * lgY)
        ..lineTo(xS,  r * lgY - r * 2 * smY)
        ..lineTo(xS,  r * lgY)
        ..lineTo(xL,  r * lgY)
        ..close();
    } else {
      path = Path()
        ..moveTo(xL, -r * lgY)
        ..lineTo(xS, -r * smY)
        ..lineTo(xS,  r * smY)
        ..lineTo(xL,  r * lgY)
        ..close();
    }
    canvas.drawPath(path, _symPaint..strokeWidth = 2.5);
    // Reduction-direction arrow tag (ASME B16.9 convention) — a short axial
    // arrow large-face → small-face with an "R" tail tag so the fitter reads
    // reduction sense at a glance without parsing the DNx→DNy chip. For
    // ecc<0 (flat bottom) we mirror below the body to clear the flat edge.
    final tagY = ecc < 0 ? r * 0.62 : -r * 0.62;
    final tagPaint = Paint()
      ..color = cs.secondary
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final shaftL = xL - r * 0.02;
    final shaftR = xS + r * 0.02;
    canvas.drawLine(Offset(shaftL, tagY), Offset(shaftR, tagY), tagPaint);
    final headPath = Path()
      ..moveTo(shaftR, tagY)
      ..lineTo(shaftR - r * 0.10, tagY - r * 0.06)
      ..lineTo(shaftR - r * 0.10, tagY + r * 0.06)
      ..close();
    canvas.drawPath(headPath, Paint()..color = cs.secondary);
    final rTag = TextPainter(
      text: TextSpan(
        text: 'R',
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
          color: cs.secondary,
          fontSize: 8.0,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    rTag.paint(canvas,
        Offset(shaftL - rTag.width - 2, tagY - rTag.height / 2));
  }

  void _symFlange(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.22, 0), p);
    canvas.drawLine(Offset(r * 0.22, 0), Offset(r, 0), p);
    final sp = _symPaint..strokeWidth = 3.2;
    canvas.drawLine(Offset(-r * 0.22, -r * 0.48), Offset(-r * 0.22, r * 0.48), sp);
    canvas.drawLine(Offset( r * 0.22, -r * 0.48), Offset( r * 0.22, r * 0.48), sp);
  }

  void _symBlind(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.16, 0), p);
    final sp = _symPaint..strokeWidth = 3.4;
    canvas.drawLine(Offset(-r * 0.16, -r * 0.5), Offset(-r * 0.16, r * 0.5), sp);
    final cap = Path()
      ..moveTo(-r * 0.16, -r * 0.5)
      ..lineTo(r * 0.12, -r * 0.32)
      ..lineTo(r * 0.12, r * 0.32)
      ..lineTo(-r * 0.16, r * 0.5)
      ..close();
    canvas.drawPath(cap, Paint()
      ..color = cs.secondary.withValues(alpha: 0.55)
      ..style = PaintingStyle.fill);
  }

  void _symCap(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.12, 0), p);
    final dome = Path()
      ..moveTo(-r * 0.12, -r * 0.42)
      ..quadraticBezierTo(r * 0.5, 0, -r * 0.12, r * 0.42)
      ..close();
    canvas.drawPath(dome, Paint()
      ..color = cs.secondary.withValues(alpha: 0.55)
      ..style = PaintingStyle.fill);
    canvas.drawPath(dome, _symPaint..strokeWidth = 2.4);
  }

  void _symGate(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.3, 0), p);
    canvas.drawLine(Offset(r * 0.3, 0), Offset(r, 0), p);
    final t1 = Path()
      ..moveTo(-r * 0.3, -r * 0.38)..lineTo(0, 0)..lineTo(-r * 0.3, r * 0.38)..close();
    final t2 = Path()
      ..moveTo(r * 0.3, -r * 0.38)..lineTo(0, 0)..lineTo(r * 0.3, r * 0.38)..close();
    canvas.drawPath(t1, _symFill);
    canvas.drawPath(t2, _symFill);
    canvas.drawLine(Offset.zero, Offset(0, -r * 0.5), _symPaint..strokeWidth = 2.5);
  }

  void _symBall(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.3, 0), p);
    canvas.drawLine(Offset(r * 0.3, 0), Offset(r, 0), p);
    final t1 = Path()
      ..moveTo(-r * 0.3, -r * 0.38)..lineTo(0, 0)..lineTo(-r * 0.3, r * 0.38)..close();
    final t2 = Path()
      ..moveTo(r * 0.3, -r * 0.38)..lineTo(0, 0)..lineTo(r * 0.3, r * 0.38)..close();
    canvas.drawPath(t1, _symFill);
    canvas.drawPath(t2, _symFill);
    canvas.drawCircle(Offset.zero, r * 0.2, Paint()..color = cs.surface);
    canvas.drawCircle(Offset.zero, r * 0.2, _symPaint..strokeWidth = 2.4);
    canvas.drawLine(Offset.zero, Offset(0, -r * 0.55), _symPaint..strokeWidth = 2.5);
  }

  void _symCheck(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(-r * 0.34, 0), p);
    canvas.drawLine(Offset(r * 0.34, 0), Offset(r, 0), p);
    final tri = Path()
      ..moveTo(-r * 0.34, -r * 0.38)
      ..lineTo(r * 0.34, 0)
      ..lineTo(-r * 0.34, r * 0.38)
      ..close();
    canvas.drawPath(tri, _symFill);
    canvas.drawLine(Offset(r * 0.34, -r * 0.4), Offset(r * 0.34, r * 0.4),
      _symPaint..strokeWidth = 2.6);
  }

  void _symWeld(Canvas canvas, double r, bool field) {
    canvas.drawLine(Offset(-r * 0.55, 0), Offset(-r * 0.2, 0), _pipePaint);
    canvas.drawLine(Offset(r * 0.2, 0), Offset(r * 0.55, 0), _pipePaint);
    if (field) {
      canvas.drawCircle(Offset.zero, r * 0.24,
        Paint()..color = cs.error..strokeWidth = 2.8..style = PaintingStyle.stroke);
      canvas.drawCircle(Offset.zero, r * 0.07,
        Paint()..color = cs.error..style = PaintingStyle.fill);
    } else {
      canvas.drawCircle(Offset.zero, r * 0.24,
        Paint()..color = cs.secondary..strokeWidth = 2.8..style = PaintingStyle.stroke);
      canvas.drawCircle(Offset.zero, r * 0.07, _symFill);
    }
  }

  void _symSupport(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r * 0.6, 0), Offset(r * 0.6, 0), p);
    final tri = Path()
      ..moveTo(0, 0)
      ..lineTo(-r * 0.32, r * 0.55)
      ..lineTo(r * 0.32, r * 0.55)
      ..close();
    canvas.drawPath(tri, _symPaint..strokeWidth = 2.4);
    canvas.drawLine(Offset(-r * 0.5, r * 0.55), Offset(r * 0.5, r * 0.55),
      _symPaint..strokeWidth = 2.4);
  }

  void _symInstrument(Canvas canvas, double r) {
    canvas.drawLine(Offset.zero, Offset(0, -r * 0.55),
      _symPaint..strokeWidth = 1.8);
    final c = Offset(0, -r * 0.95);
    canvas.drawCircle(c, r * 0.4, Paint()..color = cs.surface);
    canvas.drawCircle(c, r * 0.4, _symPaint..strokeWidth = 2.2);
  }

  void _symNorth(Canvas canvas, double r) {
    // Drawn pointing along +X (iso axis I, right) at dir=0 so the 60° rotation
    // steps cycle through the 6 iso headings (axis I/II/III × ±). This lets
    // [northArrowAxisMapping] read the arrow's heading straight off `dir`.
    final shaft = Paint()
      ..color = cs.tertiary
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(-r * 0.7, 0), Offset(r * 0.55, 0), shaft);
    final head = Path()
      ..moveTo(r * 0.95, 0)
      ..lineTo(r * 0.45, -r * 0.28)
      ..lineTo(r * 0.45, r * 0.28)
      ..close();
    canvas.drawPath(head, Paint()..color = cs.tertiary);
    final tickPaint = _symPaint..strokeWidth = 1.4;
    for (int i = 0; i < 8; i++) {
      final a = i * math.pi / 4;
      final cosA = math.cos(a), sinA = math.sin(a);
      // N (along +X here) gets a double mark — two parallel ticks offset
      // perpendicular to the radial — so the cardinal stays distinguishable.
      if (i == 0) {
        const off = 0.06;
        for (final s in const [-1.0, 1.0]) {
          canvas.drawLine(
            Offset(r * cosA - s * r * off * sinA,
                r * sinA + s * r * off * cosA),
            Offset(r * 1.08 * cosA - s * r * off * sinA,
                r * 1.08 * sinA + s * r * off * cosA),
            tickPaint,
          );
        }
      } else {
        canvas.drawLine(
          Offset(r * cosA, r * sinA),
          Offset(r * 1.08 * cosA, r * 1.08 * sinA),
          tickPaint,
        );
      }
    }
    final tp = TextPainter(
      text: TextSpan(
        text: 'N',
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.tertiary, fontSize: 13, fontWeight: FontWeight.w900),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(r * 0.72, -tp.height / 2));
  }

  void _symFlow(Canvas canvas, double r) {
    final paint = Paint()
      ..color = cs.tertiary
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(-r * 0.6, 0), Offset(r * 0.35, 0), paint);
    final head = Path()
      ..moveTo(r * 0.62, 0)
      ..lineTo(r * 0.2, -r * 0.3)
      ..lineTo(r * 0.2, r * 0.3)
      ..close();
    canvas.drawPath(head, Paint()..color = cs.tertiary);
  }

  /// Olet (weldolet / sockolet / threadolet) — a branch take-off without a
  /// full tee, welded directly onto a header. Drawn as a stubby triangle on
  /// the header centreline pointing toward the branch.
  void _symOlet(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(r, 0), p); // header
    final stub = Path()
      ..moveTo(-r * 0.25, 0)
      ..lineTo(0, -r * 0.85)
      ..lineTo(r * 0.25, 0)
      ..close();
    canvas.drawPath(stub, _symFill);
    canvas.drawPath(stub, _symPaint);
  }

  /// Globe valve — circular body with the line crossing through; a small
  /// inset square represents the seat / plug. Class flag drawn as a tick at
  /// the top stem.
  void _symGlobe(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(r, 0), p);
    canvas.drawCircle(Offset.zero, r * 0.55, _symPaint);
    canvas.drawCircle(Offset.zero, r * 0.22, Paint()..color = cs.secondary);
    // Stem
    canvas.drawLine(Offset(0, -r * 0.55), Offset(0, -r * 0.95), _symPaint);
    // Handwheel — short crossbar at top.
    canvas.drawLine(Offset(-r * 0.3, -r * 0.95), Offset(r * 0.3, -r * 0.95),
        _symPaint);
  }

  /// Butterfly valve — two open triangles facing each other along the line
  /// to suggest the disc plate seen edge-on.
  void _symButterfly(Canvas canvas, double r) {
    final p = _pipePaint;
    canvas.drawLine(Offset(-r, 0), Offset(r, 0), p);
    final body = Path()
      ..moveTo(-r * 0.7, -r * 0.55)
      ..lineTo(r * 0.7, r * 0.55)
      ..lineTo(-r * 0.7, r * 0.55)
      ..lineTo(r * 0.7, -r * 0.55)
      ..close();
    canvas.drawPath(body, _symPaint);
    canvas.drawCircle(Offset.zero, 3.5, Paint()..color = cs.secondary);
    canvas.drawLine(Offset(0, -r * 0.55), Offset(0, -r * 0.95), _symPaint);
  }

  /// Spool-break marker — a single zig-zag perpendicular to the pipe with
  /// the "BREAK" label, telling prefab where this assembly splits into
  /// shippable spools.
  void _symSpoolBreak(Canvas canvas, double r) {
    final stroke = Paint()
      ..color = cs.error
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    final zig = Path()
      ..moveTo(0, -r * 0.9)
      ..lineTo(r * 0.25, -r * 0.45)
      ..lineTo(-r * 0.25, 0)
      ..lineTo(r * 0.25, r * 0.45)
      ..lineTo(0, r * 0.9);
    canvas.drawPath(zig, stroke..style = PaintingStyle.stroke);
    final tp = TextPainter(
      text: TextSpan(
        text: 'BRK',
        style: TextStyle(fontFamily: kWorkshopFontFamily, 
            color: cs.error, fontSize: 8, fontWeight: FontWeight.w900),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(r * 0.55, -tp.height / 2));
  }

  @override
  bool shouldRepaint(_Painter old) =>
      !identical(focusedPipe, old.focusedPipe) ||
      version != old.version ||
      english != old.english ||
      cs != old.cs ||
      dragA != old.dragA ||
      dragB != old.dragB ||
      tool != old.tool ||
      axisLock != old.axisLock ||
      showStatusBox != old.showStatusBox ||
      showColorLegend != old.showColorLegend ||
      compassArea != old.compassArea ||
      slopeKeyLabel != old.slopeKeyLabel ||
      paperMode != old.paperMode ||
      viewOffset != old.viewOffset ||
      viewScale != old.viewScale;
}

// ═══════════════════════════════════════════════════════════════════════════
// Bottom sheet — batch dimension entry for all pipe segments.
// ═══════════════════════════════════════════════════════════════════════════
class _DimensionsSheet extends StatefulWidget {
  final IsoScanDao scanDao;
  final SketchLengthEnds? Function(_Seg) endsFor;
  final List<_Seg> segments;
  final Map<_Seg, TextEditingController> controllers;
  final List<_Comp> components;
  final Map<_Comp, TextEditingController> componentControllers;
  final Map<TextEditingController, List<_Comp>> joinable;
  final String Function(String pl, String en) tr;
  final String Function(_Tool tool) compName;

  /// DN the parent resolved for a component — its own, or the size of a pipe
  /// touching it. Shown on the row so a table pre-fill is never an anonymous
  /// number the fitter has to trust blind.
  final int? Function(_Comp comp) dnOf;

  const _DimensionsSheet({
    required this.scanDao,
    required this.endsFor,
    required this.segments,
    required this.controllers,
    required this.components,
    required this.componentControllers,
    required this.joinable,
    required this.tr,
    required this.compName,
    required this.dnOf,
  });

  @override
  State<_DimensionsSheet> createState() => _DimensionsSheetState();
}

class _DimensionsSheetState extends State<_DimensionsSheet> {
  late bool _showSaved = widget.components.every((c) => c.hasElbowDimension);
  TextEditingController? _invalid;

  // Count valid entries only. Readiness to cut still belongs to the cut engine.
  final _entered = <_Seg>{};
  final _count = ValueNotifier<int>(0);

  double? _length(String text) {
    if (text.trim().isEmpty) return null;
    try {
      final mm = parseIsoExpression(text);
      return mm > 0 ? mm : null;
    } on FormatException {
      return null;
    }
  }

  void _updateCount(_Seg seg, String text) {
    if (_length(text) != null) {
      _entered.add(seg);
    } else {
      _entered.remove(seg);
    }
    _count.value = _entered.length;
  }

  @override
  void initState() {
    super.initState();
    for (final entry in widget.controllers.entries) {
      _updateCount(entry.key, entry.value.text);
    }
  }

  @override
  void dispose() {
    _count.dispose();
    super.dispose();
  }

  Future<void> _useScan(int index, _Seg seg, TextEditingController ctrl) async {
    final ends = widget.endsFor(seg);
    if (ends == null) return;
    FocusScope.of(context).unfocus();
    final previous = ctrl.text;
    final mm = await showOwnerBoundBottomSheet<double>(
        context: context,
        isScrollControlled: true,
        builder: (_) => IsoScanLengthPicker(
            dao: widget.scanDao, label: sketchPipeLabel(index + 1),
            previous: previous.trim(), ends: ends));
    if (!mounted || mm == null || ctrl.text != previous ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    ctrl.text = isoLengthExpression(mm);
    _updateCount(seg, ctrl.text);
  }

  Widget _joinOption(_Comp comp, TextEditingController ctrl) {
    final candidates = widget.joinable[ctrl]!;
    final saved = candidates.where((c) => c.hasElbowDimension);
    final target = saved.first.cteMm.toString();
    final count = candidates.length;
    bool available() {
      final text = ctrl.text.trim();
      if (text.isNotEmpty && text != target) return false;
      final fields = widget.componentControllers;
      return saved.every((c) => fields[c] == fields[saved.first] &&
              fields[c]!.text.trim() == target) &&
          candidates.where((c) => !c.hasElbowDimension).every((c) => fields[c] == ctrl);
    }

    if (!available()) return const SizedBox.shrink();
    return TextButton.icon(
      key: ValueKey('iso-join-${widget.components.indexOf(comp)}'),
      icon: const Icon(Icons.link, size: 18),
      label: Text(widget.tr(
          'Ustaw wspólne $target mm (×$count)',
          'Share $target mm (×$count)')),
      onPressed: () {
        if (!available()) return;
        FocusScope.of(context).unfocus();
        setState(() {
          final recorded = widget.componentControllers[saved.first]!;
          for (final c in candidates) {
            widget.componentControllers[c] = recorded;
          }
          _showSaved = true;
          if (_invalid == ctrl) _invalid = null;
        });
      },
    );
  }

  void _calculate() {
    for (final entry in widget.componentControllers.entries) {
      final text = entry.value.text.trim();
      if (text.isEmpty && !entry.key.hasElbowDimension) continue;
      if ((int.tryParse(text) ?? 0) <= 0) {
        setState(() => _invalid = entry.value);
        return;
      }
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final groups = <TextEditingController, List<_Comp>>{};
    var hidden = 0;
    for (final c in widget.components) {
      if (!_showSaved && c.hasElbowDimension) {
        hidden++;
        continue;
      }
      (groups[widget.componentControllers[c]!] ??= []).add(c);
    }
    final rows = groups.values.toList(growable: false);
    return DraggableScrollableSheet(
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      minChildSize: 0.4,
      expand: false,
      builder: (ctx, scrollCtrl) {
        return Container(
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    Icon(Icons.straighten, color: cs.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.tr('Wymiary segmentów',
                            'Segment dimensions'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _count,
                        builder: (context, count, _) => Text(
                          '$count / ${widget.segments.length}',
                          semanticsLabel: widget.tr(
                            'Wpisano $count z ${widget.segments.length} wymiarów',
                            '$count of ${widget.segments.length} lengths entered',
                          ),
                          style: TextStyle(fontFamily: kWorkshopFontFamily,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _invalid != null
                      ? widget.tr('Sprawdź zaznaczony wymiar komponentu poniżej.',
                          'Check the highlighted component dimension below.')
                      : widget.tr(
                    'R1, R2… jak na szkicu. Wpisz mm, działanie lub użyj ikony skanera. Nieznany wymiar zostaw pusty.',
                    'R1, R2… match the sketch. Enter mm, a calculation or tap the scanner icon. Leave unknown lengths blank.',
                  ),
                  style: TextStyle(fontFamily: kWorkshopFontFamily, 
                    fontSize: 12,
                    color: _invalid != null ? cs.error : cs.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.separated(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  // segments + optional components section header + each comp.
                  itemCount: widget.segments.length +
                      (widget.components.isEmpty
                          ? 0
                          : 1 + rows.length + (hidden > 0 ? 1 : 0)),
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, i) {
                    if (i >= widget.segments.length) {
                      final compIdx = i - widget.segments.length;
                      if (compIdx == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 4),
                          child: Row(children: [
                            Icon(Icons.settings_input_composite,
                                color: cs.secondary, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Text(
                              widget.tr(
                                  'Komponenty — wymiary do osi (mm)',
                                  'Components — centre-to-end dim (mm)'),
                              style: TextStyle(fontFamily: kWorkshopFontFamily, 
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: cs.onSurfaceVariant,
                                letterSpacing: 0.4,
                              ),
                            )),
                          ]),
                        );
                      }
                      if (compIdx > rows.length) {
                        return OutlinedButton.icon(
                          key: const ValueKey('iso-edit-saved-elbows'),
                          onPressed: () => setState(() => _showSaved = true),
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(widget.tr('Edytuj zapisane kolana ($hidden)',
                              'Edit saved elbows ($hidden)')),
                        );
                      }
                      final group = rows[compIdx - 1];
                      final comp = group.first;
                      final cctrl = widget.componentControllers[comp]!;
                      final resolvedDn = widget.dnOf(comp);
                      final linked = [
                        if (group.length == 1)
                          for (final (index, pipe) in widget.segments.indexed)
                            if ((pipe.a - comp.pos).distance < kSketchJointTolerance ||
                                (pipe.b - comp.pos).distance < kSketchJointTolerance)
                              sketchPipeLabel(index + 1),
                      ];
                      // Was `comp.dn`, which is null on exactly the fittings
                      // that land in this list — the row said "Trójnik" with
                      // no size next to a pre-filled table value.
                      final dnTag =
                          resolvedDn != null ? ' · DN$resolvedDn' : '';
                      final isAxial = _isAxialTool(comp.t);
                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: cs.outlineVariant),
                        ),
                        child: Row(children: [
                          Container(
                            width: 32,
                            height: 32,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: cs.secondary.withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.tune,
                                size: 16, color: cs.secondary),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${widget.compName(comp.dimensionTool)}$dnTag'
                                  '${comp.elbowSubtype == null ? "" : comp.shortRadius ? " · SR" : " · LR"}'
                                  '${group.length > 1 ? "  × ${group.length}" : ""}'
                                  '${linked.isEmpty ? "" : " · ${linked.join(" / ")}"}',
                                  style: const TextStyle(fontFamily: kWorkshopFontFamily, 
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 4),
                                TextField(
                                  key: ValueKey('iso-component-${widget.components.indexOf(comp)}'),
                                  controller: cctrl,
                                  onChanged: (_) {
                                    if (cctrl == _invalid || widget.joinable.isNotEmpty) {
                                      setState(() {
                                        if (cctrl == _invalid) _invalid = null;
                                      });
                                    }
                                  },
                                  keyboardType: numberKeyboard(decimal: false),
                                  inputFormatters: numberInputFormatters(decimal: false),
                                  textInputAction: TextInputAction.next,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    errorText: cctrl == _invalid ? widget.tr(
                                        'Wpisz wymiar większy od zera', 'Enter a length above zero') : null,
                                    errorMaxLines: 2,
                                    // Tee / olet ask for a CTE too, not a body
                                    // length — the old `isElbow` test showed
                                    // them the wrong prompt entirely.
                                    hintText: isAxial
                                        ? widget.tr(
                                            'Wymiar do osi',
                                            'Centre-to-end')
                                        : widget.tr(
                                            'Długość fizyczna np. 178',
                                            'Physical length e.g. 178'),
                                    suffixText: 'mm',
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                                if (widget.joinable.containsKey(cctrl)) _joinOption(comp, cctrl),
                                if (group.length > 1)
                                  Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                                    Text(widget.tr('Wspólny wymiar do osi', 'Shared centre-to-end'),
                                        style: Theme.of(context).textTheme.bodySmall),
                                    TextButton(
                                      key: ValueKey('iso-separate-${widget.components.indexOf(comp)}'),
                                      onPressed: () => setState(() {
                                        for (final other in group.skip(1)) {
                                          final restore = !comp.hasElbowDimension && other.hasElbowDimension;
                                          widget.componentControllers[other] = TextEditingController(
                                              text: restore ? other.cteMm.toString() : cctrl.text);
                                        }
                                      }),
                                      child: Text(widget.tr('Wpisz osobno', 'Enter separately')),
                                    ),
                                  ]),
                              ],
                            ),
                          ),
                        ]),
                      );
                    }
                    final seg = widget.segments[i];
                    final ctrl = widget.controllers[seg]!;
                    final hasCalc = seg.calc != null;
                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: hasCalc
                              ? cs.primary.withValues(alpha: 0.3)
                              : cs.outlineVariant,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                            ),
                            padding: const EdgeInsets.all(3),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                sketchPipeLabel(i + 1),
                                style: TextStyle(fontFamily: kWorkshopFontFamily,
                                  fontWeight: FontWeight.w800,
                                  color: cs.primary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ValueListenableBuilder<TextEditingValue>(
                              valueListenable: ctrl,
                              builder: (context, value, _) {
                                final text = value.text.trim();
                                final mm = _length(text);
                                final invalid = text.isNotEmpty && mm == null;
                                final helper = seg.calc?.needsCheck == true
                                    ? widget.tr('Do sprawdzenia · bez CUT', 'To verify · no CUT')
                                    : _CutCalc(text).isReference
                                        ? widget.tr('Wymiar pomocniczy · bez CUT', 'Reference only · no CUT')
                                        : mm != null && double.tryParse(text.replaceAll(',', '.')) == null
                                            ? 'ISO = ${isoLengthExpression(mm)} mm'
                                            : null;
                                return TextField(
                                  key: ValueKey('iso-run-${i + 1}'),
                                  onChanged: (v) => _updateCount(seg, v),
                                  controller: ctrl,
                                  keyboardType: numberKeyboard(signed: true),
                                  inputFormatters: isoExpressionInputFormatters(),
                                  textInputAction:
                                      i == widget.segments.length - 1
                                          ? TextInputAction.done
                                          : TextInputAction.next,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    helperText: helper,
                                    errorText: invalid ? widget.tr('Sprawdź wymiar lub działanie', 'Check the length or calculation') : null,
                                    errorMaxLines: 2,
                                    helperMaxLines: 3,
                                    hintText: widget.tr('Wymiar ISO (mm)', 'ISO dimension (mm)'),
                                    suffixText: 'mm',
                                    suffixIcon: widget.endsFor(seg) == null ? null : IconButton(
                                      key: ValueKey('iso-scan-run-${i + 1}'),
                                      tooltip: widget.tr('Wstaw wymiar ze skanu', 'Use scanned length'),
                                      onPressed: () => _useScan(i, seg, ctrl),
                                      icon: const Icon(Icons.document_scanner_outlined, size: 21),
                                    ),
                                    border: const OutlineInputBorder(),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: Text(
                              widget.tr('Anuluj', 'Cancel')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: _calculate,
                          icon: const Icon(Icons.content_cut),
                          label: Text(widget.tr(
                              'Oblicz cut list', 'Calculate cut list')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ─── Axis compass legend ──────────────────────────────────────────────────────
//
// Floating chip top-right of canvas. Shows the three iso axes (I/II/III) with
// the colour code used on per-line axis tags so the monter learns at a glance
// which direction is which. Static for now; future iteration will let the user
// rotate the mapping (drag/tap to swap which screen axis = real-world N/E/Up).

class _AxisCompass extends StatelessWidget {
  final ColorScheme cs;
  final _AxisMapping? mapping;
  final bool compact;
  const _AxisCompass({
    required this.cs,
    required this.mapping,
    required this.compact,
  });

  String _roleLabel(BuildContext context, _Axis a) {
    final role = mapping?.roleFor(a);
    if (role == 'N') return context.tr(pl: 'N–S', en: 'N–S');
    if (role == 'E') return context.tr(pl: 'E–W', en: 'E–W');
    if (role == 'U') return context.tr(pl: 'góra/dół', en: 'up/down');
    return switch (a) {
      _Axis.i => context.tr(pl: 'poziom A', en: 'horiz A'),
      _Axis.ii => context.tr(pl: 'poziom B', en: 'horiz B'),
      _Axis.iii => context.tr(pl: 'pion', en: 'vertical'),
      _Axis.off => '',
    };
  }

  @override
  Widget build(BuildContext context) {
    final arrows = SizedBox(
      width: 64,
      height: 64,
      child: CustomPaint(
        key: const ValueKey('iso-axis-compass'),
        painter: _AxisCompassPainter(mapping: mapping, brightness: cs.brightness),
      ),
    );
    return Container(
      padding: compact
          ? const EdgeInsets.all(7)
          : const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant, width: 0.8),
      ),
      child: compact
          ? Semantics(
              label: [
                for (final axis in const [_Axis.i, _Axis.ii, _Axis.iii])
                  '${axis.label} ${_roleLabel(context, axis)}',
              ].join(', '),
              child: arrows,
            )
          : Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            mapping == null
                ? context.tr(pl: 'OSIE ISO', en: 'ISO AXES')
                : context.tr(pl: 'KIERUNKI 3D', en: '3D DIRECTIONS'),
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: cs.onSurfaceVariant,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(child: arrows),
          const SizedBox(height: 6),
          for (final a in const [_Axis.i, _Axis.ii, _Axis.iii])
            _legendRow(
              a.ink(cs.brightness),
              mapping?.roleFor(a).isNotEmpty == true
                  ? mapping!.roleFor(a)
                  : a.label,
              _roleLabel(context, a),
            ),
          if (mapping == null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                context.tr(
                  pl: 'Dodaj strzałkę N, by opisać osie.',
                  en: 'Add a north arrow to label the axes.',
                ),
                style: TextStyle(
                  fontSize: 8,
                  fontStyle: FontStyle.italic,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _legendRow(Color c, String tag, String label) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 16,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: c.withValues(alpha: 0.5), width: 0.7),
          ),
          child: Text(tag,
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w900,
                color: c,
              )),
        ),
        const SizedBox(width: 5),
        Text(label,
            style: TextStyle(
              fontSize: 9,
              color: cs.onSurfaceVariant,
            )),
      ]),
    );
  }
}

class _AxisCompassPainter extends CustomPainter {
  final Brightness brightness;
  final _AxisMapping? mapping;
  const _AxisCompassPainter({required this.mapping, required this.brightness});

  Offset _positive(_Axis axis, int fallback) {
    final m = mapping;
    if (m == null) return _isoHeadings[fallback];
    if (axis == m.nsAxis) return m.northVec;
    return axis == m.upAxis ? m.upVec : m.eastVec;
  }

  String _labelFor(_Axis a) {
    if (mapping == null) return a.label;
    final role = mapping!.roleFor(a);
    return role.isNotEmpty ? role : a.label;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    const r = 21.0;
    // Keep the colours attached to grid axes. The arrowheads must follow
    // the same positive directions as pipe labels and the North symbol.
    final dirs = <(Offset, Color, _Axis)>[
      (_positive(_Axis.i, 0) * r, _Axis.i.ink(brightness), _Axis.i),
      (_positive(_Axis.ii, 5) * r, _Axis.ii.ink(brightness), _Axis.ii),
      (_positive(_Axis.iii, 4) * r, _Axis.iii.ink(brightness), _Axis.iii),
    ];

    for (final d in dirs) {
      final v = d.$1;
      final color = d.$2;
      final label = _labelFor(d.$3);
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(c - v, c + v, paint);
      final unit = v / v.distance;
      final perp = Offset(-unit.dy, unit.dx);
      final tip = c + v;
      canvas.drawLine(tip, tip - unit * 5 + perp * 3, paint);
      canvas.drawLine(tip, tip - unit * 5 - perp * 3, paint);

      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontFamily: kWorkshopFontFamily,
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, tip + unit * 7 - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant _AxisCompassPainter old) =>
      old.brightness != brightness || old.mapping?.northVec != mapping?.northVec;
}

// ─── P1-18 — Icon-only "Usuń" header button with second-tap confirm ──────────
//
// First tap arms the button (icon turns red, label flips to "Potwierdź" /
// "Confirm" and the hit area is held for 3 s). Second tap inside that window
// fires [onConfirmed]; otherwise the button silently re-disarms. Keeps a
// destructive footer button out of the OK row where it kept getting
// glove-mis-tapped, while still requiring two deliberate taps.
class _RemoveHeaderButton extends StatefulWidget {
  final String Function(String pl, String en) tr;
  final VoidCallback onConfirmed;
  const _RemoveHeaderButton({required this.tr, required this.onConfirmed});

  @override
  State<_RemoveHeaderButton> createState() => _RemoveHeaderButtonState();
}

class _RemoveHeaderButtonState extends State<_RemoveHeaderButton> {
  bool _armed = false;
  Timer? _disarm;

  @override
  void dispose() {
    _disarm?.cancel();
    super.dispose();
  }

  void _handleTap() {
    if (_armed) {
      _disarm?.cancel();
      widget.onConfirmed();
      return;
    }
    setState(() => _armed = true);
    _disarm?.cancel();
    _disarm = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _armed = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final label = _armed
        ? widget.tr('Potwierdź usunięcie', 'Confirm remove')
        : widget.tr('Usuń odcinek', 'Remove segment');
    return Semantics(
      button: true,
      label: label,
      child: IconButton(
        tooltip: label,
        icon: Icon(
          _armed ? Icons.delete_forever : Icons.delete_outline,
          color: cs.error,
        ),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        onPressed: _handleTap,
      ),
    );
  }
}
