/// Turns an AI isometric scan into a project plan the app can save.
///
/// This is the missing link of the ISO-scanner module. Until now a fitter
/// photographed a drawing, got the dimensions read back on screen — and then
/// had to retype every one of them into the segment builder by hand. This
/// layer converts an [AiScanResult] into:
///
///   * a [ScanProjectDraft] — the project header (diameter, wall thickness,
///     material group) as far as it can be derived from the title block and
///     the bill of materials,
///   * a list of [PlannedSegment] in route order, each carrying its ISO
///     dimension and its two end components,
///   * [ScanPlan.gaps] — what still has to be asked of the user before the
///     plan can be written to the database,
///   * [ScanPlan.warnings] — what the screen should flag but which does not
///     block a save.
///
/// The layer is deliberately pure: no database, no network, no BuildContext.
/// Bilingual text is carried as two plain strings on [ScanIssue] so a screen
/// can pick a language without this file importing the UI.
///
/// Two rules drive every decision here:
///
///   1. Nothing is invented. A number that could not be read off the drawing
///      or looked up in a dimensional standard stays `null` and becomes a
///      gap. A plausible-looking wrong length is worse than a blank field —
///      it gets cut.
///   2. CUT length is never computed locally. [PrefabEngine] is the single
///      source of truth and is called only when every input it needs is
///      actually known.
library;

import 'dart:convert';

import '../data/pipe_schedules.dart';
import '../models/iso_fitting.dart';
import '../domain/iso_notebook/iso_length_text.dart';
import '../domain/fitter/size_query.dart';
import 'scan_markings.dart';
import '../models/prefab/component_behaviour.dart';
import '../models/prefab/dim_ref.dart';
import 'component_classification.dart';
import 'iso_parser.dart';
import 'iso_dimension_marks.dart';
import 'iso_scanner_ai.dart';
import 'scan_bom_category.dart';
import 'prefab_engine.dart';
import 'scan_geometry.dart';
import 'scan_graph.dart';
import 'takeout_catalog.dart';
import 'unit_parser.dart';

export 'scan_graph.dart' show PortRole;

// ─────────────────────────────────────────────────────────────────────────
// Vocabulary
// ─────────────────────────────────────────────────────────────────────────

/// What a planned value was derived from. Lets a screen label a prefilled
/// field ("from the drawing") and lets a test assert that a number was not
/// conjured out of nothing.
enum ScanValueSource {
  /// Not known — the field is blank and waiting for the user.
  none,

  /// Supplied by the caller (the fitter already set up the project).
  caller,

  /// Derived from the scan: title block, bill of materials or line number,
  /// possibly via a dimensional standard table.
  scan,
}

/// Where a run's dimension reference (the stop on each side) came from.
enum ScanRefSource {
  /// Not settled — the fitter has to answer.
  none,

  /// Follows from the two ends alone (no bodied component on either).
  derived,

  /// Read off the drawing's dimension line (`CL` / `FACE` / `EOP`) with
  /// high confidence, where the code maps to exactly one stop.
  drawing,

  /// Confirmed by the fitter on the review screen.
  fitter,
}

/// How a segment end behaves, in the vocabulary the segments table already
/// uses for `start_kind` / `end_kind`.
enum ScanEndKind { logical, axial, nonAxial }

extension ScanEndKindX on ScanEndKind {
  /// Value written to `segments.start_kind` / `segments.end_kind`.
  String get code {
    switch (this) {
      case ScanEndKind.logical:
        return 'logical';
      case ScanEndKind.axial:
        return 'axial';
      case ScanEndKind.nonAxial:
        return 'nonAxial';
    }
  }
}

/// Every distinct thing this planner can complain about.
///
/// Codes exist so the screen can react structurally (highlight a dimension,
/// open the take-out picker) instead of matching on message text.
enum ScanIssueCode {
  /// The backend returned an error / "not an isometric".
  scanFailed,

  /// An answer or a weld cannot be attributed to just one drawing item.
  ambiguousScanIds,

  /// Nothing left to plan after auxiliary lines were dropped.
  noUsableSegments,

  /// Drawing helper lines were skipped; informational only.
  auxiliarySegmentsSkipped,

  /// Project diameter could not be derived.
  missingDiameter,

  /// Project wall thickness could not be derived.
  missingWallThickness,

  /// SS / CS could not be told apart from the title block.
  missingMaterialGroup,

  /// A segment carries no readable dimension.
  missingDimension,

  /// The model was unsure about a dimension. Blocking while the number was
  /// read (the fitter confirms it), a warning when it was not read at all.
  lowConfidence,

  /// A component type the app does not know.
  unknownComponentType,

  /// `fromId` / `toId` points at a component that is not in the scan.
  unresolvedComponentRef,

  /// An end component needs a take-out we cannot look up yet.
  missingTakeout,

  /// The drawing could have been dimensioned to a face or to an end and
  /// there is no way to tell from a photo — the user has to say which.
  dimensionReferenceUnknown,

  /// Inputs were complete but the resulting cut is not a positive length.
  cutImpossible,

  /// One reducer cannot be included in the pipe dimensions on both sides.
  reducerDeductedTwice,

  /// Adjacent dimensions share a witness but both stop short of the body.
  reducerBodyOmitted,

  /// A component is touched by more than two pipe segments (a tee header).
  branchInRoute,

  /// The scan produced more than one disconnected run.
  routeNotContinuous,

  /// A 90° elbow take-out defaulted to long radius.
  takeoutAssumedLongRadius,

  /// A valve was found but its type (gate / ball / check…) is unknown.
  valveTypeUnknown,

  /// A reducer sits in the route, so the diameter changes downstream.
  reducerChangesDiameter,

  // ── v2 (graph, per-run sizes, geometry) ─────────────────────────────

  /// A tee / olet whose run cannot be told from its branch where it matters
  /// (a reducing tee: C vs M), or a node that is not a tee with more than
  /// two runs. Blocks only the runs meeting there.
  branchAmbiguous,

  /// The nominal size of this run is not known (past a reducer whose sides
  /// the drawing does not tell apart). Blocks only this run.
  missingSegmentDiameter,

  /// The wall of this run is not known (a size other than the project's and
  /// no schedule to look it up). Blocks only this run.
  missingSegmentWall,

  /// Two readings of the same run's size disagree.
  diameterConflict,

  /// Different piece marks on the same continuous pipe.
  spoolConflict,

  /// The printed projections do not describe one straight header.
  headerDirectionConflict,

  /// A tee without printed sizes was taken as an equal tee (M = C).
  teeAssumedEqual,

  /// A socket take-out replaces the project root gap on this side only.
  socketWeldWithGap,

  /// The printed skew length of an offset disagrees with its projections.
  /// Blocks the run until the fitter confirms the dimension.
  offsetDimensionMismatch,

  /// The length of an offset was derived from its projections (√ of the
  /// squares) — informational, the formula is shown.
  dimensionFromProjections,

  /// The bend at an elbow, from the directions of its two runs, is not the
  /// elbow's angle. Blocks the two runs (their take-out would be wrong).
  elbowAngleMismatch,

  /// A run that is not along an axis — an offset / rolling offset.
  offsetInRoute,

  /// The chain of run dimensions does not close against an overall
  /// dimension, an elevation mark or itself (a loop).
  closureMismatch,

  /// An elbow cut to an angle other than 45° / 90°: its take-out is the
  /// segment formula of B16.9 §6.2.4.
  cutElbow,

  // ── 2026-09 (przegląd G3) ───────────────────────────────────────────

  /// The dimension as printed (`rawDimension`, units normalised) and the
  /// number the model gave (`dimensionMm`) disagree. Blocks the run until the
  /// fitter re-enters the dimension from the drawing — the model's own
  /// feet-and-inches conversion is exactly what can go wrong silently.
  dimensionTextMismatch,

  /// Two different readings at the same location on the source photo.
  printConflict,

  /// A flange without a stated type (no `flangeType`, no WN / SO marking)
  /// was proposed as a weld neck (its Y comes off at the gasket face). The
  /// reference is not taken from the drawing for it: the fitter confirms —
  /// a slip-on there leaves the pipe tens of millimetres short.
  flangeAssumedWeldNeck,

  /// The model read a dimension with medium confidence ("slightly
  /// illegible"). Not blocking, but highlighted for a glance.
  mediumConfidence,
}

/// One gap or warning, with both UI languages baked in.
class ScanIssue {
  final ScanIssueCode code;

  /// True when the plan must not be saved until this is resolved.
  final bool blocking;

  final String pl;
  final String en;

  /// [AiSegment.id] this issue belongs to, when it is segment-scoped.
  final String? segmentId;

  /// [AiComponent.id] this issue belongs to, when it is component-scoped.
  final String? componentId;

  /// The dimension as printed on the drawing, so the screen can highlight
  /// exactly the number the fitter should re-check.
  final String? dimensionLabel;

  const ScanIssue({
    required this.code,
    required this.blocking,
    required this.pl,
    required this.en,
    this.segmentId,
    this.componentId,
    this.dimensionLabel,
  });

  /// Message in the requested language.
  String text({required bool polish}) => polish ? pl : en;

  @override
  String toString() => 'ScanIssue(${code.name}, '
      'blocking: $blocking, segment: $segmentId, component: $componentId)';
}

// ─────────────────────────────────────────────────────────────────────────
// Plan model
// ─────────────────────────────────────────────────────────────────────────

/// Project header proposal. Every field is nullable: an unreadable title
/// block leaves the form blank rather than filling it with a guess.
class ScanProjectDraft {
  /// Suggested project name — the line number, else the drawing number.
  final String? name;

  /// Nominal diameter, when it could be resolved against the pipe table.
  final int? dn;

  /// Outside diameter in mm — what `projects.diameter_mm` stores.
  final double? diameterMm;

  final double? wallThicknessMm;

  /// Schedule normalised to a key of [kSchedules], e.g. `40`, `STD`, `10S`.
  final String? schedule;

  /// `SS` or `CS`, the two groups the component library is filtered by.
  final String? materialGroup;

  /// Raw material text as printed, kept for display even when it could not
  /// be classified.
  final String? materialText;

  final ScanValueSource diameterSource;
  final ScanValueSource wallThicknessSource;
  final ScanValueSource materialGroupSource;

  // ── Identification from the title block (schema v22) ─────────────────
  /// Line number as printed.
  final String? lineNo;

  /// Drawing (isometric) number and its revision.
  final String? isoNo;
  final String? isoRev;

  /// Piping class (spec).
  final String? spec;

  const ScanProjectDraft({
    this.name,
    this.dn,
    this.diameterMm,
    this.wallThicknessMm,
    this.schedule,
    this.materialGroup,
    this.materialText,
    this.diameterSource = ScanValueSource.none,
    this.wallThicknessSource = ScanValueSource.none,
    this.materialGroupSource = ScanValueSource.none,
    this.lineNo,
    this.isoNo,
    this.isoRev,
    this.spec,
  });

  /// Whether every column `projects` requires is filled in.
  bool get isComplete =>
      diameterMm != null && wallThicknessMm != null && materialGroup != null &&
      _validPipeBore(diameterMm, wallThicknessMm);
}

/// One end of a planned pipe segment.
class ScanEndpoint {
  /// [AiComponent.id], or null for an open end.
  final String? componentId;

  /// The type string exactly as the model returned it, for display.
  final String? rawType;

  /// The component label from the drawing, when there was one.
  final String? label;

  final ScanEndKind kind;

  /// Geometric behaviour per [ComponentClassification]; null when the type
  /// was not recognised.
  final ComponentBehaviour? behaviour;

  /// Tool name the type resolved to (`elbow90`, `flange`, `gateValve`…) — the
  /// vocabulary of [ComponentClassification]. Null for an open end or an
  /// unrecognised type.
  final String? tool;

  /// Centre-to-end (take-out) in mm for an axial fitting; `0` for an end the
  /// dimension stops at (a face, an open end, a weld). Null means "not known
  /// yet" and blocks the cut.
  final double? takeoutMm;

  /// Body length in mm along the run, when a dimensional standard gives one
  /// unambiguously: a weld-neck flange's Y, a valve's face-to-face, a
  /// reducer's H. Taken off only at an [SideStop.end] stop.
  final double? bodyLengthMm;

  /// Where [takeoutMm] came from, e.g. `ASME B16.9 · 90° LR · DN100`.
  final String? takeoutNote;

  /// Where [bodyLengthMm] came from, e.g. `ASME B16.5 Cl.150 · WN Y · DN100`.
  final String? bodyNote;

  /// Where an isometric dimension normally stops on this end — the stop the
  /// plan PROPOSES for this side (it never cuts on a proposal alone):
  ///   * axial fittings (elbow, tee): their centreline — [SideStop.centre];
  ///   * a weld-neck flange: its sealing face, i.e. through the whole hub —
  ///     [SideStop.end], so its Y comes off the pipe;
  ///   * a valve and other bodies (reducer, cap, blind, slip-on flange): the
  ///     face the pipe meets — [SideStop.face], nothing comes off;
  ///   * an open end, a weld, a support: [SideStop.face] (nothing fitted).
  final SideStop proposedStop;

  /// False when the scan named something the app cannot identify (unknown
  /// type, or an id that is not in the components list). An unresolved end
  /// never contributes a silent zero to a cut.
  final bool isResolved;

  /// At a tee / olet: whether this run is the straight-through run or the
  /// branch. Null elsewhere or when not known.
  final PortRole? role;

  /// Why [takeoutMm] (axial) or [bodyLengthMm] (a body) is missing, in both
  /// languages — e.g. "olet: height is the manufacturer's". Null when the
  /// value is known or there is nothing to say beyond the generic gap.
  final String? missingPl;
  final String? missingEn;

  /// True when the take-out / body length was typed in by the fitter.
  final bool fromFitter;

  /// The other run sharing the same symmetric butt-weld elbow, if verified.
  final String? pairedElbowRun;
  final bool conflictingMeasurement;

  /// A saved measurement is stale or contradicts another manual reading.
  /// Never substitute the catalog dimension until the fitter decides.
  final bool recheckMeasurement;

  /// A flange proposed as a weld neck only because nothing said otherwise
  /// (no `flangeType`, no WN / SO marking) — see
  /// [ScanIssueCode.flangeAssumedWeldNeck].
  final bool flangeTypeAssumed;

  /// The generic valve body has a geometry fallback, not an identified type.
  final bool valveTypeUnknown;

  /// Socket elbow or tee with an effective centre-to-pipe-end measurement.
  final bool socketWeld;

  const ScanEndpoint({
    this.socketWeld = false,
    this.componentId,
    this.rawType,
    this.label,
    required this.kind,
    this.behaviour,
    this.tool,
    this.takeoutMm,
    this.bodyLengthMm,
    this.takeoutNote,
    this.bodyNote,
    this.proposedStop = SideStop.face,
    this.isResolved = true,
    this.role,
    this.missingPl,
    this.missingEn,
    this.fromFitter = false,
    this.pairedElbowRun,
    this.conflictingMeasurement = false,
    this.recheckMeasurement = false,
    this.flangeTypeAssumed = false,
    this.valveTypeUnknown = false,
  });

  /// An open end of the spool — nothing is fitted here.
  static const ScanEndpoint openEnd = ScanEndpoint(
    kind: ScanEndKind.logical,
    takeoutMm: 0,
    bodyLengthMm: 0,
  );

  bool get isAxial => kind == ScanEndKind.axial;

  /// Whether the component occupies real space along the run. This is what
  /// forces the dimension-reference question — see
  /// [PrefabEngine.needsDimRefPicker].
  bool get isPhysical => behaviour?.hasPhysicalBody ?? false;

  /// A flange whose body is its weld-neck hub (not a slip-on / socket / lap /
  /// threaded one): its sealing face is where the drawing dimensions it.
  bool get isWeldNeckFlange =>
      tool == 'flange' && proposedStop == SideStop.end;

  /// What this end takes off at [stop], or null when that length is not
  /// known (an unresolved end, an axial fitting without a take-out, a body
  /// without a catalogue length).
  double? deductionAt(SideStop stop) {
    if (!isResolved) return null;
    switch (stop) {
      case SideStop.face:
        return 0;
      case SideStop.centre:
        return isAxial ? takeoutMm : 0;
      case SideStop.end:
        return isPhysical ? bodyLengthMm : 0;
    }
  }

  /// Value for `segments.start_value_mm` / `segments.end_value_mm` at the
  /// PROPOSED stop, matching [isoRefCode]. Null when the end is unresolved
  /// or the length for that stop is not known.
  double? get offsetMm => deductionAt(proposedStop);

  /// Reference point code the segment builder writes into `segments.iso_ref`,
  /// as proposed before the fitter confirmed how the dimension was measured:
  /// axial fittings to their axis, an end with nothing fitted (open end,
  /// weld, support) as `OPEN` — the code the builder gives its own open end —
  /// a weld-neck flange through its body (`FACE_FAR`, the builder's default
  /// for a flange) and everything else to the near face. Once the reference
  /// is known the stored code comes from [PlannedSegment.anchorColumns].
  String get isoRefCode => _storedRefCode(this, proposedStop);

  /// Whether nothing is welded here, so no root gap is taken off: the same
  /// end the segment builder calls OPEN_END and stores as kind `logical`.
  bool get isOpenEnd => kind == ScanEndKind.logical;
}

/// How the drawing's dimension meets each end of one scanned run — the stop
/// on the START side and the stop on the END side.
///
/// A [DimRef] names a pair of stops but not which side each belongs to, and
/// has no code at all for "through the body at both ends" (a spool between
/// two weld-neck flanges). The scan plan therefore carries the stops per
/// side and hands them to [PrefabEngine] as `leftStop` / `rightStop`; the
/// DimRef is only a label for the pairs it can name.
class ScanStops {
  final SideStop start;
  final SideStop end;

  const ScanStops(this.start, this.end);

  /// The DimRef naming this pair, or null when none does (end–end).
  DimRef? get dimRef {
    for (final ref in DimRef.values) {
      final (a, b) = _stopPairFor(ref);
      if ((a == start && b == end) || (a == end && b == start)) return ref;
    }
    return null;
  }

  /// Label in the picker's vocabulary (`oś-koniec`, `czoło-czoło`…).
  /// A logical pipe end has zero deduction and may carry a centre stop
  /// internally. Show the real measuring point without changing the engine.
  String label({required bool polish, bool startOpen = false, bool endOpen = false}) {
    String side(SideStop stop) => switch (stop) {
      SideStop.centre => polish ? 'oś' : 'centre',
      SideStop.face => polish ? 'czoło' : 'face',
      SideStop.end => polish ? 'koniec' : 'end',
    };
    if (!startOpen && !endOpen) return '${side(start)}-${side(end)}';
    // "end" in the picker refers to the far end of a fitting.
    final pipe = polish ? 'koniec rury' : 'pipe end';
    final a = startOpen ? pipe : side(start);
    final b = endOpen ? pipe : side(end);
    return '$a – $b';
  }

  @override
  bool operator ==(Object other) =>
      other is ScanStops && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'ScanStops(${start.name}, ${end.name})';
}

/// The pair of stops a [DimRef] describes, in no side order — the same table
/// as PrefabEngine's own.
(SideStop, SideStop) _stopPairFor(DimRef ref) {
  switch (ref) {
    case DimRef.centreToCentre:
      return (SideStop.centre, SideStop.centre);
    case DimRef.centreToFace:
      return (SideStop.centre, SideStop.face);
    case DimRef.faceToFace:
      return (SideStop.face, SideStop.face);
    case DimRef.faceToEnd:
      return (SideStop.face, SideStop.end);
    case DimRef.centreToEnd:
      return (SideStop.centre, SideStop.end);
  }
}

/// Pipe sizes adjacent to a two-port reducer. The order follows the
/// drawing, not an assumed flow direction or the order of nominal sizes.
class ScanReducerMismatch {
  final String id;
  final int? large, small;
  final ({String id, int? dn}) a, b;
  const ScanReducerMismatch(this.id, this.large, this.small, this.a, this.b);

  String get size => 'DN${large ?? "?"} × DN${small ?? "?"}';
  String get pipes => 'DN${a.dn ?? "?"} / DN${b.dn ?? "?"}';
  String message(bool pl) => pl
      ? 'Redukcja $id ($size). Rury $pipes. Sprawdź oba końce na rysunku.'
      : 'Reducer $id ($size). Pipes $pipes. Check both ends on the drawing.';
}

/// Competing sizes on the same uninterrupted run or in the line heading.
class ScanDnConflict {
  final List<int> runs;
  final int? heading;
  final Map<int, List<String>> sources;
  final ScanReducerMismatch? reducer;
  /// Conflicting sizes implied at the same unmarked pipe, by fitting ID.
  final Map<String, int> reducerHints;
  ScanDnConflict(Iterable<int> marks, {this.heading, this.sources = const {}, this.reducer,
      this.reducerHints = const {}})
      : runs = List.unmodifiable(marks);

  List<int> get choices => [
    if (reducerHints.isNotEmpty) ...reducerHints.values.toSet()
    else if (reducer case final r?)
      ...{if (r.large case final dn?) dn, if (r.small case final dn?) dn}
    else ...runs,
    if (heading case final dn?) dn,
  ];
  String get label => choices.map((d) => 'DN$d').join(' / ');
}

/// One length of pipe between two ends, in route order.
class PlannedSegment {
  /// [AiSegment.id] this came from.
  final String sourceId;

  /// 1-based position along the route.
  final int seqNo;

  final ScanEndpoint start;
  final ScanEndpoint end;

  /// The dimension as printed on the drawing, e.g. `1500` or `4'-6"`.
  final String? isoExpr;

  /// [isoExpr] converted to millimetres. Null when it could not be read.
  final double? isoMm;

  /// Where the dimension stops on each side, when it follows from the two
  /// ends alone or the fitter confirmed it. Null means the user has to
  /// confirm it — see [ScanIssueCode.dimensionReferenceUnknown].
  final ScanStops? stops;

  /// Best guess to preselect in the picker, always set: each end's
  /// [ScanEndpoint.proposedStop] (centre–centre when neither end has a body).
  final ScanStops proposedStops;

  /// Cut length in mm from [PrefabEngine]. Null whenever any input was
  /// missing — never a filler number.
  final double? cutMm;

  final AiConfidence confidence;

  /// True when this segment opens a run that is not connected to the
  /// previous one (the drawing had a break, or the scan lost a link).
  final bool startsNewRun;

  /// True when one of this segment's ends is shared with more than one
  /// other segment — a branch, typically a tee header.
  final bool isBranch;

  /// Root gap per weld (mm) of the project this segment will be saved into —
  /// the same `projects.gap_mm` the segment builder subtracts. 0 = none.
  final double gapMm;

  // ── v2 ────────────────────────────────────────────────────────────────

  /// Nominal size of THIS run — read next to it, carried through the route
  /// (a reducer's other side, a reducing tee's branch) or the project's.
  /// Null when it cannot be known without the fitter.
  final int? dn;

  /// Outside diameter / wall of this run, mm — what `segments.diameter_mm`
  /// / `wall_thickness_mm` get. Null when not known.
  final double? diameterMm;
  final double? wallThicknessMm;

  /// Where [dn] came from, for the review screen.
  final String? dnNote;
  /// Contradictory printed sizes remain unresolved until the fitter chooses.
  final ScanDnConflict? dnConflict;
  // The project default is not a valid fallback beyond a reduction.
  final bool missingRunDn;

  /// Spool this run belongs to, as printed.
  final String? spoolId;

  /// Label as the drawing numbers it: `SP-1/2` (spool / position in the
  /// spool) or the plain position when the drawing has no spools.
  final String label;

  /// The drawing segments this run is made of: itself, or the two header
  /// halves of an olet merged into the one pipe that is cut.
  final List<String> partIds;

  /// How [isoMm] was obtained when it was not printed as such — e.g. the
  /// true length of an offset from its projections.
  final String? isoNote;

  /// Where [stops] came from: derived from the two ends, read from the
  /// drawing's dimension line, or confirmed by the fitter.
  final ScanRefSource refSource;

  /// Index of the connected run (0-based) this segment belongs to.
  final int runIndex;

  const PlannedSegment({
    required this.sourceId,
    required this.seqNo,
    required this.start,
    required this.end,
    required this.proposedStops,
    this.isoExpr,
    this.isoMm,
    this.stops,
    this.cutMm,
    this.confidence = AiConfidence.unknown,
    this.startsNewRun = false,
    this.isBranch = false,
    this.gapMm = 0,
    this.dn,
    this.diameterMm,
    this.wallThicknessMm,
    this.dnNote,
    this.dnConflict,
    this.missingRunDn = false,
    this.spoolId,
    String? label,
    List<String>? partIds,
    this.isoNote,
    this.refSource = ScanRefSource.none,
    this.runIndex = 0,
  })  : label = label ?? '$seqNo',
        partIds = partIds ?? const [];

  /// The drawing segment ids behind this run (never empty).
  List<String> get sourceParts => partIds.isEmpty ? [sourceId] : partIds;

  PlannedSegment _copy({
    int? seqNo,
    String? label,
    ScanStops? stops,
    bool clearStops = false,
    double? cutMm,
    bool clearCut = false,
    ScanRefSource? refSource,
    bool? startsNewRun,
  }) =>
      PlannedSegment(
        sourceId: sourceId,
        seqNo: seqNo ?? this.seqNo,
        start: start,
        end: end,
        isoExpr: isoExpr,
        isoMm: isoMm,
        stops: clearStops ? null : (stops ?? this.stops),
        proposedStops: proposedStops,
        cutMm: clearCut ? null : (cutMm ?? this.cutMm),
        confidence: confidence,
        startsNewRun: startsNewRun ?? this.startsNewRun,
        isBranch: isBranch,
        gapMm: gapMm,
        dn: dn,
        diameterMm: diameterMm,
        wallThicknessMm: wallThicknessMm,
        dnNote: dnNote,
        dnConflict: dnConflict,
        missingRunDn: missingRunDn,
        spoolId: spoolId,
        label: label ?? this.label,
        partIds: partIds,
        isoNote: isoNote,
        refSource: refSource ?? this.refSource,
        runIndex: runIndex,
      );

  /// Copy renumbered to [seqNo] with a new [label].
  PlannedSegment renumbered(int seqNo, String label, {bool? startsNewRun}) =>
      _copy(seqNo: seqNo, label: label, startsNewRun: startsNewRun);

  /// Welds on this run — one per end something is welded to, none for an
  /// open end ([PrefabEngine.weldCountForEnds], the builder's rule).
  int get weldCount => PrefabEngine.weldCountForEnds(
        startIsOpenEnd: start.isOpenEnd,
        endIsOpenEnd: end.isOpenEnd,
      );

  /// The confirmed (or derived) reference as a [DimRef], when one names it.
  /// Null both while unconfirmed and for an end–end run — use
  /// [needsDimRefConfirmation] to tell those apart.
  DimRef? get dimRef => stops?.dimRef;

  /// The proposal as a [DimRef], or null when no DimRef names it (end–end).
  DimRef? get proposedDimRef => proposedStops.dimRef;

  /// Copy with the stops the fitter confirmed and the cut that follows from
  /// them. Used by the screen once he answers a
  /// [ScanIssueCode.dimensionReferenceUnknown] gap.
  PlannedSegment withStops(ScanStops confirmed) {
    final cut = cutMmForStops(this, confirmed);
    return _copy(
      stops: confirmed,
      cutMm: cut,
      clearCut: cut == null,
      refSource: ScanRefSource.fitter,
    );
  }

  /// Copy with a reference given as a [DimRef]; which side gets which stop
  /// follows [stopsForDimRef].
  PlannedSegment withDimRef(DimRef ref) => withStops(stopsForDimRef(this, ref));

  /// Whether the user still has to say how the dimension was measured.
  bool get needsDimRefConfirmation => stops == null;

  /// Whether every column `segments` needs is known.
  bool get isComplete =>
      isoMm != null &&
      cutMm != null && cutMm!.isFinite && cutMm! > 0 &&
      start.isResolved &&
      end.isResolved &&
      diameterMm != null &&
      wallThicknessMm != null &&
      _validPipeBore(diameterMm, wallThicknessMm) &&
      anchorColumns != null;

  /// Value for `segments.iso_ref`, in the `START|END` encoding the segment
  /// builder writes: the stops actually used once the reference is known,
  /// the proposal before that.
  String get isoRefCode {
    final cols = anchorColumns;
    if (cols != null) return '${cols.startRef}|${cols.endRef}';
    return '${start.isoRefCode}|${end.isoRefCode}';
  }

  /// What `segments.start_value_mm` / `end_value_mm` / `iso_ref` must hold for
  /// this run, or null while the cut is not known.
  ///
  /// Each side stores the stop [PrefabEngine] actually used for it and the
  /// length that stop took off — the take-out on a centre stop, the body on
  /// an end stop, nothing on a face stop. Written that way the row explains
  /// its own `cut_mm`: the segment builder reopens it with the same stops and
  /// the same numbers and arrives at the same cut. Before this the row always
  /// said `AXIS` / `FACE_NEAR` with the take-out (or 0), so a run measured
  /// through a valve body (face-to-end) was stored as if it stopped at the
  /// valve face, and an untouched "Save changes" gave the body back to the
  /// pipe.
  ({String startRef, double startValueMm, String endRef, double endValueMm})?
      get anchorColumns {
    final confirmed = stops;
    if (confirmed == null || cutMm == null) return null;
    final a = _resolvedAnchors(this, confirmed, isoMm);
    if (a == null) return null;
    return (
      startRef: _storedRefCode(start, a.startStop),
      startValueMm: a.startMm,
      endRef: _storedRefCode(end, a.endStop),
      endValueMm: a.endMm,
    );
  }
}

/// Code for `segments.iso_ref` of one side of a scanned run.
String _storedRefCode(ScanEndpoint e, SideStop stop) {
  // Nothing fitted: whatever the stop, nothing is taken off, and `OPEN` is
  // what the builder calls — and restores as — an end like that.
  if (e.isOpenEnd) return 'OPEN';
  switch (stop) {
    case SideStop.face:
      return 'FACE_NEAR';
    case SideStop.centre:
      if (e.socketWeld && e.isAxial) return socketAxisRef;
      return e.isAxial ? 'AXIS' : 'CENTER';
    case SideStop.end:
      return 'FACE_FAR';
  }
}

/// Keep one physical identity across all saved runs touching the same
/// symbol. A table fallback for a missing subtype or connection is not a
/// positive identification. In particular a generic valve is not a gate valve.
Map<String, List<IsoFitting>> scanFittingsFor(
    AiScanResult scan, Iterable<PlannedSegment> selected) {
  final ids = <String, int>{};
  for (final (i, c) in scan.components.indexed) {
    if (c.id.trim().isNotEmpty) {
      ids[c.id] = ids.containsKey(c.id) ? -1 : i;
    }
  }
  final result = <String, List<IsoFitting>>{};
  final sizes = <String, Set<int>>{};
  for (final pipe in selected) {
    for (final end in [pipe.start, pipe.end]) {
      final id = end.componentId;
      if (id != null && pipe.dn != null) {
        (sizes[id] ??= <int>{}).add(pipe.dn!);
      }
    }
  }
  for (final pipe in selected) {
    for (final (side, end) in [(IsoSide.start, pipe.start), (IsoSide.end, pipe.end)]) {
      final index = ids[end.componentId];
      final tool = end.tool;
      if (index == null || index < 0 || !end.isResolved ||
          end.valveTypeUnknown || end.kind == ScanEndKind.logical ||
          tool == null || !IsoFitting.labels.containsKey(tool)) {
        continue;
      }
      final c = scan.components[index];
      if (scanToolName(c) != tool) continue;
      if (tool == 'elbow90' || tool == 'elbow45') {
        // A cut elbow or an unspecified angle must not be ordered as 90°.
        final angle = c.angleDeg;
        if (angle != null && angle != (tool == 'elbow90' ? 90 : 45)) continue;
        if (angle == null && _normaliseType(c.type) == 'elbow') continue;
      }
      final (large, small) = scanComponentSizes(c, scan.sizeNotation);
      final ports = sizes[c.id] ?? const <int>{};
      final multi = tool == 'reducer' || tool == 'tee' || tool == 'olet';
      final consistent = multi
          ? large == null || small == null || ports.every((dn) => dn == large || dn == small)
          : ports.length <= 1 && (large == null || ports.isEmpty || ports.contains(large));
      final connection = c.endType?.trim().toUpperCase();
      final code = const {'BW', 'SW', 'THD', 'FL'}.contains(connection) ? connection : '?';
      (result[pipe.sourceId] ??= []).add(IsoFitting(
        index: index,
        side: side,
        tool: tool,
        dn: consistent ? large ?? (multi ? null : ports.singleOrNull) : null,
        dnOut: consistent && multi && large != null ? small : null,
        connectionA: code,
        connectionB: code,
      ));
    }
  }
  return result;
}

/// The `segments` row the scan review writes for [seg], or null while [seg]
/// is not complete.
///
/// Pure, so the round trip "scan → saved row → segment builder" can be tested
/// without a screen: the anchors go in as [PlannedSegment.anchorColumns]
/// describe them and the ISO text is one the builder's parser reads back to
/// the same millimetres.
///
/// A run that belongs to a spool is saved with its piece mark ([PlannedSegment.
/// label], `SP-1/2`) in `segments.label` and the spool as printed in
/// `spool_id` — [spoolLabels] maps the spool's id to that printed form (the
/// id itself when missing). A run outside any spool gets neither: its plain
/// position is not a number from the drawing and is already `seq_no`.
Map<String, Object?>? segmentRowFor(
  PlannedSegment seg, {
  required String id,
  required String projectId,
  required double diameterMm,
  required double wallThicknessMm,
  required int nowMs,
  Map<String, String> spoolLabels = const {},
  List<IsoFitting> fittings = const [],
}) {
  final isoMm = seg.isoMm;
  final cutMm = seg.cutMm;
  final cols = seg.anchorColumns;
  if (isoMm == null || cutMm == null || cols == null || !seg.isComplete) {
    return null;
  }
  final spool = seg.spoolId;
  return {
    'id': id,
    'project_id': projectId,
    'seq_no': seg.seqNo,
    if (fittings.isNotEmpty) 'iso_fittings': IsoFitting.encode(fittings),
    // The run's own size (a run past a reducer is not the project's).
    'diameter_mm': seg.diameterMm ?? diameterMm,
    'wall_thickness_mm': seg.wallThicknessMm ?? wallThicknessMm,
    'start_kind': seg.start.kind.code,
    // No component-library row exists for a scanned fitting — its take-off
    // is in start_value_mm / end_value_mm and the point it was measured to
    // in iso_ref (see PlannedSegment.anchorColumns).
    'start_library_id': null,
    'start_value_mm': cols.startValueMm,
    'end_kind': seg.end.kind.code,
    'end_library_id': null,
    'end_value_mm': cols.endValueMm,
    'iso_ref': '${cols.startRef}|${cols.endRef}',
    'iso_expr': _storedIsoExpr(seg.isoExpr, isoMm),
    'iso_mm': isoMm,
    'cut_mm': cutMm,
    'created_at': nowMs,
    'updated_at': nowMs,
    'label': spool == null ? null : seg.label,
    'spool_id': spool == null ? null : (spoolLabels[spool] ?? spool),
  };
}

/// ISO text for `segments.iso_expr`: the dimension as printed when the
/// builder's parser reads it back to [isoMm], otherwise [isoMm] itself.
///
/// The builder puts this text in its ISO field on "edit" and recomputes from
/// it. A drawing's `4'-6"` it cannot parse would leave the edit with no CUT
/// and a dead save button, and the old whole-millimetre fallback turned a
/// 1371.6 dimension into 1372 on the first re-save.
String _storedIsoExpr(String? raw, double isoMm) {
  final t = raw?.trim();
  if (t != null && t.isNotEmpty) {
    try {
      if ((parseIsoExpression(t) - isoMm).abs() < 0.0005) return t;
    } on FormatException {
      // Falls through to the number itself.
    }
  }
  var text = isoMm.toStringAsFixed(3);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  return text;
}

/// The complete plan: header, segments, and everything still open.
class ScanPlan {
  final ScanProjectDraft project;

  /// Pipe segments in route order. Auxiliary lines are not here.
  final List<PlannedSegment> segments;

  /// Blocking — the plan must not be written until these are answered.
  final List<ScanIssue> gaps;

  /// Non-blocking — worth showing, safe to save around.
  final List<ScanIssue> warnings;

  /// How many drawing helper lines were dropped.
  final int auxiliarySegmentCount;

  /// How many disconnected runs the segments fall into. 1 is a clean spool.
  final int runCount;

  /// The resolved ports of each fitting, independent of route order.
  final Map<String, String> fittingSizes;

  /// Runs in the same connected constant-DN section share a local choice.
  final Map<String, int> sizeZones;

  /// Reducers whose two dimensions refer to a single face on the drawing.
  final Set<String> sharedReducerFaces;

  /// Numeric context only, never raw drawing text from the saved edit.
  static ({int? dn, double? od, double? wall})? measuredPipe(
      String? record, String segmentId) {
    if (record == null) return null;
    try {
      if (jsonDecode(record) case [_, _, _, Map ports]) {
        if (ports[segmentId] case [int? dn, num? od, num? wall, _]) {
          return (
            dn: dn,
            od: od != null && od.isFinite ? od.toDouble() : null,
            wall: wall != null && wall.isFinite ? wall.toDouble() : null,
          );
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  const ScanPlan({
    this.fittingSizes = const {},
    this.sizeZones = const {},
    this.sharedReducerFaces = const {},
    required this.project,
    required this.segments,
    required this.gaps,
    required this.warnings,
    required this.auxiliarySegmentCount,
    required this.runCount,
  });

  /// True when nothing is blocking a save.
  bool get canSave => gaps.isEmpty && segments.isNotEmpty;

  /// Gaps attached to one segment.
  List<ScanIssue> gapsFor(String segmentId) =>
      gaps.where((g) => g.segmentId == segmentId).toList(growable: false);

  /// Warnings attached to one segment.
  List<ScanIssue> warningsFor(String segmentId) =>
      warnings.where((w) => w.segmentId == segmentId).toList(growable: false);

  /// Whether any issue of [code] was raised, in either list.
  bool has(ScanIssueCode code) =>
      gaps.any((g) => g.code == code) || warnings.any((w) => w.code == code);
}

// ─────────────────────────────────────────────────────────────────────────
// Entry point
// ─────────────────────────────────────────────────────────────────────────

/// What the fitter answered on the review screen that the planner itself
/// has to take into account (everything else — the dimension reference —
/// is applied on top of the plan with [PlannedSegment.withStops]).
class ScanFitterInput {
  /// Nominal size of a run, by segment id (a merged olet header by its
  /// merged id `a+b`). Feeds the size propagation like a printed size.
  final Map<String, int> segmentDn;

  /// Only a spool printed on one of the source spans can be selected.
  final Map<String, String> segmentSpool;

  /// Wall of a run, mm, by segment id.
  final Map<String, double> segmentWallMm;

  /// Take-out (axial end) or body length (bodied end) typed in for one end
  /// of one run, mm, keyed by [takeoutKey].
  final Map<String, double> takeoutMm;

  /// Saved measurements are scoped to the connected pipes. Callers providing
  /// fresh values for a single calculation need no previous size record.
  final Map<String, String>? measuredSizes;

  const ScanFitterInput({
    this.measuredSizes,
    this.segmentDn = const {},
    this.segmentSpool = const {},
    this.segmentWallMm = const {},
    this.takeoutMm = const {},
  });

  static String takeoutKey(String componentId, String segmentId) =>
      '$componentId@$segmentId';
}

/// Builds a saveable plan out of a finished AI scan.
///
/// [diameterMm] and [wallThicknessMm] are what the fitter already set up (a
/// project he is scanning into). They always win over anything read off the
/// drawing, because he is standing in front of the pipe and the drawing may
/// be a revision behind. [fitter] carries his answers from the review
/// screen that change the plan itself (a run's size, a typed take-out).
///
/// The route is a graph (see `scan_graph.dart`): tees and olets branch it,
/// bolted joints keep it continuous, every run gets its own size — read,
/// carried through reducers and reducing tees, or the project's — and every
/// take-out is looked up for THAT size and THAT end (a tee's run or its
/// branch).
ScanPlan planFromScan(
  AiScanResult scan, {
  double? diameterMm,
  double? wallThicknessMm,
  double? gapMm,
  ScanFitterInput fitter = const ScanFitterInput(),
}) {
  // The project's root gap per weld, exactly as the segment builder takes it
  // off. A nonsense value (negative, NaN) is not a reason to LENGTHEN a pipe.
  final selectedGap = gapMm ?? scan.localGapMm;
  final gap = (selectedGap.isFinite && selectedGap > 0) ? selectedGap : 0.0;
  final gaps = <ScanIssue>[];
  final warnings = <ScanIssue>[];

  final printConflicts = scan.printConflicts;
  final pipes = _PipeTable(scan);
  final draft = _inferProject(
    scan, pipes,
    callerDiameterMm: diameterMm,
    callerWallThicknessMm: wallThicknessMm,
  );

  // Edits, tee branches and weld links target IDs, not list positions.
  // Never guess which of two identically keyed records a link belongs to.
  bool duplicates(Iterable<String> ids) {
    final seen = <String>{};
    return ids.any((id) => id.isNotEmpty && !seen.add(id));
  }
  final duplicateRun = duplicates(scan.segments.map((seg) => seg.id));
  final duplicateFitting = duplicates(scan.components.map((part) => part.id));
  if (scan.isError || duplicateRun || duplicateFitting) {
    gaps.add(!scan.isError
        ? ScanIssue(
            code: ScanIssueCode.ambiguousScanIds,
            blocking: true,
            pl: duplicateRun
                ? 'Numer odcinka powtarza się w odczycie. Zeskanuj ponownie jeden arkusz, aby rozróżnić odcinki.'
                : 'Numer elementu powtarza się w odczycie. Zeskanuj ponownie jeden arkusz, aby sprawdzić połączenia.',
            en: duplicateRun
                ? 'The scan repeats a segment ID. Rescan one sheet to distinguish the segments.'
                : 'The scan repeats a component ID. Rescan one sheet to verify the connections.',
          )
        : const ScanIssue(
            code: ScanIssueCode.scanFailed,
            blocking: true,
            pl: 'Skan nie powiódł się — powtórz zdjęcie rysunku.',
            en: 'The scan failed — retake the photo of the drawing.',
          ));
    return ScanPlan(
      project: draft,
      segments: const [],
      gaps: gaps,
      warnings: warnings,
      auxiliarySegmentCount: 0,
      runCount: 0,
    );
  }

  // ── Header gaps ──────────────────────────────────────────────────────
  if (draft.diameterMm == null) {
    gaps.add(const ScanIssue(
      code: ScanIssueCode.missingDiameter,
      blocking: true,
      pl: 'Podaj średnicę rury — nie dało się jej odczytać z rysunku.',
      en: 'Enter the pipe diameter — it could not be read from the drawing.',
    ));
  }
  if (draft.wallThicknessMm == null) {
    gaps.add(const ScanIssue(
      code: ScanIssueCode.missingWallThickness,
      blocking: true,
      pl: 'Podaj grubość ścianki — brak czytelnego schedule na rysunku.',
      en: 'Enter the wall thickness — no readable schedule on the drawing.',
    ));
  }
  if (!_validPipeBore(draft.diameterMm, draft.wallThicknessMm)) {
    gaps.add(const ScanIssue(
      code: ScanIssueCode.missingWallThickness,
      blocking: true,
      pl: 'Sprawdź OD i ściankę projektu. Grubość musi być mniejsza niż połowa średnicy.',
      en: 'Check the project OD and wall. The wall must be less than half the diameter.',
    ));
  }
  if (draft.materialGroup == null) {
    gaps.add(const ScanIssue(
      code: ScanIssueCode.missingMaterialGroup,
      blocking: true,
      pl: 'Wskaż grupę materiału (SS / CS) — nie wynika jednoznacznie '
          'z tabelki rysunku.',
      en: 'Pick the material group (SS / CS) — the title block does not say '
          'it unambiguously.',
    ));
  }

  // ── Segments ─────────────────────────────────────────────────────────
  //
  // Auxiliary lines are dimension helpers, north arrows, match lines. They
  // are drawn like a pipe run and must not become one.
  final auxiliary = scan.segments.where((s) => s.auxiliary).toList();
  final rawPipe = scan.segments.where((s) => !s.auxiliary).toList();

  if (auxiliary.isNotEmpty) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.auxiliarySegmentsSkipped,
      blocking: false,
      pl: 'Pominięto ${auxiliary.length} linii pomocniczych rysunku '
          '(to nie są odcinki rury).',
      en: 'Skipped ${auxiliary.length} auxiliary drawing lines '
          '(they are not pipe runs).',
    ));
  }

  if (rawPipe.isEmpty) {
    gaps.add(const ScanIssue(
      code: ScanIssueCode.noUsableSegments,
      blocking: true,
      pl: 'Rysunek nie dał ani jednego odcinka rury — dodaj segmenty ręcznie '
          'albo powtórz skan.',
      en: 'The drawing yielded no pipe runs — add segments by hand or rescan.',
    ));
    return ScanPlan(
      project: draft,
      segments: const [],
      gaps: gaps,
      warnings: warnings,
      auxiliarySegmentCount: auxiliary.length,
      runCount: 0,
    );
  }

  // Every run needs an id to be addressed by (a correction, a fitter
  // answer, a gap). An unnamed one gets its position in the drawing's list.
  final usedIds = rawPipe.map((s) => s.id).where((id) => id.isNotEmpty).toSet();
  var pipeSegments = <AiSegment>[];
  for (var i = 0; i < rawPipe.length; i++) {
    final s = rawPipe[i];
    if (s.id.isNotEmpty) {
      pipeSegments.add(s);
      continue;
    }
    var n = i + 1;
    while (usedIds.contains('seg$n')) {
      n++;
    }
    usedIds.add('seg$n');
    pipeSegments.add(s.copyWith(id: 'seg$n'));
  }

  final components = <String, AiComponent>{};
  for (final c in scan.components) {
    if (c.id.isEmpty) continue;
    components.putIfAbsent(c.id, () => c);
  }

  // ── Graph ────────────────────────────────────────────────────────────
  final sourcePipes = pipeSegments;
  final originals = {for (final part in sourcePipes) part.id: part};
  final merge = mergeOletHeaders(pipeSegments, components);
  pipeSegments = merge.segments;
  final assembly = assemblyLinks(components.values,
      pipes: [
        ...sourcePipes,
        ...pipeSegments,
        // A detached end can leave a stale connectedTo entry in both
        // fittings. It must not reappear as a bolted joint across the tee.
        if (scan.originalSegments case final original?)
          for (final s in original)
            if (!s.auxiliary) s,
      ]);

  final incidentSegs = <String, List<AiSegment>>{};
  for (final s in pipeSegments) {
    for (final id in {s.fromId, s.toId}) {
      if (id == null || id.isEmpty) continue;
      (incidentSegs[id] ??= <AiSegment>[]).add(s);
    }
  }
  final roles = <String, Map<String, PortRole>>{};
  for (final e in incidentSegs.entries) {
    final c = components[e.key];
    if (!isTeeComponent(c) && !isOletComponent(c)) continue;
    if (isOletComponent(c) && e.value.length == 1) {
      roles[e.key] = {e.value.single.id: PortRole.branch};
      continue;
    }
    final r = portRoles(c!, e.value, parts: merge.parts);
    if (r != null) roles[e.key] = r;
  }

  final route = orderRouteGraph(pipeSegments, assembly: assembly, roles: roles);

  // The cut graph has no joint in the middle of a continuous header. Use
  // the original drawing for connectivity only, never for end deductions,
  // dimensions, cut ordering or size propagation across an outlet.
  final network = merge.parts.isNotEmpty && originals.length == sourcePipes.length
      ? orderRouteGraph(sourcePipes, assembly: assembly)
      : route;
  final sourceRuns = <String, int>{
    if (!identical(network, route))
      for (final entry in network.runOf.entries)
        sourcePipes[entry.key].id: entry.value,
  };
  int runOf(int index) {
    final id = pipeSegments[index].id;
    // All parts of a merge met at the same fitting or chain of fittings.
    return sourceRuns[merge.parts[id]?.first ?? id] ?? route.runOf[index]!;
  }

  // Segment ids whose cut is blocked by the shape of the graph, with why.
  final graphBlocks = <String, ScanIssue>{};
  for (final node in route.branchNodes) {
    final c = components[node];
    final tag = c?.label?.trim();
    final what = isTeeComponent(c) &&
            (tag == null || tag.isEmpty || tag.toLowerCase() == 'tee' || tag == 'T')
        ? node
        : c?.label ?? c?.type ?? node;
    if (isTeeComponent(c) || isOletComponent(c)) {
      final legs = incidentSegs[node] ?? const <AiSegment>[];
      if (c != null && conflictingTee(c, legs, roles[node])) {
        for (final s in legs) {
          graphBlocks[s.id] = ScanIssue(
            code: ScanIssueCode.branchAmbiguous, blocking: true,
            segmentId: s.id, componentId: node,
            pl: 'Trójnik $what — sprawdź kierunki w 3D. Dwie rury muszą tworzyć przelot, a trzecia odejście pod kątem 90°.',
            en: 'Tee $what — check directions in 3D. Two legs must run straight through with a 90° branch.',
          );
        }
        continue;
      }
      warnings.add(ScanIssue(
        code: ScanIssueCode.branchInRoute,
        blocking: false,
        componentId: node,
        pl: roles.containsKey(node)
            ? 'Rozgałęzienie na "$what" — przelot i odgałęzienie rozpoznane.'
            : 'Rozgałęzienie na "$what" — sprawdź, którą odnogą biegnie trasa.',
        en: roles.containsKey(node)
            ? 'Branch at "$what" — run and branch identified.'
            : 'Branch at "$what" — check which leg the route follows.',
      ));
    } else {
      for (final s in incidentSegs[node] ?? const <AiSegment>[]) {
        graphBlocks.putIfAbsent(
            s.id,
            () => ScanIssue(
                  code: ScanIssueCode.branchAmbiguous,
                  blocking: true,
                  segmentId: s.id,
                  componentId: node,
                  pl: '"$what" łączy ${incidentSegs[node]!.length} odcinki, '
                      'a to nie trójnik — sprawdź na rysunku, co tam jest.',
                  en: '"$what" joins ${incidentSegs[node]!.length} runs and '
                      'is not a tee — check the drawing.',
                ));
      }
    }
  }
  merge.ambiguous.forEach((olet, ids) {
    final c = components[olet];
    final what = c?.label ?? c?.type ?? olet;
    for (final id in ids) {
      graphBlocks.putIfAbsent(
          id,
          () => ScanIssue(
                code: ScanIssueCode.branchAmbiguous,
                blocking: true,
                segmentId: id,
                componentId: olet,
                pl: 'Olet "$what": nie wiadomo, który odcinek to rura główna, '
                    'a który odgałęzienie — rura główna nie jest cięta na '
                    'olecie. Sprawdź rysunek.',
                en: 'Olet "$what": the header cannot be told from the branch '
                    '— the header is not cut at an olet. Check the drawing.',
              ));
    }
  });
  if (network.runCount > 1) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.routeNotContinuous,
      blocking: false,
      pl: 'Oddzielne ciągi rur (${network.runCount}). '
          'Sprawdź połączenia i kolejność odcinków na rysunku.',
      en: 'Found ${network.runCount} separate pipe runs. '
          'Check connections and segment order on the drawing.',
    ));
  }

  // ── Sizes ────────────────────────────────────────────────────────────
  final sizes = _resolveSizes(
    headingDn: pipes.headingDn,
    mergedSizes: {
      for (final entry in merge.parts.entries)
        entry.key: {
          for (final id in entry.value)
            if (_printedDn(originals[id]!, scan.sizeNotation) case final dn?) dn,
        },
    },
    segments: pipeSegments,
    components: components,
    incident: route.incident,
    roles: roles,
    assembly: assembly,
    notation: scan.sizeNotation,
    draft: draft,
    callerGiven: diameterMm != null && diameterMm > 0,
    fitter: fitter,
    warnings: warnings,
  );
  // A continuous pipe can span several takeoffs. Use every original
  // schedule, even if a different one was retained for the merged graph.
  final schedules = {
    for (final seg in pipeSegments)
      seg.id: <String?>{
        for (final id in merge.parts[seg.id] ?? [seg.id])
          if (_clean(originals[id]!.schedule) != null)
            _normaliseSchedule(originals[id]!.schedule),
      },
  };
  final dimensions = [
    for (final seg in pipeSegments)
      _sizeColumns(
        schedules: schedules[seg.id]!,
        pipes: pipes,
        seg: seg,
        dn: sizes.dn[seg.id],
        singleZone: sizes.singleZone,
        draft: draft,
        fitter: fitter,
      ),
  ];
  // A reducer or tee can change even when THIS pipe keeps its own DN.
  // Compare every port by source id, not by the order of the drawing.
  final fittingSizes = <String, String>{};
  final pairedElbows = <String, (String, String)>{};
  for (final entry in route.incident.entries) {
    final node = entry.key;
    final sorted = [...entry.value]
      ..sort((a, b) => pipeSegments[a].id.compareTo(pipeSegments[b].id));
    final ports = <String, List<Object?>>{};
    for (final i in sorted) {
      final id = pipeSegments[i].id;
      final geo = dimensions[i];
      ports[id] = [
        sizes.dn[id],
        if (geo.od?.isFinite == true) geo.od else null,
        if (geo.wall?.isFinite == true) geo.wall else null,
        roles[node]?[id]?.name,
      ];
    }
    final component = components[node];
    fittingSizes[node] = jsonEncode([node, component?.type,
        component?.valveType, ports]);

    // A standard, equal-size BW elbow has one centre-to-end dimension.
    // Scope it to the two verified runs of this exact fitting. Never share
    // across a branch, a size change, an assembly or a custom bend.
    if (component == null || ports.length != 2 || sorted.length != 2 ||
        assembly[node]?.isNotEmpty == true ||
        component.endType?.trim().toUpperCase() != 'BW' ||
        !const ['elbow90', 'elbow45'].contains(component.type) ||
        (component.angleDeg != null &&
            (component.angleDeg! - (component.type == 'elbow90' ? 90 : 45)).abs() > kAngleToleranceDeg) ||
        RegExp(r'asym|asymetr|unequal|reduc|special|custom|miter|mitre|segment|niesym|nierówn|redu[kc]', caseSensitive: false)
            .hasMatch(component.label ?? '')) {
      continue;
    }
    final first = pipeSegments[sorted.first], last = pipeSegments[sorted.last];
    if (first.fromId == first.toId || last.fromId == last.toId ||
        graphBlocks.containsKey(first.id) || graphBlocks.containsKey(last.id) ||
        sizes.conflicts.containsKey(first.id) || sizes.conflicts.containsKey(last.id)) {
      continue;
    }
    final dn = sizes.dn[first.id];
    final (large, small) = scanComponentSizes(component, scan.sizeNotation);
    final a = dimensions[sorted.first], b = dimensions[sorted.last];
    if (dn == null || dn <= 0 || dn != sizes.dn[last.id] ||
        (large != null && large != dn) || (small != null && small != dn) ||
        (_clean(component.sizeSmall) != null && small == null) ||
        a.od != b.od || a.wall != b.wall || !_validPipeBore(a.od, a.wall)) {
      continue;
    }
    pairedElbows[node] = (first.id, last.id);
  }
  for (final node in sizes.ambiguousTees) {
    final c = components[node];
    final what = c?.label ?? c?.type ?? node;
    for (final s in incidentSegs[node] ?? const <AiSegment>[]) {
      graphBlocks.putIfAbsent(
          s.id,
          () => ScanIssue(
                code: ScanIssueCode.branchAmbiguous,
                blocking: true,
                segmentId: s.id,
                componentId: node,
                pl: 'Trójnik redukcyjny "$what": nie wiadomo, która odnoga '
                    'to odgałęzienie (take-out C przelotu ≠ M odgałęzienia). '
                    'Podaj średnicę odcinka albo sprawdź rysunek.',
                en: 'Reducing tee "$what": the branch leg is not known (run '
                    'C ≠ branch M). Set the run size or check the drawing.',
              ));
    }
  }

  final spoolIndex = ScanSpoolIndex(scan.spools);
  final planned = <PlannedSegment>[];
  final assumedLongRadius = <String>{};
  final reducersSeen = <String>{};
  final flangesAssumedWn = <String>{};
  var socketWeldSeen = false;

  for (var position = 0; position < route.order.length; position++) {
    final index = route.order[position];
    final seg = pipeSegments[index];
    final segmentId = seg.id;
    final dn = sizes.dn[segmentId];

    _EndCtx ctxFor(String? node) {
      if (node == null || node.isEmpty) return _EndCtx(dn: dn);
      final tee = sizes.tee[node];
      final key = ScanFitterInput.takeoutKey(node, segmentId);
      final pair = pairedElbows[node];
      final peer = pair == null ? null : pair.$1 == segmentId ? pair.$2 : pair.$1;
      final otherKey = peer == null ? null : ScanFitterInput.takeoutKey(node, peer);
      final own = fitter.takeoutMm[key];
      final other = otherKey == null ? null : fitter.takeoutMm[otherKey];
      final mm = own ?? other;
      final measured = fitter.measuredSizes;
      final conflict = own != null && other != null && own != other;
      bool stale(String? k) => k != null && fitter.takeoutMm.containsKey(k) &&
          measured != null && measured[k] != fittingSizes[node];
      return _EndCtx(
        pairedElbowRun: peer,
        conflictingMeasurement: conflict,
        recheckMeasurement: conflict || stale(key) || stale(otherKey) ||
            (mm != null && (!mm.isFinite || mm <= 0)),
        dn: dn,
        role: roles[node]?[segmentId],
        runDn: tee?.run ?? sizes.reducerLarge[node],
        branchDn: tee?.branch,
        fitterMm: mm,
      );
    }

    final start = _endpoint(
      seg.fromId,
      scan: scan,
      components: components,
      ctx: ctxFor(seg.fromId),
      pipeClass: scan.titleBlock.pipeClass,
      segmentId: segmentId,
      warnings: warnings,
      assumedLongRadius: assumedLongRadius,
      reducersSeen: reducersSeen,
    );
    final end = _endpoint(
      seg.toId,
      scan: scan,
      components: components,
      ctx: ctxFor(seg.toId),
      pipeClass: scan.titleBlock.pipeClass,
      segmentId: segmentId,
      warnings: warnings,
      assumedLongRadius: assumedLongRadius,
      reducersSeen: reducersSeen,
    );
    if (start.socketWeld || end.socketWeld) {
      socketWeldSeen = true;
    }

    // ── Dimension ────────────────────────────────────────────────────
    final sourceIds = merge.parts[segmentId];
    final sources = sourceIds == null ? [seg] : [
      for (final id in sourceIds) originals[id]!,
    ];
    final spoolIds = {
      for (final part in sources) ...spoolIndex.options(part.spoolId),
    };
    if (spoolIds.isEmpty) {
      spoolIds.addAll(spoolIndex.options(_spoolOf(seg, components)));
    }
    String? spoolId = spoolIds.singleOrNull;
    if (spoolIds.length > 1) {
      final choice = fitter.segmentSpool[segmentId];
      spoolId = spoolIds.contains(choice) ? choice : null;
      if (spoolId == null) {
        gaps.add(ScanIssue(
          code: ScanIssueCode.spoolConflict, blocking: true, segmentId: segmentId,
          pl: 'Niejednoznaczny spool rury. Porównaj oznaczenia z rysunkiem.',
          en: 'Ambiguous pipe spool. Check the marks on the drawing.',
        ));
      }
    }
    final lengths = <double>[];
    final formulas = <String>[];
    if (sourceIds != null) {
      final conflict = _headerDirectionConflict(sources);
      if (conflict != null) {
        final (a, b) = conflict;
        gaps.add(ScanIssue(
          code: ScanIssueCode.headerDirectionConflict,
          blocking: true,
          segmentId: segmentId,
          pl: '$a i $b · Rzuty nie tworzą prostej rury. Sprawdź przebieg na rysunku przed ponownym skanem.',
          en: '$a and $b · Projections do not form a straight pipe. Check the route on the drawing before rescanning.',
        ));
      }
    }
    for (final source in sources) {
      final prefix = sourceIds == null ? '' : '${source.id} · ';
      final mm = scanDimensionMm(source);
      if (source.partialProjections.isNotEmpty && !source.userConfirmed) {
        final missing = source.partialProjections.entries
            .where((e) => e.value == null).map((e) => e.key).join(', ');
        gaps.add(ScanIssue(
          code: ScanIssueCode.offsetDimensionMismatch,
          blocking: true,
          segmentId: segmentId,
          pl: '${prefix}Brakuje rzutu $missing. Uzupełnij rzuty lub potwierdź wymiar wzdłuż rury.',
          en: '${prefix}Missing $missing projection. Complete the offset or verify the travel along the pipe.',
        ));
      }
      if (source.projections.isNotEmpty) {
        final formula = scanProjectionFormula(source);
        if (formula != null && scanUsesProjection(source)) {
          formulas.add('$prefix$formula');
          warnings.add(ScanIssue(
            code: ScanIssueCode.dimensionFromProjections, blocking: false, segmentId: segmentId,
            pl: '${prefix}Długość offsetu z rzutów: $formula mm.',
            en: '${prefix}Offset length from its projections: $formula mm.',
          ));
        } else if (mm != null && scanProjectionMismatch(source)) {
          final incomplete = scanIncompleteLeg(source);
          final issue = ScanIssue(
            code: ScanIssueCode.offsetDimensionMismatch,
            blocking: !source.userConfirmed ||
                incomplete ||
                (formula != null && !scanTravelAligned(source)),
            segmentId: segmentId, dimensionLabel: source.rawDimension,
            pl: incomplete
                ? '${prefix}Jeden rzut nie wyznacza skosu. Sprawdź długość wzdłuż rury i jej kierunek w 3D.'
                : formula == null
                ? '${prefix}Niepełne lub sprzeczne rzuty. Sprawdź długość na rysunku.'
                : '${prefix}Wymiar ${_mmText(mm)} mm nie zgadza się z rzutami ($formula mm). Sprawdź wymiar ISO.',
            en: incomplete
                ? '${prefix}One projection cannot define an offset. Check the travel and direction in 3D.'
                : formula == null
                ? '${prefix}Invalid projections. Check the length on the drawing.'
                : '${prefix}The length ${_mmText(mm)} mm disagrees with the projections ($formula mm). Check the ISO dimension.',
          );
          (issue.blocking ? gaps : warnings).add(issue);
        }
      }
      if (mm == null) continue;
      lengths.add(mm);
      if (!source.userConfirmed && printConflicts.contains(source.id)) {
        final shared = scan.sharedPrints.contains(source.id);
        gaps.add(ScanIssue(
          code: ScanIssueCode.printConflict,
          blocking: true,
          segmentId: segmentId,
          dimensionLabel: source.rawDimension,
          pl: scan.isAnglePrint(source.id)
              ? '${prefix}Możliwy kąt (°). Sprawdź długość z rzutów i wpisz wymiar.'
              : shared
              ? '${prefix}Jedna linia dla kilku odcinków. Stuknij ISO ${_mmText(mm)}, sprawdź oba końce i wpisz wymiar.'
              : '${prefix}Różne odczyty w tym miejscu. Stuknij ISO ${_mmText(mm)}, sprawdź oba końce i potwierdź wymiar.',
          en: scan.isAnglePrint(source.id)
              ? '${prefix}Possible angle (°). Check the projections and enter the length.'
              : shared
              ? '${prefix}Several runs share one dimension line. Tap ISO ${_mmText(mm)}, check both ends and enter the dimension.'
              : '${prefix}Conflicting readings here. Tap ISO ${_mmText(mm)}, check both ends and confirm the dimension.',
        ));
      }
      if (!scanDimensionMismatch(source)) continue;
      final printed = source.rawDimension!.trim();
      final fromText = _mmFromDrawingText(printed)!;
      gaps.add(ScanIssue(
        code: ScanIssueCode.dimensionTextMismatch,
        blocking: true,
        segmentId: segmentId,
        dimensionLabel: printed,
        pl: '${prefix}Wymiar „$printed” z rysunku to ${_mmText(fromText)} mm, '
            'a odczyt podał ${_mmText(mm)} mm — sprawdź na '
            'rysunku i wpisz właściwy (stuknij wymiar ISO odcinka).',
        en: '${prefix}The drawing says “$printed” = ${_mmText(fromText)} mm, '
            'but the reading gave ${_mmText(mm)} mm — check the '
            'drawing and enter the right one (tap the segment\'s ISO '
            'dimension).',
      ));
    }
    final sum = lengths.fold<double>(0, (v, mm) => v + mm);
    final isoMm = lengths.length == sources.length && sum.isFinite ? sum : null;
    final rawDimension = sourceIds == null ? seg.rawDimension?.trim() :
        isoMm == null ? null : lengths.map(isoLengthExpression).join('+');
    final isoExpr = sourceIds == null && formulas.isNotEmpty ? null : rawDimension;
    final isoNote = formulas.isEmpty ? null : formulas.join(' mm • ');

    final dimensionLabel = (rawDimension != null && rawDimension.isNotEmpty)
        ? rawDimension
        : (isoMm != null ? '${_mmText(isoMm)} mm' : null);

    if (isoMm == null) {
      final angle = sources.any((s) => !s.userConfirmed &&
          scan.isAnglePrint(s.id) && scanDimensionMm(s) == null);
      gaps.add(ScanIssue(
        code: ScanIssueCode.missingDimension,
        blocking: true,
        segmentId: segmentId,
        dimensionLabel: rawDimension,
        pl: angle
            ? 'Odcinek $segmentId · możliwy kąt (°). Wpisz długość z rysunku.'
            : rawDimension == null
            ? 'Segment $segmentId nie ma wymiaru — wpisz go z rysunku.'
            : 'Nie udało się odczytać wymiaru "$rawDimension" '
                '(segment $segmentId) — wpisz go ręcznie.',
        en: angle
            ? 'Run $segmentId · possible angle (°). Enter the length from the drawing.'
            : rawDimension == null
            ? 'Segment $segmentId has no dimension — type it in from the '
                'drawing.'
            : 'Could not read the dimension "$rawDimension" '
                '(segment $segmentId) — type it in by hand.',
      ));
    }

    // ── Confidence ───────────────────────────────────────────────────
    // The fitter has to see what the model was unsure about, by the number
    // as printed, so the screen can highlight exactly that dimension.
    //
    // Since 2026-09-25 (spec §9, rule 6: an uncertain value never becomes a
    // cut length silently) a shaky number that WAS read blocks the save
    // until the fitter confirms it — re-entering it on the review screen
    // marks it as his own reading. The cut is still computed and shown, so
    // he sees what he is confirming. A dimension that was not read at all is
    // already blocked by [ScanIssueCode.missingDimension]; the doubt about it
    // stays a warning so it is not reported twice.
    if (!seg.userConfirmed &&
        (seg.confidence == AiConfidence.low ||
            seg.confidence == AiConfidence.unknown)) {
      final local = scan.envelope?['localIso'] == true && isoMm != null;
      final issue = ScanIssue(
        code: ScanIssueCode.lowConfidence,
        blocking: isoMm != null,
        segmentId: segmentId,
        dimensionLabel: dimensionLabel,
        pl: local
            ? 'Dotknij wymiaru ISO. Sprawdź oba końce odcinka na rysunku i potwierdź długość.'
            : isoMm != null
            ? 'Niepewny odczyt wymiaru ${dimensionLabel ?? ""} — sprawdź go '
                'na rysunku i potwierdź (stuknij wymiar ISO odcinka).'
            : 'Niepewny odczyt wymiaru ${dimensionLabel ?? "(brak)"} — '
                'sprawdź na rysunku.',
        en: local
            ? 'Tap the ISO dimension. Check both ends of the pipe on the drawing and confirm the length.'
            : isoMm != null
            ? 'Low-confidence reading of ${dimensionLabel ?? ""} — check it '
                'against the drawing and confirm it (tap the segment\'s ISO '
                'dimension).'
            : 'Low-confidence reading of ${dimensionLabel ?? "(none)"} — '
                'check it against the drawing.',
      );
      (issue.blocking ? gaps : warnings).add(issue);
    } else if (!seg.userConfirmed &&
        seg.confidence == AiConfidence.medium &&
        isoMm != null) {
      // "Slightly illegible": not a block, but never unmarked either — the
      // review highlights it for a glance at the drawing.
      warnings.add(ScanIssue(
        code: ScanIssueCode.mediumConfidence,
        blocking: false,
        segmentId: segmentId,
        dimensionLabel: dimensionLabel,
        pl: 'Średnio pewny odczyt wymiaru ${dimensionLabel ?? ""} — rzuć '
            'okiem na rysunek.',
        en: 'Medium-confidence reading of ${dimensionLabel ?? ""} — glance '
            'at the drawing.',
      ));
    }

    // ── Size of this run ─────────────────────────────────────────────
    final geo = dimensions[index];
    final dnConflict = sizes.conflicts[segmentId];
    if (dnConflict != null) {
      final heading = dnConflict.heading;
      final run = dnConflict.runs.singleOrNull;
      final marks = dnConflict.label;
      gaps.add(ScanIssue(
        code: ScanIssueCode.diameterConflict,
        blocking: true,
        segmentId: segmentId,
        componentId: dnConflict.reducer?.id,
        pl: dnConflict.reducer?.message(true) ?? (heading == null
            ? 'Różne średnice ($marks). Jeśli na rysunku jest redukcja, popraw typ elementu na końcu odcinka. W przeciwnym razie wybierz wspólne DN.'
            : 'Numer linii: DN$heading. Odcinek: DN$run. Sprawdź rysunek i wybierz DN rury.'),
        en: dnConflict.reducer?.message(false) ?? (heading == null
            ? 'Different sizes ($marks). If the drawing shows a reducer, edit the fitting at the pipe end. Otherwise select the shared DN.'
            : 'Line number: DN$heading. Run: DN$run. Check the drawing and select the pipe size.'),
      ));
    } else if (!sizes.singleZone && dn == null) {
      gaps.add(ScanIssue(
        code: ScanIssueCode.missingSegmentDiameter,
        blocking: true,
        segmentId: segmentId,
        pl: 'Brakuje średnicy. Sprawdź rysunek i wybierz DN tego odcinka.',
        en: 'Size missing. Check the drawing and select the DN for this run.',
      ));
    } else if (dn != null &&
        geo.wall == null &&
        draft.wallThicknessMm != null) {
      final series = schedules[segmentId]!;
      final labels = series.map((s) => s == null ? 'SCH ?' : 'SCH $s').join(' / ');
      gaps.add(ScanIssue(
        code: ScanIssueCode.missingSegmentWall,
        blocking: true,
        segmentId: segmentId,
        pl: series.length > 1
            ? 'Na jednej rurze są różne oznaczenia ($labels). Sprawdź rysunek, dotknij DN$dn i wpisz grubość ścianki.'
            : 'Nieznana grubość ścianki. Dotknij DN$dn i wpisz grubość dla tego odcinka.',
        en: series.length > 1
            ? 'Conflicting markings on one pipe ($labels). Check the drawing, tap DN$dn and enter the wall thickness.'
            : 'Wall thickness unknown. Tap DN$dn and enter the thickness for this run.',
      ));
    }

    if (!_validPipeBore(geo.od, geo.wall)) {
      gaps.add(ScanIssue(
        code: ScanIssueCode.missingSegmentWall,
        blocking: true,
        segmentId: segmentId,
        pl: 'Sprawdź ściankę odcinka. Grubość musi być mniejsza niż połowa średnicy.',
        en: 'Check the wall of this run. It must be less than half the diameter.',
      ));
    }

    // ── Dimension reference ──────────────────────────────────────────
    //
    // PrefabEngine's own rule: two axial ends are always dimensioned
    // centre-to-centre, but the moment a bodied component (flange, valve,
    // reducer, cap) sits on an end, the drawing could have been measured to
    // its face or to its far end and a photo cannot tell which. That is a
    // question for the fitter — unless the model read the dimension line's
    // end marks (CL / FACE / EOP) with high confidence and they map to one
    // stop each.
    final needsPicker = PrefabEngine.needsDimRefPicker(
      leftIsPhysical: start.isPhysical,
      rightIsPhysical: end.isPhysical,
    );
    final proposed = _proposeStops(start, end);
    for (final e in [start, end]) {
      final id = e.componentId;
      if (!e.flangeTypeAssumed || id == null) continue;
      if (!flangesAssumedWn.add(id)) continue;
      warnings.add(ScanIssue(
        code: ScanIssueCode.flangeAssumedWeldNeck,
        blocking: false,
        segmentId: segmentId,
        componentId: id,
        pl: 'Kołnierz ${e.label ?? id} bez typu na rysunku — proponuję WN '
            '(szyjka Y odejmowana przy wymiarze do przylgi). Jeśli to kołnierz '
            'SO / wsuwany, wybierz „do spoiny” i wpisz wsunięcie ręcznie.',
        en: 'Flange ${e.label ?? id} has no type on the drawing — proposed '
            'as WN (hub Y taken off for a dimension to the gasket face). If it '
            'is a slip-on, pick "to the weld" and enter the set-back by hand.',
      ));
    }
    ScanStops? stops = needsPicker ? null : proposed;
    var refSource = needsPicker ? ScanRefSource.none : ScanRefSource.derived;
    if (seg.confidence == AiConfidence.high || seg.userConfirmed) {
      final a = _drawingStop(start, seg.refFrom);
      final b = _drawingStop(end, seg.refTo);
      final aOk = a ?? (start.isPhysical ? null : proposed.start);
      final bOk = b ?? (end.isPhysical ? null : proposed.end);
      if ((a != null || b != null) && aOk != null && bOk != null) {
        stops = ScanStops(aOk, bOk);
        refSource = ScanRefSource.drawing;
      }
    }

    // A socket face is not the bottom of the socket. Without a verified
    // insertion depth a face dimension cannot be treated as a pipe length.
    final socketFace = (start.socketWeld && _drawingStop(start, seg.refFrom) == SideStop.face) ||
        (end.socketWeld && _drawingStop(end, seg.refTo) == SideStop.face);
    // A weakly identified fitting and EOP can describe a terminal elbow
    // whose centre is the witness point. Guessing "face" drops its take-out.
    bool uncertainEnd(ScanEndpoint e, String? mark) => e.isAxial &&
        (mark?.trim().toUpperCase() == 'EOP' ||
            components[e.componentId]?.confidence == AiConfidence.low);
    final uncertainAxial = uncertainEnd(start, seg.refFrom) ||
        uncertainEnd(end, seg.refTo);
    if (socketFace || uncertainAxial) {
      stops = null;
      refSource = ScanRefSource.none;
    }
    if (stops == null) {
      final notePl = _proposalNote(start, end, proposed, polish: true);
      final noteEn = _proposalNote(start, end, proposed, polish: false);
      gaps.add(ScanIssue(
        code: ScanIssueCode.dimensionReferenceUnknown,
        blocking: true,
        segmentId: segmentId,
        dimensionLabel: dimensionLabel,
        pl: socketFace
            ? 'Wymiar do czoła gniazda SW wymaga głębokości wsunięcia. Wpisz wymiar do osi kształtki i potwierdź odniesienie.'
            : uncertainAxial
                ? 'Potwierdź, jak zmierzono wymiar. Sprawdź, czy linia dochodzi do osi czy do czoła kształtki.'
                : 'Potwierdź, jak zmierzono wymiar ${dimensionLabel ?? ""} '
            '(propozycja: ${proposed.label(polish: true)}$notePl) — na końcu '
            'segmentu jest element o własnej długości.',
        en: socketFace
            ? 'A socket face dimension requires the insertion depth. Enter the centreline dimension and confirm its reference.'
            : uncertainAxial
                ? 'Check whether the dimension ends at the fitting centreline or face.'
                : 'Confirm how ${dimensionLabel ?? "this dimension"} was measured '
            '(suggested: ${proposed.label(polish: false)}$noteEn) — the '
            'segment ends on a component with a body of its own.',
      ));
    }

    // ── Take-outs ────────────────────────────────────────────────────
    final graphBlock = graphBlocks[segmentId];
    if (graphBlock != null) gaps.add(graphBlock);
    for (final (label, e) in [('START', start), ('END', end)]) {
      if (e.conflictingMeasurement) {
        gaps.add(ScanIssue(
          code: ScanIssueCode.missingTakeout,
          blocking: true,
          segmentId: segmentId,
          componentId: e.componentId,
          pl: 'Kolano ${e.componentId} ma dwa różne pomiary. Sprawdź wymiar do osi.',
          en: 'Elbow ${e.componentId} has two different measurements. Check the centre-to-end.',
        ));
      } else if (e.recheckMeasurement) {
        final first = label == 'START';
        gaps.add(ScanIssue(
          code: ScanIssueCode.missingTakeout,
          blocking: true,
          segmentId: segmentId,
          componentId: e.componentId,
          pl: first
              ? 'Sprawdź ręczny wymiar na początku rury dla bieżącego rozmiaru.'
              : 'Sprawdź ręczny wymiar na końcu rury dla bieżącego rozmiaru.',
          en: first
              ? 'Check the start measurement for the current pipe size.'
              : 'Check the end measurement for the current pipe size.',
        ));
      } else if (!e.isResolved) {
        final open = scan.openEndName(e.componentId);
        gaps.add(ScanIssue(
          code: ScanIssueCode.missingTakeout,
          blocking: true,
          segmentId: segmentId,
          componentId: e.componentId,
          pl: open != null
              ? 'Koniec $open — potwierdź otwarty koniec lub wybierz element z rysunku.'
              : label == 'START'
              ? 'Sprawdź, co jest na początku rury (${e.componentId}).'
              : 'Sprawdź, co jest na końcu rury (${e.componentId}).',
          en: open != null
              ? 'End $open — confirm an open end or select the fitting shown.'
              : label == 'START'
              ? 'Check the start of the pipe (${e.componentId}).'
              : 'Check the end of the pipe (${e.componentId}).',
        ));
      } else if (dnConflict == null && e.isAxial && e.takeoutMm == null && graphBlock == null) {
        final why = e.missingPl;
        gaps.add(ScanIssue(
          code: ScanIssueCode.missingTakeout,
          blocking: true,
          segmentId: segmentId,
          componentId: e.componentId,
          pl: why != null
              ? '${e.label ?? e.rawType ?? "Kształtka"} (koniec $label): $why'
              : 'Brak take-outu dla "${e.rawType ?? "kształtka"}" na końcu '
                  '$label — podaj wymiar oś–czoło.',
          en: e.missingEn != null
              ? '${e.label ?? e.rawType ?? "Fitting"} ($label end): '
                  '${e.missingEn}'
              : 'No take-out for the "${e.rawType ?? "fitting"}" on the '
                  '$label — enter its centre-to-end dimension.',
        ));
      }
    }

    // ── CUT ──────────────────────────────────────────────────────────
    var segment = PlannedSegment(
      sourceId: segmentId,
      seqNo: position + 1,
      start: start,
      end: end,
      isoExpr: isoExpr,
      isoMm: isoMm,
      stops: stops,
      proposedStops: proposed,
      confidence: seg.confidence,
      startsNewRun: position > 0 &&
          runOf(index) != runOf(route.order[position - 1]),
      isBranch: network.branchNodes.contains(seg.fromId) ||
          network.branchNodes.contains(seg.toId),
      gapMm: gap,
      dn: dn,
      diameterMm: geo.od,
      wallThicknessMm: geo.wall,
      dnNote: sizes.note[segmentId],
      dnConflict: dnConflict,
      missingRunDn: !sizes.singleZone && dn == null,
      spoolId: spoolId,
      partIds: merge.parts[segmentId],
      isoNote: isoNote,
      refSource: refSource,
      runIndex: runOf(index),
    );

    if (stops != null && dnConflict == null && !segment.missingRunDn) {
      final cutMm = cutMmForStops(segment, stops);
      if (cutMm == null &&
          _validPipeBore(geo.od, geo.wall) &&
          !start.recheckMeasurement && !end.recheckMeasurement &&
          isoMm != null &&
          start.isResolved &&
          end.isResolved &&
          !(start.isAxial && start.takeoutMm == null) &&
          !(end.isAxial && end.takeoutMm == null) &&
          start.deductionAt(stops.start) != null &&
          end.deductionAt(stops.end) != null) {
        // Every input was known and the arithmetic still refuses: the
        // dimension is shorter than the fittings it spans. That is a real
        // finding — surfacing it beats writing a negative cut.
        gaps.add(ScanIssue(
          code: ScanIssueCode.cutImpossible,
          blocking: true,
          segmentId: segmentId,
          dimensionLabel: dimensionLabel,
          pl: 'Z wymiaru ${dimensionLabel ?? ""} nie wychodzi dodatnia '
              'długość cięcia — sprawdź wymiar i take-outy.',
          en: 'Dimension ${dimensionLabel ?? ""} does not yield a positive '
              'cut length — check the dimension and the take-outs.',
        ));
      }
      if (cutMm != null) segment = segment._copy(cutMm: cutMm);
    }

    planned.add(segment);
  }

  if (assumedLongRadius.isNotEmpty) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.takeoutAssumedLongRadius,
      blocking: false,
      pl: 'Kolana 90° (${assumedLongRadius.length} szt.). Przyjęto długi promień (LR). '
          'Dla krótkiego promienia (SR) popraw odjęcie.',
      en: '90° elbows (${assumedLongRadius.length}). Long radius (LR) assumed. '
          'For short radius (SR), adjust the take-out.',
    ));
  }
  if (socketWeldSeen && gap > 0) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.socketWeldWithGap,
      blocking: false,
      pl: 'Przy kolanie lub trójniku SW podaj wymiar od osi do końca rury '
          'łącznie z luzem w gnieździe. Szczeliny projektu nie odejmujemy tam drugi raz.',
      en: 'For a socket elbow or tee, include the socket clearance in the '
          'centre-to-pipe-end value. No extra project gap is taken there.',
    ));
  }

  final geometryIssues = _checkGeometry(
    scan: scan,
    segments: pipeSegments,
    components: components,
    planned: planned,
  );
  for (final issue in geometryIssues) {
    (issue.blocking ? gaps : warnings).add(issue);
  }

  return ScanPlan(
    project: draft,
    fittingSizes: fittingSizes,
    sizeZones: sizes.zone,
    sharedReducerFaces: sharedReducerFacesFor(scan, planned),
    segments: _numberBySpool(planned, scan),
    gaps: gaps,
    warnings: warnings,
    auxiliarySegmentCount: auxiliary.length,
    runCount: network.runCount,
  );
}

/// A restored draft or a manual change can assign incompatible references
/// after planning. Use the same evidence in the save gate and the 3D scene.
List<ScanIssue> reducerReferenceIssues(
    List<PlannedSegment> segments, Set<String> sharedFaces) {
  final open = <ScanIssue>[];
  final bodies = <String, Set<String>>{};
  final nearFaces = <String, Set<String>>{};
  for (final pipe in segments) {
    final stops = pipe.stops;
    if (stops == null) continue;
    for (final (endpoint, stop) in [
      (pipe.start, stops.start),
      (pipe.end, stops.end)
    ]) {
      final id = endpoint.componentId;
      if (id == null || id.isEmpty || endpoint.tool != 'reducer') continue;
      if (stop == SideStop.end) {
        (bodies[id] ??= <String>{}).add(pipe.sourceId);
      } else if (stop == SideStop.face &&
          sharedFaces.contains(id)) {
        (nearFaces[id] ??= <String>{}).add(pipe.sourceId);
      }
    }
  }
  for (final entry in bodies.entries) {
    if (entry.value.length < 2) continue;
    for (final id in entry.value) {
      open.add(ScanIssue(
        code: ScanIssueCode.reducerDeductedTwice,
        blocking: true,
        segmentId: id,
        componentId: entry.key,
        pl: 'Redukcja ${entry.key} jest odjęta dwukrotnie. Sprawdź linie wymiarowe i wybierz bliższe czoło po jednej stronie.',
        en: 'Reducer ${entry.key} is deducted twice. Check the dimension lines and select the near face on one side.',
      ));
    }
  }
  for (final entry in nearFaces.entries) {
    if (entry.value.length != 2) continue;
    for (final id in entry.value) {
      open.add(ScanIssue(
        code: ScanIssueCode.reducerBodyOmitted,
        blocking: true,
        segmentId: id,
        componentId: entry.key,
        pl: 'Oba wymiary mają wspólny punkt. Wybierz to samo czoło redukcji ${entry.key} na obu odcinkach, aby odjąć jej długość raz.',
        en: 'Both dimensions share a point. Choose the same face of reducer ${entry.key} on both runs to deduct its length once.',
      ));
    }
  }
  return open;
}

/// A reducer may have two independent dimensions to its nearest faces.
/// Only link them when both original marks form one continuous chain.
/// Coordinates are evidence of a shared reference, never a length or DN.
Set<String> sharedReducerFacesFor(
    AiScanResult scan, List<PlannedSegment> pipes) {
  final hash = scan.sourceHash;
  final result = scan.envelope?['result'];
  if (hash == null ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      result is! Map ||
      result['segments'] is! List) {
    return const {};
  }
  final ports = <String, List<PlannedSegment>>{};
  for (final pipe in pipes) {
    for (final end in [pipe.start, pipe.end]) {
      final id = end.componentId;
      if (end.tool == 'reducer' && id != null && id.isNotEmpty) {
        (ports[id] ??= []).add(pipe);
      }
    }
  }
  if (ports.isEmpty) return const {};
  final raw = (result['segments'] as List).whereType<Map>();
  final conflicts = scan.printConflicts;
  IsoMark? witness(PlannedSegment pipe, String reducer) {
    final id = pipe.sourceParts.singleOrNull;
    if (id == null || scan.printUnlocated(id) || conflicts.contains(id)) {
      return null;
    }
    final row = raw.where((e) => e['id'] == id).singleOrNull;
    final source = scan.segments.where((e) => e.id == id).singleOrNull;
    if (row == null ||
        source == null ||
        source.auxiliary ||
        source.confidence != AiConfidence.high ||
        row['confidence'] != 'high' ||
        row['auxiliary'] == true ||
        (row['fromId'] != reducer && row['toId'] != reducer) ||
        scanUsesProjection(source) ||
        scanDimensionMismatch(source) ||
        pipe.isoMm == null ||
        row['dimensionMm'] != pipe.isoMm) {
      return null;
    }
    return readIsoMark(scan.envelope, row);
  }

  final shared = <String>{};
  for (final entry in ports.entries) {
    final pair = entry.value;
    if (pair.length != 2 || pair.first.sourceId == pair.last.sourceId) continue;
    final a = witness(pair.first, entry.key);
    final b = witness(pair.last, entry.key);
    if (a != null && b != null && shareIsoChainDot(a, b)) {
      shared.add(entry.key);
    }
  }
  return Set.unmodifiable(shared);
}

String _mmText(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// How far the model's number may sit from the printed text (after unit
/// normalisation) before the run is blocked: rounding a feet-and-inches
/// conversion to whole millimetres, and nothing more.
const double kDimensionTextToleranceMm = 0.5;

/// Orient each projected span in the same walking order, even when the
/// scanner reversed a span or skipped the projections on the middle one.
(String, String)? _headerDirectionConflict(List<AiSegment> parts) {
  if (parts.length < 2) return null;
  Vec3? reference;
  String? first;
  for (final (i, part) in parts.indexed) {
    if (scanProjectedMm(part) == null) continue;
    final neighbour = parts[i == 0 ? 1 : i - 1];
    final joint = {part.fromId, part.toId}.whereType<String>().where(
        (id) => id == neighbour.fromId || id == neighbour.toId).firstOrNull;
    if (joint == null) continue;
    final v = outwardAt(part, joint);
    if (v == null) continue;
    final heading = i == 0 ? -v : v;
    reference ??= heading;
    first ??= part.id;
    if (bendAngleDeg(reference, heading) > kAngleToleranceDeg) {
      return (first, part.id);
    }
  }
  return null;
}

/// Validate each printed span before adding it to a continuous header.
/// A supplied invalid value needs a correction, not a fallback to raw text.
double? scanDimensionMm(AiSegment part) {
  if (scanUsesProjection(part)) return scanProjectedMm(part);
  final mm = part.dimensionMm ?? _mmFromDrawingText(part.rawDimension ?? '');
  return mm != null && mm.isFinite && mm > 0 ? mm : null;
}

bool scanUsesProjection(AiSegment part) =>
    part.dimensionMm == null && (part.rawDimension?.trim().isEmpty ?? true) &&
    scanProjectedMm(part) != null;

double? scanProjectedMm(AiSegment part) => skewLengthMm(part.projections);

String? scanProjectionFormula(AiSegment part) =>
    scanProjectedMm(part) == null ? null : skewFormula(part.projections);

bool scanProjectionMismatch(AiSegment part) {
  if (part.partialProjections.isNotEmpty) return !part.userConfirmed;
  if (part.projections.isEmpty) return false;
  final skew = scanProjectedMm(part);
  final mm = scanDimensionMm(part);
  return skew == null || mm == null || (mm - skew).abs() > kClosureToleranceMm;
}

bool scanDimensionMismatch(AiSegment part) {
  if (part.userConfirmed || part.dimensionMm == null) return false;
  final printed = _mmFromDrawingText(part.rawDimension ?? '');
  return printed != null &&
      (printed - part.dimensionMm!).abs() > kDimensionTextToleranceMm;
}

/// Millimetres of a dimension as printed on the drawing — `1500`,
/// `4'-6"`, `1500 mm`, `3000+525` — or null when the text is not a plain
/// length this app can read.
double? _mmFromDrawingText(String text) {
  // "1 250" / "1 250" — a space (or a thin / no-break space) between groups
  // of three digits is the Polish / ISO way to write thousands.
  final grouped = text.trim().replaceAll(RegExp('[   ]'), ' ');
  if (RegExp(r'^\d{1,3}( \d{3})+(\s*mm)?$').hasMatch(grouped)) {
    return double.parse(grouped.replaceAll(RegExp(r'\s|mm'), ''));
  }
  var v = UnitParser.parseToMm(text);
  if (v == null) {
    try {
      v = parseIsoExpression(text);
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
  }
  return (v.isFinite && v > 0) ? v : null;
}

/// Stop a dimension line's end mark (`CL` / `FACE` / `EOP`) means at [e],
/// or null when the mark says nothing unambiguous for that kind of end.
SideStop? _drawingStop(ScanEndpoint e, String? ref) {
  if (ref == null || !e.isResolved || e.isOpenEnd) return null;
  final r = ref.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
  if (e.isAxial) {
    if (r == 'CL' || r == 'WP' || r == 'C') return SideStop.centre;
    if (r == 'EOP' || r == 'FACE' || r == 'END') return SideStop.face;
    return null;
  }
  if (e.isWeldNeckFlange) {
    // A flange of unstated type: whether FACE means "through a WN hub" or
    // "at a slip-on's face" is the fitter's call, however sure the model
    // was about the mark.
    if (e.flangeTypeAssumed) return null;
    // A flange's face is its gasket face — through the hub.
    if (r == 'FACE' || r == 'GF') return SideStop.end;
    if (r == 'EOP') return SideStop.face;
    return null;
  }
  if (e.isPhysical && e.tool != 'flange' && e.tool != 'blindFlange') {
    // A butt-weld body (reducer, cap, BW valve): its face is where the pipe
    // is welded on.
    if (r == 'EOP' || r == 'FACE') return SideStop.face;
  }
  return null;
}

/// The reader can return either the spool ID or a printed label. A reused
/// label must never become a third spool or hide two cuts under one name.
class ScanSpoolIndex {
  final _byLabel = <String, Set<String>>{};
  final _repeated = <String>{};
  final labels = <String, String>{};

  ScanSpoolIndex(List<AiSpool> spools) {
    for (final spool in spools) {
      (_byLabel[spool.display] ??= {}).add(spool.id);
    }
    for (final spool in spools) {
      final name = spool.display;
      if (_byLabel[name]!.length > 1 ||
          _byLabel[spool.id]?.any((id) => id != spool.id) == true) {
        _repeated.add(spool.id);
      }
      labels[spool.id] =
          _repeated.contains(spool.id) ? '$name [${spool.id}]' : name;
    }
  }

  bool hasRepeatedLabel(String id) => _repeated.contains(id);

  Set<String> options(String? mark) {
    if (mark == null) return const {};
    final matches = _byLabel[mark];
    if (matches == null) return {mark};
    return {if (labels.containsKey(mark)) mark, ...matches};
  }
}

String? _spoolOf(AiSegment seg, Map<String, AiComponent> components) {
  if (seg.spoolId != null) return seg.spoolId;
  final a = seg.fromId == null ? null : components[seg.fromId]?.spoolId;
  final b = seg.toId == null ? null : components[seg.toId]?.spoolId;
  if (a != null && (b == null || a == b)) return a;
  if (b != null && a == null) return b;
  return null;
}

/// The fitter can select just the fourth pipe or enter 4 before 2.
/// Keep a complete, unambiguous mapping or use the legacy numbering.
/// This only names pieces. It cannot change their route or confirm a cut.
Map<String, int> _localPhotoNumbers(
    List<PlannedSegment> planned, AiScanResult scan) {
  if (scan.envelope?['localIso'] != true ||
      planned.any((s) => s.sourceParts.singleOrNull != s.sourceId)) {
    return const {};
  }
  return localSheetNumbers(scan, planned.map((s) => s.sourceId).toList());
}

/// Keep the same pipe numbers in the picker, scanned photo and cut list.
Map<String, int> localSheetNumbers(AiScanResult scan, List<String> rows) {
  if (scan.envelope?['localIso'] != true) return const {};
  final pins = scan.envelope?['localPins'];
  if (pins is! Map) return const {};
  final order = pins['photoOrder'], boxes = pins['byId'];
  if (order is! List || boxes is! Map || order.isEmpty) return const {};
  final ids = rows.toSet();
  if (ids.length != rows.length) return const {};
  final result = <String, int>{};
  for (final (i, id) in order.indexed) {
    if (id == null) continue;
    if (id is! String ||
        !ids.contains(id) ||
        !boxes.containsKey(id) ||
        result.containsKey(id)) {
      return const {};
    }
    result[id] = i + 1;
  }
  if (result.isEmpty || result.length != boxes.length) return const {};
  // Additional manually entered pieces have no position in the photo.
  var next = order.length;
  for (final id in rows) {
    result.putIfAbsent(id, () => ++next);
  }
  return result;
}

/// Orders runs spool by spool (the drawing's spool list first, then first
/// appearance), keeping the walking order inside each spool, and labels
/// them `SPOOL/n` — the numbering a fitter finds on the drawing. Without
/// spools the walking order and plain numbers stay.
List<PlannedSegment> _numberBySpool(
    List<PlannedSegment> planned, AiScanResult scan) {
  final hasSpools = planned.any((s) => s.spoolId != null);
  final display = ScanSpoolIndex(scan.spools).labels;
  var ordered = planned;
  if (hasSpools) {
    final rank = <String, int>{};
    for (final s in scan.spools) {
      rank.putIfAbsent(s.id, () => rank.length);
    }
    for (final s in planned) {
      final id = s.spoolId;
      if (id != null) rank.putIfAbsent(id, () => rank.length);
    }
    final indexed = [for (var i = 0; i < planned.length; i++) (i, planned[i])];
    indexed.sort((a, b) {
      final ra = a.$2.spoolId == null ? 1 << 30 : rank[a.$2.spoolId]!;
      final rb = b.$2.spoolId == null ? 1 << 30 : rank[b.$2.spoolId]!;
      return ra != rb ? ra.compareTo(rb) : a.$1.compareTo(b.$1);
    });
    ordered = [for (final e in indexed) e.$2];
  }
  final photoNumbers = hasSpools
      ? const <String, int>{}
      : _localPhotoNumbers(ordered, scan);
  final inSpool = <String, int>{};
  final out = <PlannedSegment>[];
  for (var i = 0; i < ordered.length; i++) {
    final s = ordered[i];
    final spool = s.spoolId;
    final number = photoNumbers[s.sourceId] ?? i + 1;
    String label;
    if (spool != null) {
      final k = (inSpool[spool] ?? 0) + 1;
      inSpool[spool] = k;
      label = '${display[spool] ?? spool}/$k';
    } else {
      label = '$number';
    }
    out.add(s.renumbered(
      number,
      label,
      startsNewRun: i > 0 && ordered[i - 1].runIndex != s.runIndex,
    ));
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────────────
// Sizes along the route
// ─────────────────────────────────────────────────────────────────────────

class _Sizes {
  final Map<String, int> zone = {};
  final conflicts = <String, ScanDnConflict>{};
  /// DN per segment id; null = not known.
  final Map<String, int?> dn = {};

  /// Where each DN came from, for the review screen.
  final Map<String, String> note = {};

  /// Tee / olet node → DN of its run and of its branch.
  final Map<String, ({int? run, int? branch})> tee = {};

  /// Reducer node → its large-end DN (H is tabulated by the large end).
  final Map<String, int?> reducerLarge = {};

  /// Reducing tees whose branch leg is not known.
  final Set<String> ambiguousTees = {};

  /// True when no reducer / reducing tee / olet splits the route into
  /// runs of different sizes — then the project's size is every run's.
  bool singleZone = true;
}

class _SizeLink {
  final int a;
  final int b;
  final int? large;
  final int? small;
  final String node;
  const _SizeLink(this.a, this.b, this.large, this.small, this.node);

  bool get complete => large != null && small != null && large != small;
  int? opposite(int dn) => dn == large ? small : dn == small ? large : null;
}

/// Sizes of a size-changing fitting, large first: printed `sizeLarge` /
/// `sizeSmall`, else parsed from its label (`DN100x80`, `4"x3"`).
(int?, int?) _componentSizes(AiComponent c, String notation) {
  int? parse(String? raw) => raw == null ? null : _parseSizeToDn(raw, notation);

  var a = parse(c.sizeLarge);
  var b = parse(c.sizeSmall);
  if (a == null && b == null) {
    final t = normalizeScanSizes(c.label ?? '');
    final dn = RegExp(r'DN\s*(\d{1,4})\s*[X×*]\s*(?:DN\s*)?(\d{1,4})')
        .firstMatch(t);
    if (dn != null) {
      a = _knownDn(int.parse(dn.group(1)!));
      b = _knownDn(int.parse(dn.group(2)!));
    } else {
      const num = '($scanNpsNumber)';
      final inch = RegExp('$num\\s*(?:"|”|″)\\s*[X×*]\\s*$num\\s*(?:"|”|″)')
          .firstMatch(t);
      if (inch != null) {
        a = _dnForInches(parseNpsInches(inch.group(1)!));
        b = _dnForInches(parseNpsInches(inch.group(2)!));
      }
    }
  }
  if (a != null && b != null && b > a) return (b, a);
  return (a, b);
}

/// Solve each group of unmarked runs together. A reducer permits just two
/// orientations, so trying both covers the entire group, including loops.
/// A known pipe bounds the group. A bad reading on its far side must not
/// be propagated back as a diameter for the unmarked pipes.
Set<int> _resolveReducerChains(
    List<_SizeLink> links,
    int Function(int) find,
    Map<int, int?> sizes,
    Map<int, String> notes,
    Set<int> conflicted) {
  final edges = <int, List<(_SizeLink, int)>>{};
  for (final link in links) {
    if (!link.complete) continue;
    final a = find(link.a), b = find(link.b);
    for (final (root, other) in [(a, b), (b, a)]) {
      if (sizes[root] == null && !conflicted.contains(root)) {
        (edges[root] ??= []).add((link, other));
      }
    }
  }

  final visited = <int>{}, invalid = <int>{};
  for (final start in edges.keys) {
    if (!visited.add(start)) continue;
    final group = [start];
    for (var i = 0; i < group.length; i++) {
      for (final (_, other) in edges[group[i]]!) {
        if (edges.containsKey(other) && visited.add(other)) group.add(other);
      }
    }

    Map<int, int>? attempt(int first) {
      final candidate = {start: first};
      for (final root in group) {
        for (final (link, other) in edges[root]!) {
          final next = link.opposite(candidate[root]!);
          if (next == null || conflicted.contains(other)) return null;
          final existing = sizes[other] ?? candidate[other];
          if (existing != null && next != existing) return null;
          if (existing == null) candidate[other] = next;
        }
      }
      return candidate;
    }

    final seed = edges[start]!.first.$1;
    final a = attempt(seed.large!), b = attempt(seed.small!);
    if (a == null && b == null) invalid.addAll(group);
    if (a != null && b != null) continue; // Either orientation still fits.
    final solution = a ?? b;
    if (solution == null) continue;
    for (final root in group) {
      sizes[root] = solution[root];
      final reducers = [
        for (final (link, _) in edges[root]!)
          '"${link.node}" DN${link.large}×${link.small}'
      ]..sort();
      notes[root] = reducers.length == 1
          ? 'za redukcją ${reducers.single}'
          : 'wg redukcji ${reducers.join(', ')}';
    }
  }
  return invalid;
}

_Sizes _resolveSizes({
  required Map<String, Set<int>> mergedSizes,
  required int? headingDn,
  required List<AiSegment> segments,
  required Map<String, AiComponent> components,
  required Map<String, List<int>> incident,
  required Map<String, Map<String, PortRole>> roles,
  required Map<String, Set<String>> assembly,
  required String notation,
  required ScanProjectDraft draft,
  required bool callerGiven,
  required ScanFitterInput fitter,
  required List<ScanIssue> warnings,
}) {
  final out = _Sizes();
  final n = segments.length;
  final parent = List<int>.generate(n, (i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  void union(int a, int b) {
    final ra = find(a);
    final rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  // What each run says about its own size.
  int? explicitOf(AiSegment s) {
    final f = fitter.segmentDn[s.id];
    if (f != null && _knownDn(f) != null) return f;
    return _printedDn(s, notation);
  }

  final explicit = [for (final s in segments) explicitOf(s)];
  final fromFitter = [
    for (final s in segments)
      fitter.segmentDn[s.id] != null && _knownDn(fitter.segmentDn[s.id]) != null
  ];
  // Sizes fixed by a fitting on the run (a reducing tee's run / branch, an
  // olet's outlet), with where they come from.
  final fixed = <int, List<(int, String)>>{};
  void fix(int i, int dn, String note) => (fixed[i] ??= []).add((dn, note));
  final links = <_SizeLink>[];
  // Size changes: reducers and reducing tees (either side may be the line's
  // size) and olets (the header is the line, the outlet is not).
  var separators = 0;
  var oletSeparators = 0;
  final oletBranches = <int>{};
  final assumedEqual = <String>[];

  incident.forEach((node, idxs) {
    final c = components[node];
    if (c == null) {
      for (final i in idxs.skip(1)) {
        union(idxs.first, i);
      }
      return;
    }
    final type = normaliseScanType(c.type);
    final what = c.label ?? c.type;
    if (type.contains('reducer')) {
      separators++;
      final (large, small) = _componentSizes(c, notation);
      out.reducerLarge[node] = large;
      if (idxs.length == 2) {
        links.add(_SizeLink(idxs[0], idxs[1], large, small, node));
      }
      return;
    }
    if (isTeeComponent(c)) {
      var (large, small) = _componentSizes(c, notation);
      final r = roles[node];
      final runs = [
        for (final i in idxs)
          if (r?[segments[i].id] == PortRole.run) i
      ];
      final branches = [
        for (final i in idxs)
          if (r?[segments[i].id] == PortRole.branch) i
      ];
      if (r != null) {
        for (final i in runs.skip(1)) {
          union(runs.first, i);
        }
        if (large == null && small == null) {
          // No printed tee size: the runs' own sizes tell a reducing tee.
          final runDn = runs.map((i) => explicit[i]).whereType<int>().toSet();
          final brDn =
              branches.map((i) => explicit[i]).whereType<int>().toSet();
          if (runDn.length == 1 && brDn.length == 1 && runDn != brDn) {
            large = runDn.single;
            small = brDn.single;
          }
        }
        final reducing = large != null && small != null && large != small;
        if (reducing) {
          separators++;
          for (final i in runs) {
            fix(i, large, 'przelot trójnika "$what"');
          }
          for (final i in branches) {
            fix(i, small, 'odgałęzienie trójnika "$what"');
          }
        } else {
          for (final i in branches) {
            if (runs.isNotEmpty) union(runs.first, i);
          }
          if (large != null) {
            for (final i in idxs) {
              fix(i, large, 'trójnik "$what"');
            }
          } else if (branches.isNotEmpty) {
            assumedEqual.add(what);
          }
        }
      } else {
        final reducing = large != null && small != null && large != small;
        if (reducing && idxs.length >= 3) {
          separators++;
          out.ambiguousTees.add(node);
        } else {
          for (final i in idxs.skip(1)) {
            union(idxs.first, i);
          }
          if (large != null) {
            for (final i in idxs) {
              fix(i, large, 'trójnik "$what"');
            }
          } else if (idxs.length >= 3) {
            assumedEqual.add(what);
          }
        }
      }
      return;
    }
    if (isOletComponent(c)) {
      oletSeparators++;
      oletBranches.addAll(idxs);
      final (_, small) = _componentSizes(c, notation);
      if (small != null) {
        for (final i in idxs) {
          fix(i, small, 'wylot oletu "$what"');
        }
      }
      return;
    }
    for (final i in idxs.skip(1)) {
      union(idxs.first, i);
    }
  });

  // Bolted joints carry the size across (a valve between two flanges).
  final seen = <String>{};
  for (final node in assembly.keys) {
    if (seen.contains(node)) continue;
    final group = <String>{node};
    final todo = [node];
    while (todo.isNotEmpty) {
      for (final m in assembly[todo.removeLast()] ?? const <String>{}) {
        if (group.add(m)) todo.add(m);
      }
    }
    seen.addAll(group);
    final idxs = [for (final g in group) ...?incident[g]];
    for (final i in idxs.skip(1)) {
      union(idxs.first, i);
    }
  }

  if (assumedEqual.isNotEmpty) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.teeAssumedEqual,
      blocking: false,
      pl: 'Trójnik bez rozmiaru na rysunku (${assumedEqual.join(', ')}) — '
          'przyjęto równoprzelotowy: odgałęzienie M = C. Jeśli jest '
          'redukcyjny, ustaw DN odgałęzienia.',
      en: 'Tee with no printed size (${assumedEqual.join(', ')}) — taken as '
          'an equal tee: branch M = C. If it is reducing, set the branch DN.',
    ));
  }

  // ── Zones ────────────────────────────────────────────────────────────
  final zoneDn = <int, int?>{};
  final zoneNote = <int, String>{};
  final conflicted = <int>{};
  for (var i = 0; i < n; i++) {
    out.zone[segments[i].id] = find(i);
  }
  final roots = out.zone.values.toSet();
  out.singleZone =
      roots.length <= 1 || (separators == 0 && oletSeparators == 0);

  for (final root in roots) {
    final members = [for (var i = 0; i < n; i++) if (find(i) == root) i];
    final fitterVals = {
      for (final i in members)
        if (fromFitter[i]) explicit[i]!
    };
    if (fitterVals.length == 1) {
      zoneDn[root] = fitterVals.first;
      zoneNote[root] = 'podane przez montera';
      continue;
    }
    final values = <int, String>{};
    for (final i in members) {
      final e = explicit[i];
      if (e != null) values.putIfAbsent(e, () => 'z rysunku (odcinek)');
      for (final dn in mergedSizes[segments[i].id] ?? const <int>{}) {
        values.putIfAbsent(dn, () => 'z rysunku (odcinek)');
      }
      for (final (dn, note) in fixed[i] ?? const <(int, String)>[]) {
        values.putIfAbsent(dn, () => note);
      }
    }
    if (values.length == 1) {
      zoneDn[root] = values.keys.single;
      zoneNote[root] = values.values.single;
    } else if (values.length > 1) {
      conflicted.add(root);
      // Without a size transition, both ends of a shared elbow need
      // the same DN. Block only this zone, including runs without labels.
      final conflict = ScanDnConflict(values.keys.toList()..sort(), sources: {
        for (final dn in values.keys)
          dn: [
            for (final i in members)
              if (explicit[i] == dn ||
                  mergedSizes[segments[i].id]?.contains(dn) == true ||
                  fixed[i]?.any((item) => item.$1 == dn) == true)
                segments[i].id,
          ],
      });
      for (final i in members) {
        out.conflicts[segments[i].id] = conflict;
      }
    }
  }

  // Disconnected runs can have their own diameters without a reducer
  // between them. Never use the default OD and wall for every DN.
  if (conflicted.isNotEmpty || zoneDn.values.whereType<int>().toSet().length > 1) {
    out.singleZone = false;
  }
  // A prefilled project OD is not a decision about a contradictory mark.
  // Never apply that OD to both elbows of an unconfirmed run. An actual
  // size transition or several independently sized runs are different cases.
  final printed = <int>{
    for (final s in segments)
      if (_printedDn(s, notation) case final dn?) dn,
    for (final marks in mergedSizes.values) ...marks,
  };
  if (headingDn != null && separators == 0 && oletSeparators == 0) {
    final run = printed.singleOrNull;
    if (run != null && run != headingDn) {
      final marked = <int>{};
      final chosen = <int>{};
      for (var i = 0; i < n; i++) {
        if (fromFitter[i]) chosen.add(find(i));
        if (explicit[i] == run) marked.add(find(i));
      }
      marked.removeAll(chosen);
      for (var i = 0; i < n; i++) {
        if (marked.contains(find(i)) && !conflicted.contains(find(i))) {
          out.conflicts[segments[i].id] = ScanDnConflict([run], heading: headingDn);
        }
      }
    }
  }
  if (out.conflicts.isNotEmpty ||
      (roots.length > 1 && separators == 0 && oletSeparators == 0 &&
          fromFitter.contains(true))) {
    // The prefilled project size may be one of several different
    // readings. Do not copy it onto a separate pipe with no marks, even
    // after its neighbour has been corrected.
    out.singleZone = false;
    if (separators == 0 && oletSeparators == 0 &&
        (headingDn != null || printed.length < 2)) {
      for (final root in roots) {
        if (zoneDn[root] != null || conflicted.contains(root)) continue;
        zoneDn[root] = draft.dn;
        if (draft.dn != null) zoneNote[root] = 'średnica projektu';
      }
    }
  }
  if (links.any((l) => l.large != null || l.small != null)) {
    out.singleZone = false;
  }
  if (out.singleZone) {
    // One size everywhere: the project's — the fitter's own value wins over
    // the drawing, as for the header.
    final root = roots.isEmpty ? null : roots.first;
    final read = root == null ? null : zoneDn[root];
    final fitterSet = root != null && zoneNote[root] == 'podane przez montera';
    int? dn;
    String? note;
    if (fitterSet) {
      dn = read;
      note = zoneNote[root];
    } else if (callerGiven || read == null) {
      dn = draft.dn;
      note = draft.dn == null ? null : 'średnica projektu';
      if (read != null && draft.dn != null && read != draft.dn) {
        warnings.add(ScanIssue(
          code: ScanIssueCode.diameterConflict,
          blocking: false,
          pl: 'Rysunek przy odcinkach podaje DN$read, a projekt ma '
              'DN${draft.dn} — liczę dla DN${draft.dn}.',
          en: 'The drawing marks the runs DN$read while the project is '
              'DN${draft.dn} — computing for DN${draft.dn}.',
        ));
      }
    } else {
      dn = read;
      note = root == null ? null : zoneNote[root];
    }
    for (var i = 0; i < n; i++) {
      out.dn[segments[i].id] = dn;
      if (note != null) out.note[segments[i].id] = note;
    }
  } else {
    if (separators == 0 && oletSeparators > 0) {
      // Only olets split the route: every zone that is not an olet's outlet
      // is the header the olets sit on — the line, the project's size.
      for (final root in roots) {
        if (zoneDn[root] != null || conflicted.contains(root)) continue;
        final header = [
          for (var i = 0; i < n; i++)
            if (find(i) == root && !oletBranches.contains(i)) i
        ];
        if (header.isNotEmpty && draft.dn != null) {
          zoneDn[root] = draft.dn;
          zoneNote[root] = 'średnica projektu (rura główna)';
        }
      }
    }
    final inconsistent = _resolveReducerChains(
        links, find, zoneDn, zoneNote, conflicted);
    // Always check the actual pipe sizes, including manual corrections.
    final failures = <int, ScanReducerMismatch>{};
    final hints = <int, Map<String, int>>{};
    for (final l in links) {
      final ra = find(l.a), rb = find(l.b);
      final a = zoneDn[ra], b = zoneDn[rb];
      // With no reducer reading the two pipes can supply the sizes.
      // Equal sizes cannot describe a reducer, even in this case.
      if (l.large == null && l.small == null && (a == null || a != b)) {
        continue;
      }
      if (l.complete) {
        if (a == null && b == null &&
            !inconsistent.contains(ra) && !inconsistent.contains(rb)) {
          continue;
        }
        if (a != null && b != null && l.opposite(a) == b) continue;
        for (final (root, other) in [(ra, b), (rb, a)]) {
          if (other == null || !inconsistent.contains(root)) continue;
          if (l.opposite(other) case final dn?) {
            (hints[root] ??= {})[l.node] = dn;
          }
        }
      }
      final failure = ScanReducerMismatch(l.node, l.large, l.small,
          (id: segments[l.a].id, dn: a), (id: segments[l.b].id, dn: b));
      // A pre-existing conflict on one side must remain actionable, but
      // must not allow the other side through unchecked.
      if (!conflicted.contains(ra)) failures.putIfAbsent(ra, () => failure);
      if (!conflicted.contains(rb)) failures.putIfAbsent(rb, () => failure);
    }
    for (var i = 0; i < n; i++) {
      final root = find(i);
      final id = segments[i].id;
      if (failures[root] case final failure?) {
        final readings = hints[root];
        out.conflicts[id] = ScanDnConflict(
            [if (zoneDn[root] case final dn?) dn],
            reducer: failure,
            reducerHints: readings != null && readings.values.toSet().length > 1
                ? readings : const {});
      }
      if (out.conflicts.containsKey(id)) {
        out.dn[id] = null;
        continue;
      }
      out.dn[id] = zoneDn[root];
      final note = zoneNote[root];
      if (note != null) out.note[id] = note;
    }
  }

  // Tee run / branch sizes and reducer large ends, from the runs' sizes.
  incident.forEach((node, idxs) {
    final c = components[node];
    if (c == null) return;
    if (isTeeComponent(c) || isOletComponent(c)) {
      final r = roles[node];
      final (large, small) = _componentSizes(c, notation);
      int? runDn;
      int? branchDn;
      for (final i in idxs) {
        final role = r?[segments[i].id];
        final d = out.dn[segments[i].id];
        if (role == PortRole.run) runDn ??= d;
        if (role == PortRole.branch) branchDn ??= d;
      }
      if (r == null && !out.ambiguousTees.contains(node)) {
        // Equal (or assumed equal) tee with unknown roles: one size.
        for (final i in idxs) {
          runDn ??= out.dn[segments[i].id];
        }
      }
      out.tee[node] = (run: runDn ?? large, branch: branchDn ?? small);
    } else if (normaliseScanType(c.type).contains('reducer')) {
      if (out.reducerLarge[node] == null && idxs.length == 2) {
        final a = out.dn[segments[idxs[0]].id];
        final b = out.dn[segments[idxs[1]].id];
        if (a != null && b != null && a != b) {
          out.reducerLarge[node] = a > b ? a : b;
        }
      }
    }
  });

  return out;
}

// Missing sizes have their own prompts. Never accept a closed or negative bore.
bool _validPipeBore(double? od, double? wall) =>
    (od == null || (od.isFinite && od > 0)) &&
    (wall == null || (wall.isFinite && wall > 0)) &&
    (od == null || wall == null || 2 * wall < od);

/// OD and wall of one run.
({double? od, double? wall}) _sizeColumns({
  required Set<String?> schedules,
  required _PipeTable pipes,
  required AiSegment seg,
  required int? dn,
  required bool singleZone,
  required ScanProjectDraft draft,
  required ScanFitterInput fitter,
}) {
  final fitterWall = fitter.segmentWallMm[seg.id];
  final ownSchedule = schedules.singleOrNull;
  double? tableWall(int? d, String? schedule) {
    if (d == null || schedule == null) return null;
    return _rowForDn(d)?.walls[schedule];
  }

  // A manual DN can differ from the title block even on a single pipe.
  if ((singleZone && dn == null) || (dn != null && dn == draft.dn)) {
    // The project's own size: its OD (the fitter's value when he gave one)
    // and wall, unless this run prints its own schedule.
    final od = draft.diameterMm ??
        (dn == null ? null : _rowForDn(dn)?.od);
    // A printed but unreadable series is not permission to use another
    // series from the heading. Require a measurement on this run.
    final wall = fitterWall ?? (schedules.isEmpty
        ? draft.wallThicknessMm : tableWall(dn ?? draft.dn, ownSchedule));
    return (od: od, wall: wall);
  }
  if (dn == null) return (od: null, wall: fitterWall);
  final row = _rowForDn(dn);
  return (
    od: row?.od,
    wall: fitterWall ?? tableWall(dn, schedules.isNotEmpty
        ? ownSchedule : pipes.schedule(dn)),
  );
}

/// Cut length for [segment] measured according to [ref], or null when an
/// input [PrefabEngine] needs is not known. Which side gets which stop of
/// the pair follows [stopsForDimRef].
double? cutMmForSegment(PlannedSegment segment, DimRef ref) =>
    cutMmForStops(segment, stopsForDimRef(segment, ref));

/// Cut length for [segment] with the dimension stopping at [stops], or null
/// when an input [PrefabEngine] needs is not known.
///
/// Public because the screen calls it again after the fitter answers a
/// [ScanIssueCode.dimensionReferenceUnknown] gap: the plan itself never cuts
/// on a reference it cannot derive — a proposal is only preselected.
///
/// The project gap comes off once per butt weld. Socket clearance
/// is included in the axial take-out. Both paths use the same
/// [PrefabEngine.anchoredCutMm] the segment builder uses, with the stop of
/// each side given explicitly (`leftStop` / `rightStop`) so the engine never
/// has to guess which anchor was measured which way.
double? cutMmForStops(PlannedSegment segment, ScanStops stops) =>
    scanCutCalculation(segment, stops, segment.isoMm)?.cut;

/// Same anchors, rounding and weld count in the live photo editor and CUT.
({double start, double end, int gaps, double cut})? scanCutCalculation(
    PlannedSegment segment, ScanStops stops, double? iso) {
  if (iso == null || !iso.isFinite || iso <= 0) return null;
  if (segment.dnConflict != null || segment.missingRunDn) return null;
  if ((segment.start.socketWeld && stops.start != SideStop.centre) ||
      (segment.end.socketWeld && stops.end != SideStop.centre)) {
    return null;
  }
  if (!_validPipeBore(segment.diameterMm, segment.wallThicknessMm)) return null;
  if (segment.start.recheckMeasurement || segment.end.recheckMeasurement) {
    return null;
  }
  final a = _resolvedAnchors(segment, stops, iso);
  if (a == null) return null;
  final gaps = PrefabEngine.rootGapCount(
    startKind: segment.start.kind.code,
    endKind: segment.end.kind.code,
    startRef: _storedRefCode(segment.start, a.startStop),
    endRef: _storedRefCode(segment.end, a.endStop),
  );
  final cut = PrefabEngine.anchoredCutMm(
    isoMm: iso,
    startStop: a.startStop,
    startOffsetMm: a.startMm,
    endStop: a.endStop,
    endOffsetMm: a.endMm,
    gapMm: segment.gapMm,
    welds: gaps,
  );
  if (!cut.isFinite) return null;
  return (start: a.startMm, end: a.endMm, gaps: gaps, cut: cut);
}

/// Which side of [segment] gets which stop of [ref]'s pair.
///
/// Each end has a stop the drawing normally uses for it
/// ([ScanEndpoint.proposedStop]); the assignment that matches more of them
/// wins. So FTE between a valve and a weld-neck flange puts the END on the
/// flange (Y comes off) and the FACE on the valve — where the engine's
/// generic tie-break for two bodied ends would pick the longer valve body
/// and cut the pipe 153 mm short (DN100). Only a genuine tie falls back to
/// [PrefabEngine.resolveSideStops].
ScanStops stopsForDimRef(PlannedSegment segment, DimRef ref) {
  final (a, b) = _stopPairFor(ref);
  if (a == b) return ScanStops(a, b);
  final start = segment.start;
  final end = segment.end;
  // A body can only be deducted on the end that actually has it.
  final directFits = _validStops(start).contains(a) && _validStops(end).contains(b);
  final reverseFits = _validStops(start).contains(b) && _validStops(end).contains(a);
  if (directFits != reverseFits) return directFits ? ScanStops(a, b) : ScanStops(b, a);
  int score(SideStop s, SideStop e) =>
      (s == start.proposedStop ? 1 : 0) + (e == end.proposedStop ? 1 : 0);
  final direct = score(a, b);
  final swapped = score(b, a);
  if (direct != swapped) {
    return direct > swapped ? ScanStops(a, b) : ScanStops(b, a);
  }
  final r = PrefabEngine.resolveSideStops(
    ref: ref,
    leftCteMm: start.isAxial ? (start.takeoutMm ?? 0) : 0,
    rightCteMm: end.isAxial ? (end.takeoutMm ?? 0) : 0,
    leftPhysicalLenMm: start.isPhysical ? (start.bodyLengthMm ?? 0) : 0,
    rightPhysicalLenMm: end.isPhysical ? (end.bodyLengthMm ?? 0) : 0,
    leftIsPhysical: start.isPhysical,
    rightIsPhysical: end.isPhysical,
  );
  return r == null ? ScanStops(a, b) : ScanStops(r.left, r.right);
}

List<SideStop> _validStops(ScanEndpoint endpoint) {
  if (endpoint.socketWeld) return const [SideStop.centre];
  if (endpoint.isAxial) return const [SideStop.centre, SideStop.face];
  if (endpoint.isPhysical) return const [SideStop.face, SideStop.end];
  return const [SideStop.face];
}

/// Keep the proposal first. Enumerate both ends separately: the unordered
/// face/end reference alone loses one of the two ways to measure a spool
/// between bodies. Never offer a centre on a valve as a zero deduction.
List<ScanStops> referenceOptions(PlannedSegment segment) {
  // Keep the internal stop of an open end constant. It has no deduction
  // and changing it would offer two visually identical answers.
  List<SideStop> choices(ScanEndpoint e, SideStop proposed) =>
      e.isOpenEnd ? [proposed] : _validStops(e);
  return {
    segment.proposedStops,
    for (final start in choices(segment.start, segment.proposedStops.start))
      for (final end in choices(segment.end, segment.proposedStops.end))
        ScanStops(start, end),
  }.toList();
}

/// The stop [PrefabEngine] gives each side of [segment] under [stops], with
/// the length that stop takes off; null when an input it needs is not known.
///
/// Shared by [cutMmForStops] and [PlannedSegment.anchorColumns], so the
/// saved row describes exactly the arithmetic its cut came from.
({SideStop startStop, double startMm, SideStop endStop, double endMm})?
    _resolvedAnchors(PlannedSegment segment, ScanStops stops, double? iso) {
  if (iso == null || !iso.isFinite || iso <= 0) return null;

  // A resolved end contributes a genuine number for the stop (0 at a face);
  // an unresolved end, a missing take-out or a missing body contributes null
  // and stops the sum.
  final startMm = _roundOrNull(segment.start.deductionAt(stops.start));
  final endMm = _roundOrNull(segment.end.deductionAt(stops.end));
  if (startMm == null || endMm == null) return null;

  return (
    startStop: stops.start,
    startMm: startMm,
    endStop: stops.end,
    endMm: endMm,
  );
}

/// Deductions go into the row at 0.1 mm — the B16.11 socket take-outs are
/// tabulated to half a millimetre (A 22.5 + 1.6 clearance = 24.1), and the
/// B16.9 / B16.5 / B16.10 values are whole numbers, which this leaves alone.
double? _roundOrNull(double? v) =>
    v == null ? null : (v * 10).roundToDouble() / 10;

/// Display the same tenth of a millimetre as the saved endpoint offset.
String scanDeductionMm(double mm) => _mmText(_roundOrNull(mm)!);

/// Reference the two ends suggest, following normal isometric practice:
/// each end at its own [ScanEndpoint.proposedStop] — axial fittings at their
/// centreline, a weld-neck flange at its sealing face (through the body), a
/// valve at its face.
///
/// Ends with no body at all (an open pipe end, a weld, a support) contribute
/// nothing either way, so a run between them is plain centre-to-centre — the
/// case [PrefabEngine.needsDimRefPicker] says needs no question. Only a
/// proposal for the rest — see [PlannedSegment.proposedStops].
ScanStops _proposeStops(ScanEndpoint start, ScanEndpoint end) {
  if (!start.isPhysical && !end.isPhysical) {
    return const ScanStops(SideStop.centre, SideStop.centre);
  }
  return ScanStops(start.proposedStop, end.proposedStop);
}

/// ", kołnierz: −Y 76 mm" — what the proposal takes off a bodied end, so the
/// question names the number and not just a code. Empty when nothing does.
String _proposalNote(ScanEndpoint start, ScanEndpoint end, ScanStops stops,
    {required bool polish}) {
  final parts = <String>[];
  for (final (e, stop) in [(start, stops.start), (end, stops.end)]) {
    if (stop != SideStop.end || !e.isPhysical) continue;
    final body = e.bodyLengthMm;
    final what = e.isWeldNeckFlange
        ? (polish ? 'kołnierz' : 'flange')
        : (e.label ?? e.rawType ?? (polish ? 'element' : 'component'));
    if (body == null) {
      parts.add(polish
          ? '$what: brak długości w tabeli — podaj ją albo wybierz inne '
              'odniesienie'
          : '$what: no length in the tables — enter it or pick another '
              'reference');
    } else if (e.isWeldNeckFlange) {
      parts.add('$what: −Y ${body.toStringAsFixed(0)} mm');
    } else {
      parts.add('$what: −${body.toStringAsFixed(0)} mm');
    }
  }
  return parts.isEmpty ? '' : ', ${parts.join(', ')}';
}

/// Second line of an end on the review screen: what this end takes off the
/// dimension under the stops in effect (confirmed, else proposed), with the
/// table it came from. Never a bare number without saying where it came
/// from.
String endpointDeductionText(
  PlannedSegment segment, {
  required bool start,
  required bool polish,
}) {
  final e = start ? segment.start : segment.end;
  final effective = segment.stops ?? segment.proposedStops;
  final stop = start ? effective.start : effective.end;
  String t(String pl, String en) => polish ? pl : en;

  if (!e.isResolved) return t('nierozpoznane', 'unrecognised');
  if (e.isAxial) {
    final v = e.takeoutMm;
    if (v == null) return t('brak take-outu', 'no take-out');
    if (stop != SideStop.centre) {
      return t('wymiar do końca kształtki — nic nie odejmowane',
          'dimension to the fitting end — nothing deducted');
    }
    final mm = scanDeductionMm(v);
    final value = t('oś–czoło $mm mm', 'centre–face $mm mm');
    final note = e.fromFitter && e.pairedElbowRun != null
        ? t('pomiar dla obu stron', 'measured for both ports')
        : e.fromFitter
        ? t('wpisane przez montera', 'entered manually')
        : e.takeoutNote;
    return note == null ? value : '$value · $note';
  }
  if (e.isPhysical) {
    if (stop == SideStop.end) {
      final body = e.bodyLengthMm;
      if (body == null) {
        return t('przez korpus — brak długości w tabeli',
            'through the body — no length in the tables');
      }
      final mm = scanDeductionMm(body);
      final value = e.isWeldNeckFlange
          ? t('do przylgi: −Y $mm mm', 'to the sealing face: −Y $mm mm')
          : t('przez korpus: −$mm mm', 'through the body: −$mm mm');
      final note = e.fromFitter
          ? t('wpisane przez montera', 'entered manually')
          : e.bodyNote;
      return note == null ? value : '$value · $note';
    }
    return t('wymiar do czoła — nic nie odejmowane',
        'dimension to the face — nothing deducted');
  }
  if (e.componentId == null) return t('otwarty koniec', 'open end');
  return t('punkt odniesienia', 'reference point');
}

// ─────────────────────────────────────────────────────────────────────────
// Geometry checks (offsets, elbow angles, closure)
// ─────────────────────────────────────────────────────────────────────────

// Shared with the offset editor. Use the same outward vectors and tolerance
// as the cut gate, including runs read in reverse order.
({double bend, double expected, bool incomplete})? _elbowConflict(
  AiComponent c,
  String node,
  List<AiSegment> segs,
) {
  final type = normaliseScanType(c.type);
  final double expected;
  if (c.angleDeg != null && c.angleDeg! > 0 && c.angleDeg! <= 90) {
    expected = c.angleDeg!;
  } else if (type == 'elbow90' || type == 'elbow') {
    expected = 90;
  } else if (type == 'elbow45') {
    expected = 45;
  } else {
    return null;
  }
  final a = outwardAt(segs[0], node);
  final b = outwardAt(segs[1], node);
  if (a == null || b == null) return null;
  // Outward vectors 180° apart = straight through; bend = 180 − angle.
  final bend = 180 - bendAngleDeg(a, b);
  final incomplete = segs.any(scanIncompleteLeg);
  if (!incomplete &&
      (!bend.isFinite || (bend - expected).abs() <= kAngleToleranceDeg)) {
    return null;
  }
  return (bend: bend, expected: expected, incomplete: incomplete);
}

/// Preview only. Do not approve a cut or invent an angle for a missing ray.
Map<String, ({double bend, double expected})> scanOffsetConflicts(
  AiScanResult scan,
  AiSegment run,
  Map<String, double> projections,
) {
  if (skewLengthMm(projections) == null) return const {};
  final updated = run.copyWith(projections: projections);
  final conflicts = <String, ({double bend, double expected})>{};
  for (final node in {run.fromId, run.toId}) {
    if (node == null || node.isEmpty) continue;
    final elbow = scan.components.where((c) => c.id == node).singleOrNull;
    if (elbow == null) continue;
    final peer = scan.segments
        .where(
          (s) =>
              !s.auxiliary &&
              s.id != run.id &&
              (s.fromId == node || s.toId == node),
        )
        .singleOrNull;
    if (peer == null || peer.partialProjections.isNotEmpty) continue;
    final conflict = _elbowConflict(elbow, node, [updated, peer]);
    if (conflict == null || conflict.incomplete) continue;
    conflicts[node] = (bend: conflict.bend, expected: conflict.expected);
  }
  return conflicts;
}

/// Checks the drawing against itself in 3D:
///
///   * a run not along an axis is an offset — said out loud, with its
///     projections, so the fitter knows the length is a skew length;
///   * the bend at every elbow, from the directions of its two runs, must be
///     the elbow's angle — a "45°" elbow in a 38° offset would take the
///     wrong take-out, so both runs are blocked until the fitter types the
///     take-out himself;
///   * the chain of runs placed end to end must close: against itself (a
///     loop), against the overall dimensions and against the elevation
///     marks — a mismatch is a warning with both numbers.
///
/// Positions are taken at the points the dimensions run between (work
/// points for centreline dimensions), so a chain dimensioned to faces can
/// be off by a body length: the closure checks warn, never block.
List<ScanIssue> _checkGeometry({
  required AiScanResult scan,
  required List<AiSegment> segments,
  required Map<String, AiComponent> components,
  required List<PlannedSegment> planned,
}) {
  final out = <ScanIssue>[];
  final plannedById = {for (final p in planned) p.sourceId: p};

  // ── Offsets ──────────────────────────────────────────────────────────
  for (final s in segments) {
    final v = segmentVector(s);
    if (v == null || v.isAxial) continue;
    final p = plannedById[s.id];
    final rolling = [v.x, v.y, v.z].where((c) => c.abs() > 1e-6).length == 3;
    final kindPl = rolling ? 'rolling offset (skos w dwóch płaszczyznach)' : 'offset';
    final kindEn = rolling ? 'rolling offset' : 'offset';
    final len = p?.isoMm;
    out.add(ScanIssue(
      code: ScanIssueCode.offsetInRoute,
      blocking: false,
      segmentId: s.id,
      pl: 'Odcinek ${p?.label ?? s.id} to $kindPl'
          '${len == null ? '' : ' — długość skośna ${_mmText(len)} mm'}'
          '${s.projections.isEmpty ? '' : ' (rzuty: ${_projText(s.projections)})'}.',
      en: 'Run ${p?.label ?? s.id} is a $kindEn'
          '${len == null ? '' : ' — travel ${_mmText(len)} mm'}'
          '${s.projections.isEmpty ? '' : ' (projections: ${_projText(s.projections)})'}.',
    ));
  }

  // ── Elbow angles ─────────────────────────────────────────────────────
  final incident = <String, List<AiSegment>>{};
  for (final s in segments) {
    for (final id in {s.fromId, s.toId}) {
      if (id == null || id.isEmpty) continue;
      (incident[id] ??= []).add(s);
    }
  }
  incident.forEach((node, segs) {
    final c = components[node];
    if (c == null || segs.length != 2) return;
    final conflict = _elbowConflict(c,node,segs);
    if (conflict == null) return;
    final (:bend,:expected,:incomplete) = conflict;
    for (final s in segs) {
      final p = plannedById[s.id];
      final end = p == null
          ? null
          : (p.start.componentId == node ? p.start : p.end);
      if (end?.fromFitter == true) continue;
      out.add(ScanIssue(
        code: ScanIssueCode.elbowAngleMismatch,
        blocking: true,
        segmentId: s.id,
        componentId: node,
        pl: incomplete
            ? 'Kolano ${c.label ?? node} · jeden rzut nie wystarcza do sprawdzenia kąta. Porównaj oba odcinki z rysunkiem.'
            : 'Kolano ${c.label ?? node}: kierunki odcinków dają łuk '
            '${bend.toStringAsFixed(1)}°, a kolano ma ${_mmText(expected)}° — '
            'take-out byłby zły. Sprawdź rysunek albo wpisz take-out kolana.',
        en: incomplete
            ? 'Elbow ${c.label ?? node} · one projection cannot verify the angle. Check both runs on the drawing.'
            : 'Elbow ${c.label ?? node}: the run directions bend '
            '${bend.toStringAsFixed(1)}° but the elbow is '
            '${_mmText(expected)}° — its take-out would be wrong. Check the '
            'drawing or enter the elbow take-out.',
      ));
    }
  });

  // ── Closure ──────────────────────────────────────────────────────────
  // Place the points the runs join, run by run, from the first one.
  final pos = <String, Vec3>{};
  final cluster = <String, int>{};
  final placed = <AiSegment>[];
  for (final s in segments) {
    final v = scanRunDisplacement(s, isoMm: plannedById[s.id]?.isoMm);
    if (v != null && s.fromId != null && s.toId != null) placed.add(s);
  }
  var clusters = 0;
  final loopReported = <String>{};
  for (final seed in placed) {
    if (pos.containsKey(seed.fromId)) continue;
    pos[seed.fromId!] = Vec3.zero;
    cluster[seed.fromId!] = clusters;
    final todo = [seed.fromId!];
    while (todo.isNotEmpty) {
      final node = todo.removeLast();
      for (final s in placed) {
        final v = scanRunDisplacement(s, isoMm: plannedById[s.id]?.isoMm)!;
        String? other;
        Vec3? at;
        if (s.fromId == node) {
          other = s.toId;
          at = pos[node]! + v;
        } else if (s.toId == node) {
          other = s.fromId;
          at = pos[node]! - v;
        }
        if (other == null || at == null) continue;
        final known = pos[other];
        if (known == null) {
          pos[other] = at;
          cluster[other] = clusters;
          todo.add(other);
        } else if ((known - at).length > kClosureToleranceMm &&
            loopReported.add(s.id)) {
          out.add(ScanIssue(
            code: ScanIssueCode.closureMismatch,
            blocking: false,
            segmentId: s.id,
            pl: 'Pętla wymiarów nie zamyka się przy odcinku '
                '${plannedById[s.id]?.label ?? s.id}: rozbieżność '
                '${_mmText((known - at).length)} mm — sprawdź wymiary pętli.',
            en: 'The dimension loop does not close at run '
                '${plannedById[s.id]?.label ?? s.id}: off by '
                '${_mmText((known - at).length)} mm — check the loop.',
          ));
        }
      }
    }
    clusters++;
  }

  for (final d in scan.overallDimensions) {
    final a = pos[d.fromId];
    final b = pos[d.toId];
    final value = d.valueMm;
    if (a == null || b == null || value == null) continue;
    if (cluster[d.fromId] != cluster[d.toId]) continue;
    final diff = b - a;
    final measured = d.axis == null ? diff.length : diff.along(d.axis!)?.abs();
    if (measured == null) continue;
    if ((measured - value).abs() <= kClosureToleranceMm) continue;
    out.add(ScanIssue(
      code: ScanIssueCode.closureMismatch,
      blocking: false,
      pl: 'Wymiar całkowity ${d.raw ?? _mmText(value)} (${d.fromId} → '
          '${d.toId}${d.axis == null ? '' : ', oś ${d.axis}'}) ≠ suma '
          'wymiarów odcinków ${_mmText(measured)} mm — różnica '
          '${_mmText((measured - value).abs())} mm. Sprawdź łańcuch wymiarów.',
      en: 'Overall dimension ${d.raw ?? _mmText(value)} (${d.fromId} → '
          '${d.toId}${d.axis == null ? '' : ', axis ${d.axis}'}) ≠ sum of the '
          'runs ${_mmText(measured)} mm — off by '
          '${_mmText((measured - value).abs())} mm. Check the chain.',
    ));
  }

  final elevations = <(String, double)>[
    for (final e in scan.elevationPoints)
      if (pos.containsKey(e.atId) &&
          (e.elevationMm ?? parseElevationMm(e.value)) != null)
        (e.atId, e.elevationMm ?? parseElevationMm(e.value)!),
  ];
  for (var i = 1; i < elevations.length; i++) {
    final (a, elA) = elevations[0];
    final (b, elB) = elevations[i];
    if (cluster[a] != cluster[b]) continue;
    final dz = pos[b]!.z - pos[a]!.z;
    final dEl = elB - elA;
    if ((dz - dEl).abs() <= kClosureToleranceMm) continue;
    out.add(ScanIssue(
      code: ScanIssueCode.closureMismatch,
      blocking: false,
      componentId: b,
      pl: 'Rzędne: $a → $b różnią się o ${_mmText(dEl)} mm, a wymiary '
          'pionowe odcinków dają ${_mmText(dz)} mm. Sprawdź wymiary pionowe '
          'i rzędne EL.',
      en: 'Elevations: $a → $b differ by ${_mmText(dEl)} mm, the vertical '
          'runs add up to ${_mmText(dz)} mm. Check the vertical dimensions '
          'and the EL marks.',
    ));
  }
  return out;
}

/// A length correction cannot resolve a missing or contradictory bearing.
/// Require independent, collinear directions with the same sense of travel.
bool scanTravelAligned(AiSegment s) {
  final legs = projectionVector(s.projections);
  final bearing = directionVector(s.direction);
  if (legs == null || legs.isAxial || bearing == null) return false;
  final axis = legs.unit;
  return axis != null && (axis - bearing).length < 1e-6;
}

/// A single printed leg may repeat an axial length. It cannot define a
/// skew, replace a missing dimension or contradict the known bearing.
/// Confirming both direction and travel in ScanDirections removes the leg
/// from the reviewed copy, leaving the original evidence intact.
bool scanIncompleteLeg(AiSegment s) {
  if (s.projections.length != 1) return false;
  final leg = projectionVector(s.projections);
  final mm = scanDimensionMm(s);
  if (leg == null || mm == null || (leg.length - mm).abs() > .001) return true;
  final bearing = directionVector(s.direction);
  return bearing != null && (leg.unit! - bearing).length > 1e-6;
}

/// Shared by the closure check and preview. Preserve the printed projections
/// for comparison, even when the fitter explicitly confirms a different
/// travel on the same axis. Do not rescale an unconfirmed OCR result.
Vec3? scanRunDisplacement(AiSegment s, {double? isoMm}) {
  if (scanIncompleteLeg(s)) return null;
  if (s.partialProjections.isNotEmpty && !s.userConfirmed) return null;
  final legs = projectionVector(s.projections);
  final length = isoMm ?? scanDimensionMm(s);
  if (legs != null) {
    if (!s.userConfirmed || length == null || length != s.dimensionMm ||
        !length.isFinite || length <= 0 || !scanTravelAligned(s)) {
      return legs;
    }
    return legs.unit! * length;
  }
  final dir = directionVector(s.direction);
  if (dir == null || length == null || !length.isFinite || length <= 0) {
    return null;
  }
  return dir * length;
}

String _projText(Map<String, double> projections) => projections.entries
    .map((e) => '${e.key} ${_mmText(e.value)}')
    .join(', ');

// ─────────────────────────────────────────────────────────────────────────
// Endpoints
// ─────────────────────────────────────────────────────────────────────────

/// AI type strings mapped onto the tool names [ComponentClassification]
/// understands. Keys are normalised (lower case, alphanumerics only).
///
/// A bare `valve` is deliberately absent — it is routed through
/// [_valveToolName] because it tells us the behaviour but not the
/// face-to-face length.
const Map<String, String> _typeAliases = {
  'elbow90': 'elbow90',
  'elbow45': 'elbow45',
  'elbow': 'elbow90',
  'tee': 'tee',
  'reducingtee': 'tee',
  'redtee': 'tee',
  'olet': 'olet',
  'weldolet': 'olet',
  'sockolet': 'olet',
  'thredolet': 'olet',
  'threadolet': 'olet',
  'elbolet': 'olet',
  'latrolet': 'olet',
  'nipolet': 'olet',
  'reducer': 'reducer',
  'concentricreducer': 'reducer',
  'eccentricreducer': 'reducer',
  'flange': 'flange',
  'blindflange': 'blindFlange',
  'blind': 'blindFlange',
  'cap': 'cap',
  'weld': 'weld',
  'fieldweld': 'fieldWeld',
  'support': 'support',
  'instrument': 'instrument',
  'spoolbreak': 'spoolBreak',
  'northarrow': 'northArrow',
  'flowarrow': 'flowArrow',
  'text': 'text',
  'gatevalve': 'gateValve',
  'ballvalve': 'ballValve',
  'checkvalve': 'checkValve',
  'globevalve': 'globeValve',
  'butterflyvalve': 'butterflyValve',
};

String _normaliseType(String raw) => normaliseScanType(raw);

/// Tool name ([ComponentClassification] vocabulary) of a scanned component,
/// or null when the type is not one the planner knows. Public for the
/// outputs (BOM comparison, weld map).
String? scanToolName(AiComponent c) {
  final n = _normaliseType(c.type);
  final tool = _typeAliases[n];
  if (tool == 'flange' && c.flangeType == 'BL') return 'blindFlange';
  if (n.endsWith('valve')) return _valveToolName(c).tool;
  return tool;
}

/// A size callout read into a DN — the planner's own parser, public for the
/// outputs. Null when ambiguous (a bare number on an unknown notation).
int? scanSizeToDn(String? raw, String sizeNotation) =>
    _parseSizeToDn(raw, sizeNotation);

/// Sizes of a size-changing fitting, large first (printed, else from its
/// label). Public for the outputs.
(int?, int?) scanComponentSizes(AiComponent c, String sizeNotation) =>
    _componentSizes(c, sizeNotation);

/// End connection code (`BW` / `SW` / `THD` / `FL`) of a component.
String scanEndType(AiComponent c) => _endTypeOf(c);

/// Whether a flange is slip-on-like (SO / SW / LJ / threaded).
bool scanIsSlipOnFlange(AiComponent c) => _isSlipOnLike(c);

/// Tool name for a valve, from its subtype when the model gave one.
///
/// Every valve body behaves the same way geometrically
/// ([ComponentBehaviour.physicalLength]); the subtype only decides which
/// face-to-face table applies. So an unknown subtype still classifies — via
/// `gateValve`, chosen purely as a representative of the group — but it gets
/// no dimension out of the catalogue and raises a warning.
_ValveTool _valveToolName(AiComponent valve) {
  const unknown = _ValveTool('gateValve', false);
  String? exact(String raw) {
    // The usual normaliser drops question marks and slashes. Preserve
    // uncertainty instead of turning "globe?" or "ball / gate" into a size.
    if (!RegExp(r'^[A-Za-z _-]+$').hasMatch(raw.trim())) return null;
    final type = _normaliseType(raw);
    final key = type.endsWith('valve') ? type : '${type}valve';
    return _typeAliases[key];
  }

  final declared = exact(valve.type);
  final subtype = valve.valveType?.trim();
  if (subtype == null || subtype.isEmpty) {
    return declared == null ? unknown : _ValveTool(declared, true);
  }
  final specified = exact(subtype);
  if (specified == null || (declared != null && declared != specified)) {
    return unknown;
  }
  return _ValveTool(specified, true);
}

class _ValveTool {
  final String tool;
  final bool subtypeKnown;
  const _ValveTool(this.tool, this.subtypeKnown);
}

/// What one end of one run knows about its surroundings.
class _EndCtx {
  /// DN of the run this end belongs to.
  final int? dn;

  /// Role of the run at a tee / olet.
  final PortRole? role;

  /// Tee / olet: the run (header) size; reducer: its large end.
  final int? runDn;

  /// Tee / olet: the branch (outlet) size.
  final int? branchDn;

  /// Take-out / body length the fitter typed in for this end.
  final double? fitterMm;

  final bool recheckMeasurement;

  final String? pairedElbowRun;
  final bool conflictingMeasurement;

  const _EndCtx({
    this.pairedElbowRun,
    this.conflictingMeasurement = false,
    this.recheckMeasurement = false,
    this.dn,
    this.role,
    this.runDn,
    this.branchDn,
    this.fitterMm,
  });
}

ScanEndpoint _endpoint(
  String? componentId, {
  required AiScanResult scan,
  required Map<String, AiComponent> components,
  required _EndCtx ctx,
  required String? pipeClass,
  required String segmentId,
  required List<ScanIssue> warnings,
  required Set<String> assumedLongRadius,
  required Set<String> reducersSeen,
}) {
  // Open end — the spool simply stops here. Nothing is fitted, so it
  // contributes nothing, and that zero is a fact rather than a guess.
  if (componentId == null || componentId.isEmpty) return ScanEndpoint.openEnd;

  final component = components[componentId];
  if (component == null) {
    final openName = scan.openEndName(componentId);
    warnings.add(ScanIssue(
      code: ScanIssueCode.unresolvedComponentRef,
      blocking: false,
      segmentId: segmentId,
      componentId: componentId,
      pl: openName != null
          ? 'Sprawdź na rysunku, czy koniec $openName jest otwarty.'
          : 'Segment $segmentId wskazuje na komponent "$componentId", którego '
          'nie ma na liście — przerwana trasa.',
      en: openName != null
          ? 'Check the drawing to see if end $openName is open.'
          : 'Segment $segmentId points at component "$componentId", which is '
          'not in the scan — broken route.',
    ));
    return ScanEndpoint(
      componentId: componentId,
      kind: ScanEndKind.logical,
      isResolved: false,
    );
  }

  final normalised = _normaliseType(component.type);
  String? tool = _typeAliases[normalised];
  var subtypeKnown = true;
  if (normalised.endsWith('valve')) {
    final v = _valveToolName(component);
    tool = v.tool;
    subtypeKnown = v.subtypeKnown;
  }
  // A flange read as "blind" by its type letters is a blind flange.
  if (tool == 'flange' && component.flangeType == 'BL') tool = 'blindFlange';

  ComponentBehaviour? behaviour;
  if (tool != null) {
    try {
      behaviour = ComponentClassification.behaviourOfToolName(tool);
    } on ArgumentError {
      // The alias table and ComponentClassification drifted apart. Fail the
      // way an unreadable type does rather than inventing a behaviour.
      behaviour = null;
    }
  }

  if (behaviour == null) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.unknownComponentType,
      blocking: false,
      segmentId: segmentId,
      componentId: componentId,
      pl: 'Nieznany typ komponentu "${component.type}" — potraktowany jako '
          'punkt odniesienia, potwierdź co to jest.',
      en: 'Unknown component type "${component.type}" — treated as a '
          'reference point only; confirm what it is.',
    ));
    return ScanEndpoint(
      componentId: componentId,
      rawType: component.type,
      label: component.label,
      kind: ScanEndKind.logical,
      isResolved: false,
    );
  }

  if (!subtypeKnown && ctx.fitterMm == null) {
    warnings.add(ScanIssue(
      code: ScanIssueCode.valveTypeUnknown,
      blocking: false,
      segmentId: segmentId,
      componentId: componentId,
      pl: 'Zawór bez określonego typu — wpisz jego długość zabudowy '
          '(czoło–czoło) ręcznie.',
      en: 'Valve with no stated type — enter its face-to-face length by hand.',
    ));
  }

  if (tool == 'reducer' && reducersSeen.add(componentId)) {
    final large = ctx.runDn;
    warnings.add(ScanIssue(
      code: ScanIssueCode.reducerChangesDiameter,
      blocking: false,
      componentId: componentId,
      pl: 'Redukcja $componentId${large == null ? '' : ' (większy koniec DN$large)'}. '
          'Sprawdź DN po obu stronach.',
      en: 'Reducer $componentId${large == null ? '' : ' (large end DN$large)'}. '
          'Check the DN on both sides.',
    ));
  }

  if (tool == 'elbow90' || tool == 'elbow45') {
    final a = component.angleDeg;
    final nominal = tool == 'elbow90' ? 90.0 : 45.0;
    if (a != null && (a - nominal).abs() > kAngleToleranceDeg && a > 0 && a < 90) {
      warnings.add(ScanIssue(
        code: ScanIssueCode.cutElbow,
        blocking: false,
        segmentId: segmentId,
        componentId: componentId,
        pl: 'Kolano ${component.label ?? componentId} pod kątem '
            '${a.toStringAsFixed(0)}° — take-out z segmentu kolana 90° '
            '(ASME B16.9 §6.2.4: A × tan(θ/2)); sprawdź, czy to kolano cięte.',
        en: 'Elbow ${component.label ?? componentId} at '
            '${a.toStringAsFixed(0)}° — take-out from a segment of a 90° '
            'elbow (ASME B16.9 §6.2.4: A × tan(θ/2)); check it is a cut elbow.',
      ));
    }
  }

  final ScanEndKind kind;
  if (behaviour.isAxial) {
    kind = ScanEndKind.axial;
  } else if (behaviour.hasPhysicalBody) {
    kind = ScanEndKind.nonAxial;
  } else {
    kind = ScanEndKind.logical;
  }

  double? takeoutMm;
  String? takeoutNote;
  String? missingPl;
  String? missingEn;
  var fromFitter = false;
  if (kind == ScanEndKind.axial) {
    if (ctx.recheckMeasurement) {
      takeoutMm = null;
    } else if (ctx.fitterMm != null) {
      takeoutMm = ctx.fitterMm;
      takeoutNote = 'wpisane przez montera';
      fromFitter = true;
    } else {
      final t = _axialTakeout(
        tool!,
        ctx,
        component,
        assumedLongRadius: assumedLongRadius,
      );
      takeoutMm = t.mm;
      takeoutNote = t.note;
      missingPl = t.missingPl;
      missingEn = t.missingEn;
    }
  } else {
    // A face or a zero-length marker adds nothing to the dimensioned span.
    takeoutMm = 0;
  }

  // A valve of unknown type gets NO face-to-face: the group's behaviour is
  // the same for all of them, but a gate valve's body is not a check
  // valve's, and borrowing one for the other is exactly the invented number
  // this layer exists to prevent.
  _Takeout? body;
  if (behaviour.hasPhysicalBody && !ctx.recheckMeasurement) {
    if (ctx.fitterMm != null) {
      body = _Takeout(ctx.fitterMm!, 'wpisane przez montera');
      fromFitter = true;
    } else if (subtypeKnown) {
      body = _bodyLength(
        tool!,
        tool == 'reducer' ? ctx.runDn : ctx.dn,
        component.rating ?? pipeClass,
        component: component,
      );
    }
  }

  final SideStop proposedStop;
  if (kind == ScanEndKind.axial) {
    proposedStop = SideStop.centre;
  } else if (tool == 'flange' && !_isSlipOnLike(component)) {
    // The isometric dimension to a flange runs to its sealing face — through
    // the weld-neck hub, whose length Y the pipe does NOT get (the segment
    // builder defaults a flange to FACE_FAR for the same reason).
    proposedStop = SideStop.end;
  } else {
    proposedStop = SideStop.face;
  }

  return ScanEndpoint(
    componentId: componentId,
    rawType: component.type,
    label: component.label,
    kind: kind,
    behaviour: behaviour,
    tool: tool,
    takeoutMm: takeoutMm,
    bodyLengthMm: behaviour.hasPhysicalBody
        ? body?.mm
        : (kind == ScanEndKind.logical ? 0 : null),
    takeoutNote: takeoutNote,
    bodyNote: behaviour.hasPhysicalBody ? body?.note : null,
    proposedStop: proposedStop,
    role: ctx.role,
    socketWeld: kind == ScanEndKind.axial &&
        (tool == 'elbow90' || tool == 'elbow45' || tool == 'tee') &&
        _endTypeOf(component) == 'SW',
    missingPl: missingPl,
    missingEn: missingEn,
    fromFitter: fromFitter,
    recheckMeasurement: ctx.recheckMeasurement,
    pairedElbowRun: ctx.pairedElbowRun,
    conflictingMeasurement: ctx.conflictingMeasurement,
    valveTypeUnknown: !subtypeKnown,
    flangeTypeAssumed: tool == 'flange' &&
        proposedStop == SideStop.end &&
        !_isWeldNeckMarked(component),
  );
}

/// A flange the drawing itself calls a weld neck: `flangeType` WN, or WN /
/// WELD NECK in its label or type.
bool _isWeldNeckMarked(AiComponent component) {
  final t = component.flangeType;
  if (t != null) return t == 'WN';
  final marking = '${component.label ?? ''} ${component.type}'.toUpperCase();
  return RegExp(r'\bWN\b|WELD[\s-]*NECK|\bW\.N\.').hasMatch(marking);
}

class _Takeout {
  final double mm;
  final String note;
  const _Takeout(this.mm, this.note);
}

/// A take-out, or why there is none.
class _AxialTakeout {
  final double? mm;
  final String? note;
  final String? missingPl;
  final String? missingEn;
  const _AxialTakeout.value(double this.mm, String this.note)
      : missingPl = null,
        missingEn = null;
  const _AxialTakeout.missing([this.missingPl, this.missingEn])
      : mm = null,
        note = null;
}

/// End connection of a fitting: `BW`, `SW`, `THD` or `FL` — printed, else
/// from its marking.
String _endTypeOf(AiComponent c) {
  final e = c.endType?.trim().toUpperCase();
  if (e != null && e.isNotEmpty) {
    if (e.startsWith('SW') || e.contains('SOCKET')) return 'SW';
    if (e.startsWith('TH') || e == 'NPT' || e.startsWith('SCR')) return 'THD';
    if (e.startsWith('FL')) return 'FL';
    return 'BW';
  }
  final m = '${c.label ?? ''} ${c.type}'.toUpperCase();
  if (RegExp(r'\bSW\b|SOCKET|\bS\.W\.').hasMatch(m)) return 'SW';
  if (RegExp(r'\b(THD|THRD|NPT|SCRD|SCREWED|THREADED)\b').hasMatch(m)) {
    return 'THD';
  }
  return 'BW';
}

/// Pressure class of a forged (SW / threaded) fitting: 3000 / 6000 / 9000,
/// printed or in its marking; null when not stated.
int? _forgedClassOf(AiComponent c) {
  final text = '${c.rating ?? ''} ${c.label ?? ''}';
  final m = RegExp(r'(?<!\d)(3000|6000|9000)(?!\d)').firstMatch(text);
  return m == null ? null : int.parse(m.group(1)!);
}

String _n1(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// Centre-to-end for an axial fitting, from the ASME tables the app ships.
/// Never a filler number: when the size, the class or the table entry is
/// not known, the result says why and the cut stays blocked.
_AxialTakeout _axialTakeout(
  String tool,
  _EndCtx ctx,
  AiComponent component, {
  required Set<String> assumedLongRadius,
}) {
  final dn = ctx.dn;
  final endType = _endTypeOf(component);

  if (tool == 'olet') {
    return const _AxialTakeout.missing(
      'wysokość oletu zależy od producenta (MSS SP-97 jej nie normuje) — '
          'wpisz odległość od osi rury głównej do końca oletu.',
      'the height of an olet is the manufacturer\'s (MSS SP-97 does not '
          'standardise it) — enter the distance from the header centreline to the end of the olet.',
    );
  }
  if (endType == 'THD') {
    return const _AxialTakeout.missing(
      'połączenie gwintowane — wkręcenie rury zależy od gwintu i momentu, '
          'tabela tego nie poda. Wpisz take-out (oś → koniec rury).',
      'threaded joint — thread engagement depends on the thread and the '
          'make-up, no table gives it. Enter the take-out (centre → pipe end).',
    );
  }

  if (endType == 'SW' && (tool == 'elbow90' || tool == 'elbow45' || tool == 'tee')) {
    final size = tool == 'tee' ? (ctx.runDn ?? dn) : dn;
    if (size == null) return const _AxialTakeout.missing();
    final is45 = tool == 'elbow45';
    final t3000 = is45
        ? TakeoutCatalog.socketWeld45C3000[size]
        : TakeoutCatalog.socketWeld90A3000[size];
    final t6000 = is45
        ? TakeoutCatalog.socketWeld45C6000[size]
        : TakeoutCatalog.socketWeld90A6000[size];
    final cls = _forgedClassOf(component);
    final a = cls == 3000 ? t3000 : (cls == 6000 ? t6000 : null);
    const gapMm = TakeoutCatalog.socketWeldGapMm;
    if (a == null) {
      final known = [
        if (t3000 != null) 'kl. 3000: ${_n1(t3000 + gapMm)} mm',
        if (t6000 != null) 'kl. 6000: ${_n1(t6000 + gapMm)} mm',
      ].join(', ');
      final knownEn = known.replaceAll('kl.', 'Cl.');
      return _AxialTakeout.missing(
        cls == null
            ? 'kształtka SW bez klasy na rysunku — ASME B16.11 (A + luz '
                '1,6 mm): $known. Wpisz take-out dla swojej klasy.'
            : 'kształtka SW kl. $cls DN$size — brak w tabeli B16.11 tej '
                'aplikacji. Wpisz take-out.',
        cls == null
            ? 'socket-weld fitting with no class on the drawing — ASME B16.11 '
                '(A + 1.6 mm clearance): $knownEn. Enter the take-out for '
                'your class.'
            : 'socket-weld fitting Cl.$cls DN$size — not in this app\'s '
                'B16.11 table. Enter the take-out.',
      );
    }
    final letter = is45 ? 'C' : 'A';
    return _AxialTakeout.value(
      a + gapMm,
      'ASME B16.11 kl.$cls · SW · $letter ${_n1(a)} + luz ${_n1(gapMm)} · '
          'DN$size',
    );
  }

  if (dn == null) return const _AxialTakeout.missing();
  switch (tool) {
    case 'elbow90':
    case 'elbow45':
      final marking = ScanElbowMarking(component.label ?? '');
      final isShort = marking.short;
      final referenceAngle = component.angleDeg ?? (tool == 'elbow90' ? 90.0 : 45.0);
      if (marking.ambiguousRadius ||
          (tool == 'elbow45' && isShort) ||
          marking.angles.any((a) => (a - referenceAngle).abs() > kAngleToleranceDeg)) {
        return const _AxialTakeout.missing(
          'sprawdź kąt i promień kolana, wpisz wymiar od osi do czoła z karty elementu',
          'check the elbow angle and radius and enter the centre-to-end dimension from the fitting sheet',
        );
      }
      final angle = component.angleDeg;
      final nominal = tool == 'elbow90' ? 90.0 : 45.0;
      if (angle != null &&
          angle > 0 &&
          angle < 90 &&
          (angle - nominal).abs() > kAngleToleranceDeg) {
        final r = b169ElbowTakeout(
          dn: dn,
          type: isShort ? ElbowRadiusType.short1D : ElbowRadiusType.long15D,
          angleDeg: angle,
        );
        if (r == null) return const _AxialTakeout.missing();
        return _AxialTakeout.value(
          (r.mm * 10).roundToDouble() / 10,
          'ASME B16.9 §6.2.4 · ${isShort ? 'SR' : 'LR'} A ${r.a90Mm} × '
              'tan(${_n1(angle)}°/2) · DN$dn',
        );
      }
      if (tool == 'elbow45') {
        final v = TakeoutCatalog.elbow45LR[dn];
        return v == null
            ? const _AxialTakeout.missing()
            : _AxialTakeout.value(
                v.toDouble(), 'ASME B16.9 · 45° LR · DN$dn');
      }
      if (isShort) {
        final sr = TakeoutCatalog.elbow90SR[dn];
        return sr == null
            ? const _AxialTakeout.missing()
            : _AxialTakeout.value(
                sr.toDouble(), 'ASME B16.9 tab. 6.1-4 · 90° SR · DN$dn');
      }
      final lr = TakeoutCatalog.elbow90LR[dn];
      if (lr == null) return const _AxialTakeout.missing();
      // Long radius is the process-piping default, but it IS a default — the
      // plan says so out loud instead of hiding it.
      if (!marking.long) assumedLongRadius.add(component.id);
      return _AxialTakeout.value(lr.toDouble(), 'ASME B16.9 · 90° LR · DN$dn');
    case 'tee':
      final run = ctx.runDn ?? dn;
      final branch = ctx.branchDn;
      if (ctx.role == PortRole.branch && branch != null && branch != run) {
        final m = TakeoutCatalog.reducingTeeOutletM[run]?[branch];
        if (m == null) {
          return _AxialTakeout.missing(
            'trójnik redukcyjny DN$run×$branch — brak wymiaru M w tabeli '
                'ASME B16.9 tej aplikacji. Wpisz take-out odgałęzienia '
                '(oś przelotu → koniec odgałęzienia).',
            'reducing tee DN$run×$branch — no M in this app\'s ASME B16.9 '
                'table. Enter the branch take-out (run centreline → branch '
                'end).',
          );
        }
        return _AxialTakeout.value(m.toDouble(),
            'ASME B16.9 tab. 6.1-7 · trójnik red. M · DN$run×$branch');
      }
      final v = TakeoutCatalog.tee[run];
      return v == null
          ? const _AxialTakeout.missing()
          : _AxialTakeout.value(v.toDouble(), 'ASME B16.9 · tee · DN$run');
    default:
      return const _AxialTakeout.missing();
  }
}

/// Slip-on / socket / lap / threaded flanges swallow the pipe: their
/// set-back is not a catalogue length and their sealing face is not where a
/// weld-neck's Y would put it.
bool _isSlipOnLike(AiComponent component) {
  final t = component.flangeType;
  if (t != null) {
    return t == 'SO' || t == 'SW' || t == 'LJ' || t == 'THD' || t == 'TH';
  }
  final marking = '${component.label ?? ''} ${component.type}'.toUpperCase();
  return RegExp(r'\b(SO|SW|LJ|THD|THRD)\b|SLIP|SOCKET|LAP|THREAD')
      .hasMatch(marking);
}

/// Body length along the run, only where a standard gives one unambiguously.
///
/// Flanges and valves are listed per pressure class, so they resolve only
/// when the component or the title block actually says Class 150 — guessing
/// a class would change the cut by tens of millimetres.
_Takeout? _bodyLength(String tool, int? dn, String? pipeClass,
    {AiComponent? component}) {
  if (dn == null) return null;
  final is150 = _isClass150(pipeClass);
  _Takeout? pick(Map<int, int> table, String note) {
    final v = table[dn];
    return v == null ? null : _Takeout(v.toDouble(), '$note · DN$dn');
  }

  switch (tool) {
    case 'reducer':
      return pick(TakeoutCatalog.reducer, 'ASME B16.9 · H');
    case 'cap':
      return pick(TakeoutCatalog.cap, 'ASME B16.9 · E');
    case 'flange':
      if (!is150) return null;
      // A weld-neck's body is Y (face to hub end, DN100: 76 mm) — NOT the
      // disc thickness C (24 mm) this used to borrow, which left the pipe
      // ~52 mm long whenever the dimension ran through the flange.
      // Slip-on / socket / lap / threaded flanges swallow the pipe: the
      // set-back is not a catalogue length, so no number is invented and the
      // end stays an explicit gap for the fitter.
      if (component != null && _isSlipOnLike(component)) return null;
      return pick(TakeoutCatalog.flangeWN150Y, 'ASME B16.5 Cl.150 · WN Y');
    case 'blindFlange':
      return is150
          ? pick(TakeoutCatalog.flangeThickness150C, 'ASME B16.5 Cl.150 · C')
          : null;
    case 'globeValve':
      return is150
          ? pick(TakeoutCatalog.globeValve150, 'ASME B16.10 Cl.150 · globe')
          : null;
    case 'gateValve':
      return is150
          ? pick(TakeoutCatalog.gateValve150, 'ASME B16.10 Cl.150 · gate')
          : null;
    case 'ballValve':
      return is150
          ? pick(TakeoutCatalog.ballValve150, 'ASME B16.10 Cl.150 · ball')
          : null;
    case 'checkValve':
      return is150
          ? pick(TakeoutCatalog.checkValve150, 'ASME B16.10 Cl.150 · check')
          : null;
    default:
      return null;
  }
}

/// Drawings write the class as `150`, `150#`, `CL150`, `ANSI 150` — so the
/// digits are bounded by other digits, not by word boundaries (`\b150\b`
/// never fires inside `CL150`). Any other class present means this is not a
/// Class 150 line.
bool _isClass150(String? pipeClass) {
  if (pipeClass == null) return false;
  final t = pipeClass.toUpperCase();
  if (RegExp(r'(?<!\d)(300|400|600|900|1500|2500)(?!\d)').hasMatch(t)) {
    return false;
  }
  // A nominal size, a metric pressure or a line identifier containing
  // "150" is not evidence for the Class 150 take-out tables.
  if (RegExp(r'\bPN[ .-]*\d|\b150\s*(?:BAR|PSI|KPA|MPA)\b').hasMatch(t)) {
    return false;
  }
  return t.trim() == '150' ||
      RegExp(r'(?:\b(?:CL(?:ASS)?|ANSI|ASME)[ .:-]*|#\s*)150(?![\d.])')
          .hasMatch(t) ||
      RegExp(r'(?<![A-Z0-9.])150\s*(?:#|LBS?\b)').hasMatch(t);
}

// ─────────────────────────────────────────────────────────────────────────
// Project header inference
// ─────────────────────────────────────────────────────────────────────────

/// Drawing material for comparison only. Never change quote rates from
/// inferred text, which may describe only one of several pipe materials.
({String? text, String? group}) scanMaterialForReview(AiScanResult scan) {
  final text = _clean(scan.titleBlock.material) ??
      _PipeTable(scan).commonMaterial;
  return (text: text, group: _materialGroup(text));
}

/// Defaults for a fitter-selected diameter on a single continuous run.
/// Match its pipe rows again. A wall from another size is not a fallback.
ScanProjectDraft scanDefaultsForDn(AiScanResult scan, int dn) {
  final diameter = _rowForDn(dn)?.od;
  if (diameter == null) throw ArgumentError.value(dn, 'dn');
  return _inferProject(scan, _PipeTable(scan),
      callerDiameterMm: diameter, callerWallThicknessMm: null);
}

ScanProjectDraft _inferProject(
  AiScanResult scan, _PipeTable pipes, {
  required double? callerDiameterMm,
  required double? callerWallThicknessMm,
}) {
  final tb = scan.titleBlock;

  // ── Nominal size ─────────────────────────────────────────────────────
  int? dn;
  var diameterSource = ScanValueSource.none;

  if (callerDiameterMm != null && callerDiameterMm > 0) {
    dn = _dnForOd(callerDiameterMm);
    diameterSource = ScanValueSource.caller;
  }

  if (diameterSource != ScanValueSource.caller) {
    dn = pipes.mainDn;
    if (dn != null) diameterSource = ScanValueSource.scan;
  }

  final row = dn == null ? null : _rowForDn(dn);

  double? diameterMm;
  if (callerDiameterMm != null && callerDiameterMm > 0) {
    diameterMm = callerDiameterMm;
  } else if (row != null) {
    diameterMm = row.od;
  } else {
    diameterSource = ScanValueSource.none;
  }

  // ── Schedule / wall ──────────────────────────────────────────────────
  final schedule = pipes.schedule(dn);

  double? wallThicknessMm;
  var wallSource = ScanValueSource.none;
  if (callerWallThicknessMm != null && callerWallThicknessMm > 0) {
    wallThicknessMm = callerWallThicknessMm;
    wallSource = ScanValueSource.caller;
  } else if (row != null && schedule != null) {
    // Schedule + nominal size is exactly what a wall-thickness table is
    // indexed by — ASME B36.10M / B36.19M, already shipped offline.
    wallThicknessMm = row.walls[schedule];
    if (wallThicknessMm != null) wallSource = ScanValueSource.scan;
  }

  // ── Material group ───────────────────────────────────────────────────
  final materialText = _clean(tb.material) ?? pipes.material(dn);
  final materialGroup = _materialGroup(materialText);

  return ScanProjectDraft(
    name: _clean(tb.lineNumber) ?? _clean(tb.drawingNumber),
    dn: dn,
    diameterMm: diameterMm,
    wallThicknessMm: wallThicknessMm,
    schedule: schedule,
    materialGroup: materialGroup,
    materialText: materialText,
    diameterSource: diameterSource,
    wallThicknessSource: wallSource,
    materialGroupSource:
        materialGroup == null ? ScanValueSource.none : ScanValueSource.scan,
    lineNo: _clean(tb.lineNumber),
    isoNo: _clean(tb.drawingNumber),
    isoRev: _clean(tb.revision),
    spec: _clean(tb.pipeClass),
  );
}

/// Strips the CR/LF that multi-line OCR leaves behind and clamps to the same
/// 80-character ceiling the scanner screen enforces on a project name.
String? _clean(String? raw) {
  if (raw == null) return null;
  final t = raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  if (t.isEmpty) return null;
  return t.length > 80 ? t.substring(0, 80) : t;
}

/// Use only pipe rows of the requested nominal size. Never borrow a
/// branch schedule for the main run (or vice versa) based on row order.
class _PipeTable {
  final AiScanResult scan;
  final _byDn = <int, List<AiBomItem>>{};
  final _pipes = <AiBomItem>[];
  bool _unknownSize = false;

  _PipeTable(this.scan) {
    for (final item in scan.billOfMaterials) {
      if (scanBomCategory(item.description) != 'pipe') continue;
      _pipes.add(item);
      final dn = _parseSizeToDn(item.size, scan.sizeNotation);
      if (dn == null) {
        _unknownSize = true;
      } else {
        (_byDn[dn] ??= []).add(item);
      }
    }
  }

  // A bare number in a line identifier might just be a serial number.
  int? get headingDn => _parseSizeToDn(scan.titleBlock.lineNumber, 'unknown');

  int? get mainDn {
    final header = headingDn;
    if (header != null) return header;
    // The scanner can return a branch or the small end of a reducer
    // first. Use the largest marked pipe as the project default only.
    // Individual runs still resolve their own DN, schedule and wall.
    int? largest;
    for (final run in scan.segments) {
      if (run.auxiliary) continue;
      final dn = _printedDn(run, scan.sizeNotation);
      if (dn != null && (largest == null || dn > largest)) largest = dn;
    }
    return largest ?? onlyPipeDn;
  }

  int? get onlyPipeDn => _unknownSize ? null : _byDn.keys.singleOrNull;

  String? _grade(Iterable<AiBomItem> pipes) =>
      pipes.map((item) => _clean(item.material)).toSet().singleOrNull;

  String? get commonMaterial => _grade(_pipes);
  String? material(int? dn) => _grade(_byDn[dn] ?? const []);

  String? schedule(int? dn) {
    final heading = _clean(scan.titleBlock.schedule);
    final rows = _byDn[dn] ?? const <AiBomItem>[];
    final values = <String?>{
      if (heading != null) _normaliseSchedule(heading),
      for (final row in rows)
        if (_clean(row.schedule) != null) _normaliseSchedule(row.schedule),
    };
    return values.singleOrNull;
  }
}

PipeRow? _rowForDn(int dn) {
  for (final row in kPipeWalls) {
    if (row.dn == dn) return row;
  }
  return null;
}

/// Nominal diameter for an outside diameter. Close matches only — an OD that
/// is not in the table returns null instead of snapping to a neighbour.
int? _dnForOd(double od) {
  for (final row in kPipeWalls) {
    if ((row.od - od).abs() < 0.6) return row.dn;
  }
  return null;
}

/// Reads a size callout ("DN100", `4"`, "NPS 4", `1 1/2"`) into a DN.
///
/// A bare number is ambiguous — `100` is DN100 on an ISO drawing and a
/// nonsense NPS on an ASME one — so it resolves only when the scan told us
/// which notation the drawing uses. Anything still ambiguous returns null and
/// the user is asked.
int? _parseSizeToDn(String? raw, String sizeNotation) {
  if (raw == null) return null;
  final text = normalizeScanSizes(raw).replaceAll(',', '.');
  final explicit = scanExplicitSize(text, _dnForInches);
  if (explicit.marked) return _knownDn(explicit.dn);

  const number = '($scanNpsNumber)';
  final bare = RegExp('\\b$number').firstMatch(text);
  if (bare == null) return null;
  switch (sizeNotation) {
    case 'DN':
      return _knownDn(int.tryParse(bare.group(1)!.trim()));
    case 'NPS':
      return _dnForInches(parseNpsInches(bare.group(1)!));
    case 'OD':
      final od = double.tryParse(bare.group(1)!.trim());
      return od == null ? null : _dnForOd(od);
    default:
      // Notation unknown — refuse to guess.
      return null;
  }
}

int? _printedDn(AiSegment s, String notation) {
  final nps = s.nps;
  return _knownDn(s.dn) ?? (nps == null ? null :
      _parseSizeToDn(nps, notation) ?? _parseSizeToDn(nps, 'NPS'));
}

int? _knownDn(int? dn) {
  if (dn == null) return null;
  return _rowForDn(dn) == null ? null : dn;
}

int? _dnForInches(double? inches) {
  if (inches == null) return null;
  for (final row in kPipeWalls) {
    final nps = parseNpsInches(row.nps);
    if (nps == inches) return row.dn;
  }
  return null;
}

/// For a pricing label only use a printed schedule. Even if two series
/// share the same wall, the quote material must not rename the series.
Map<String, String> scanScheduleLabels(AiScanResult scan) {
  final pipes = _PipeTable(scan);
  final sizes = {
    for (final run in scan.segments)
      if (!run.auxiliary) _printedDn(run, scan.sizeNotation),
    _parseSizeToDn(scan.titleBlock.lineNumber, 'unknown'),
    pipes.onlyPipeDn,
  }..remove(null);
  final fallback = sizes.singleOrNull;
  return {
    for (final run in scan.segments)
      run.id: (_clean(run.schedule) != null
          ? _normaliseSchedule(run.schedule)
          : pipes.schedule(_printedDn(run, scan.sizeNotation) ?? fallback)) ?? '',
  };
}

/// Normalises a schedule callout to a key of [kSchedules], or null when it is
/// not one this app has wall thicknesses for.
String? _normaliseSchedule(String? raw) {
  if (raw == null) return null;
  var t = raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  t = t.replaceFirst(RegExp(r'^(SCHEDULE|SCHD|SCH)'), '');
  if (t.isEmpty) return null;
  if (kSchedules.contains(t)) return t;
  // Drawings write stainless schedules both ways round ("S10" / "10S").
  final flipped = RegExp(r'^S(\d+)$').firstMatch(t);
  if (flipped != null) {
    final alt = '${flipped.group(1)}S';
    if (kSchedules.contains(alt)) return alt;
  }
  return null;
}

/// Stainless markers, checked first: `A403 WP316L` is stainless even though
/// the grade digits alone would say nothing.
const List<String> _stainlessMarkers = [
  'STAINLESS', 'NIERDZ', 'A312', 'A403', 'A358', 'A376',
  'TP304', 'TP316', 'TP321', 'TP347',
  '304L', '316L', '304', '316', '321', '347', '317', '310',
  '1.4301', '1.4306', '1.4401', '1.4404', '1.4541', '1.4571',
  'DUPLEX', '2205',
];

const List<String> _carbonMarkers = [
  'CARBON', 'WEGL', 'A106', 'A234', 'A105', 'A53', 'A333', 'A420', 'A216',
  'WPB', 'GRB', 'ST37', 'ST35', 'S235', 'P235', 'P265', 'L360',
];

/// Maps title-block material text onto the `SS` / `CS` groups the component
/// library is filtered by. Alloy steels (P11, P22) and anything unfamiliar
/// return null so the fitter is asked rather than misfiltered.
String? _materialGroup(String? materialText) {
  if (materialText == null) return null;
  final upper = materialText.toUpperCase();
  final squashed = upper.replaceAll(RegExp(r'[\s\-_]'), '');
  if (squashed.isEmpty) return null;
  for (final m in _stainlessMarkers) {
    if (squashed.contains(m)) return 'SS';
  }
  for (final m in _carbonMarkers) {
    if (squashed.contains(m)) return 'CS';
  }
  if (RegExp(r'\bSS\b').hasMatch(upper)) return 'SS';
  if (RegExp(r'\bCS\b').hasMatch(upper)) return 'CS';
  return null;
}
