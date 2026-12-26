/// Everything a scanned isometric gives the fitter and the welder beyond the
/// cut list: which cuts can be saved now, the weld map (numbers from the
/// drawing or W-001…, shop / field, size, wall, material), the spools, the
/// scan's own bill of materials compared with the drawing's, and the weld
/// journal entries the weld map becomes.
///
/// Pure Dart: no database, no network, no BuildContext. The review screen
/// renders these and the DAOs write them; tests check them directly.
library;

import 'dart:convert';

import '../domain/weld_journal/weld_entry.dart';
import '../domain/weld_journal/scan_journal_import.dart';
import '../domain/weld_journal/weld_ndt.dart';
import '../models/project.dart';
import 'iso_scanner_ai.dart';
import 'scan_bom_category.dart';
import 'scan_graph.dart';
import 'scan_to_project.dart';

export '../domain/weld_journal/scan_journal_import.dart';

// ─────────────────────────────────────────────────────────────────────────
// Review gate — what can be saved
// ─────────────────────────────────────────────────────────────────────────

/// Which issues are still open after the fitter's answers, which cuts can
/// be saved now and whether the project can be saved at all.
///
/// Spec §2 rule 6 / §9: an uncertain value blocks the CUT it concerns, not
/// the whole project. So a gap that belongs to a run blocks that run only —
/// the rest is saved, and the blocked runs are listed before the save. Only
/// a gap about the project as a whole (diameter, wall, material, a failed
/// scan) blocks everything.
class ScanReviewGate {
  /// Open blocking issues, project-level ones first.
  final List<ScanIssue> openGaps;

  /// Open issues with no run of their own — they block every save.
  final List<ScanIssue> projectGaps;

  /// Runs that can be written now (complete, nothing open on them).
  final List<PlannedSegment> savable;

  /// Runs that stay out of the save until their issues are answered.
  final List<PlannedSegment> blocked;

  /// The header fields every saved row needs.
  final bool headerComplete;

  const ScanReviewGate({
    required this.openGaps,
    required this.projectGaps,
    required this.savable,
    required this.blocked,
    required this.headerComplete,
  });

  /// Whether the project (with [savable]) can be saved.
  bool get canSaveProject =>
      headerComplete && projectGaps.isEmpty && savable.isNotEmpty;

  /// Whether every run is savable — nothing is left behind.
  bool get savesEverything => canSaveProject && blocked.isEmpty;

  /// Open issues of one run.
  List<ScanIssue> gapsFor(String segmentId) =>
      openGaps.where((g) => g.segmentId == segmentId).toList(growable: false);
}

/// The gate for [plan] with the fitter's references applied ([segments]).
///
/// A gap disappears only when the answer actually produced the missing
/// value — answering the reference question with an option that still
/// yields no cut keeps the run blocked. A run that is somehow not complete
/// with no gap explaining why gets one of its own (belt and braces), so no
/// incomplete row can ever be written.
ScanReviewGate evaluateReview({
  required ScanPlan plan,
  required List<PlannedSegment> segments,
  required String? materialGroup,
  required bool headerComplete,
}) {
  final open = <ScanIssue>[];
  for (final gap in plan.gaps) {
    switch (gap.code) {
      case ScanIssueCode.missingMaterialGroup:
        if (materialGroup == null) open.add(gap);
      case ScanIssueCode.cutImpossible:
        // A centre-to-centre default may be impossible when the drawing
        // actually measures face-to-face. Only a valid explicit fix clears it.
        final fixed = segments.any((s) => s.sourceId == gap.segmentId &&
            s.refSource == ScanRefSource.fitter && s.isComplete);
        if (!fixed) open.add(gap);
      case ScanIssueCode.dimensionReferenceUnknown:
        final seg = segments.where((s) => s.sourceId == gap.segmentId);
        if (seg.isEmpty || seg.first.cutMm == null) open.add(gap);
      default:
        open.add(gap);
    }
  }
  open.addAll(reducerReferenceIssues(segments, plan.sharedReducerFaces));
  final explained = open.map((g) => g.segmentId).toSet();
  for (final seg in segments) {
    if (seg.isComplete || explained.contains(seg.sourceId)) continue;
    open.add(ScanIssue(
      code: ScanIssueCode.cutImpossible,
      blocking: true,
      segmentId: seg.sourceId,
      pl: seg.diameterMm == null
          ? 'podaj średnicę zewnętrzną rury w mm.'
          : seg.wallThicknessMm == null
              ? 'podaj grubość ścianki w mm.'
              : 'sprawdź wymiar, odjęcia na obu końcach i punkty pomiaru.',
      en: seg.diameterMm == null
          ? 'enter the outside pipe diameter in mm.'
          : seg.wallThicknessMm == null
              ? 'enter the wall thickness in mm.'
              : 'check the dimension, deductions at both ends and measurement points.',
    ));
  }
  final projectGaps = open.where((g) => g.segmentId == null).toList();
  final blockedIds = open.map((g) => g.segmentId).whereType<String>().toSet();
  final savable = <PlannedSegment>[];
  final blocked = <PlannedSegment>[];
  for (final s in segments) {
    (s.isComplete && !blockedIds.contains(s.sourceId) ? savable : blocked)
        .add(s);
  }
  return ScanReviewGate(
    openGaps: [...projectGaps, ...open.where((g) => g.segmentId != null)],
    projectGaps: projectGaps,
    savable: savable,
    blocked: blocked,
    headerComplete: headerComplete,
  );
}

// ─────────────────────────────────────────────────────────────────────────
// Weld map
// ─────────────────────────────────────────────────────────────────────────

/// [scan] with an id on every drawing segment that came without one —
/// `seg_1`, `seg_2`… not colliding with the ids it already has. The planner,
/// the weld map and the fitter's answers are keyed by segment id, so every
/// reader of a reading starts from this (the review screen and the quote
/// import alike).
AiScanResult scanWithSegmentIds(AiScanResult scan) {
  final used =
      scan.segments.map((s) => s.id).where((id) => id.isNotEmpty).toSet();
  var n = 0;
  var changed = false;
  final segments = scan.segments.map((s) {
    if (s.id.isNotEmpty) return s;
    changed = true;
    String candidate;
    do {
      n++;
      candidate = 'seg_$n';
    } while (used.contains(candidate));
    used.add(candidate);
    return s.copyWith(id: candidate);
  }).toList();

  if (!changed) return scan;
  return scan.copyWith(segments: segments);
}

/// The weld map of a stored reading as the review screen first builds it,
/// before any answer of the fitter: [scanWithSegmentIds] → [planFromScan]
/// (sizes read off the drawing, nothing typed in) → [buildWeldMap]. For
/// readers that reuse a scan without the review screen — the quote import —
/// so a weld (its number, type, size, shop / field) means the same thing
/// everywhere. The runs come along: they say which size sits where.
({List<PlannedWeld> welds, List<PlannedSegment> segments}) weldMapOfScan(
    AiScanResult scan) {
  final s = scanWithSegmentIds(scan);
  final plan = planFromScan(s);
  return (welds: buildWeldMap(s, plan.segments), segments: plan.segments);
}

enum WeldSource {
  /// Marked on the drawing (a dot / FW symbol, with or without a number).
  drawing,

  /// Not marked: one weld per pipe end joined to a fitting, numbered by
  /// the app (W-001…).
  derived,
}

/// A weld at a spool boundary can belong to either side. Keep the mark
/// on the drawing separate from the fitter's choice for the journal.
class WeldSpoolReview {
  final String key;
  final String? printed;
  final List<String> options;

  WeldSpoolReview(this.key, this.printed, Iterable<String> ids)
      : options = List.unmodifiable(ids);
}

/// One joint of the weld map.
class PlannedWeld {
  /// Number as on the drawing, or `W-001`… when the app numbered it.
  final String number;
  final WeldSource source;

  /// True when [number] was given by the app, not printed.
  final bool numberAssigned;
  final String? reviewedFrom;

  /// `shop`, `field`, or null when the drawing does not say.
  final String? location;

  /// [WeldJointType] code (`BW`, `SW`, `BR`, `FW`) or empty.
  final String jointType;

  /// Runs this weld sits on (usually one).
  final List<String> segmentIds;

  /// Component the pipe is welded to, when known.
  final String? componentId;

  final String? spoolId;
  final WeldSpoolReview? spoolReview;
  bool get needsSpoolCheck => spoolReview != null && spoolId == null;

  /// Different dimensions at this joint require an explicit pipe choice.
  /// Spool ownership alone cannot locate a weld on a reducer.
  final String? sizeReviewKey;
  final String? sizeSegmentId;
  /// A confirmed through-run at this particular outlet. A pipe may be a
  /// branch at one weld and the header at the next, even at identical DN.
  final String? requiredHeaderId;
  final String? headerSegmentId;
  final double? headerOdMm;
  bool get isBranch => jointType.trim().toUpperCase() == WeldJointType.branch;
  bool get needsSizeCheck => sizeReviewKey != null && sizeSegmentId == null;
  bool get needsReview => needsSpoolCheck || needsSizeCheck;
  final int? dn;
  final double? odMm;
  final double? wallMm;
  final String? nde;
  final bool? pwht;
  final String? position;
  final AiConfidence confidence;

  bool get needsNumberCheck => reviewedFrom == null && source == WeldSource.drawing &&
      (confidence == AiConfidence.low || confidence == AiConfidence.unknown);

  const PlannedWeld({
    required this.number,
    required this.source,
    this.numberAssigned = false,
    this.reviewedFrom,
    this.location,
    this.jointType = '',
    this.segmentIds = const [],
    this.componentId,
    this.spoolId,
    this.spoolReview,
    this.sizeReviewKey,
    this.sizeSegmentId,
    this.requiredHeaderId,
    this.headerSegmentId,
    this.headerOdMm,
    this.dn,
    this.odMm,
    this.wallMm,
    this.nde,
    this.pwht,
    this.position,
    this.confidence = AiConfidence.unknown,
  });

  PlannedWeld withNumber(String value, {bool automatic = false}) => PlannedWeld(
        number: value,
        source: source,
        numberAssigned: automatic,
        reviewedFrom: automatic ? null : number,
        location: location,
        jointType: jointType,
        segmentIds: segmentIds,
        componentId: componentId,
        spoolId: spoolId,
        spoolReview: spoolReview,
        sizeReviewKey: sizeReviewKey,
        sizeSegmentId: sizeSegmentId,
        requiredHeaderId: requiredHeaderId,
        headerSegmentId: headerSegmentId,
        headerOdMm: headerOdMm,
        dn: dn,
        odMm: odMm,
        wallMm: wallMm,
        nde: nde,
        pwht: pwht,
        position: position,
        confidence: confidence,
      );

  bool get isField => location == 'field';
}

const Set<String> _notJoined = {
  'weld', 'fieldWeld', 'support', 'instrument', 'spoolBreak', 'northArrow',
  'flowArrow', 'text',
};

/// Only offer a complete pair. Equal nominal sizes still need distinct pipes.
bool validBranchPair(PlannedSegment branch, PlannedSegment header,
    {String? requiredHeaderId}) {
  if (requiredHeaderId != null && header.sourceId != requiredHeaderId) {
    return false;
  }
  bool measured(PlannedSegment pipe) =>
      pipe.sourceId.trim().isNotEmpty &&
      (pipe.diameterMm?.isFinite ?? false) &&
      (pipe.wallThicknessMm?.isFinite ?? false) &&
      pipe.wallThicknessMm! > 0 &&
      pipe.diameterMm! > 2 * pipe.wallThicknessMm!;
  return branch.sourceId != header.sourceId &&
      measured(branch) && measured(header) &&
      header.diameterMm! >= branch.diameterMm!;
}

/// The weld map of a scan: the welds marked on the drawing, or — when the
/// drawing marks none — one weld at every pipe end joined to a fitting.
List<PlannedWeld> buildWeldMap(AiScanResult scan, List<PlannedSegment> segments,
    {Map<String, String> spoolChoices = const {},
    Map<String, String> sizeChoices = const {},
    Map<String, String> headerChoices = const {}}) {
  final marked = <PlannedWeld>[];
  final spoolIndex = ScanSpoolIndex(scan.spools);
  final byPart = <String, PlannedSegment>{};
  for (final s in segments) {
    for (final id in s.sourceParts) {
      byPart[id] = s;
    }
    byPart[s.sourceId] = s;
  }
  final components = {
    for (final c in scan.components)
      if (c.id.isNotEmpty) c.id: c,
  };
  // A corrected valve can keep its ID and both diameters. Keep the two
  // manual BR roles only for the same fitting and the same connected pipes.
  Object? fitting(String? id) {
    if (id == null) return null;
    final c = components[id];
    return [id, c?.type, c?.valveType, c?.flangeType, c?.endType,
      c?.branchId, c?.runIds, c?.connectedTo];
  }

  List<PlannedSegment> touching(String componentId) => [
        for (final s in segments)
          if (s.start.componentId == componentId ||
              s.end.componentId == componentId)
            s,
      ];

  PlannedWeld fromDrawing({
    required String? number,
    required String? location,
    required String? jointType,
    required List<PlannedSegment> segs,
    String? requiredHeaderId,
    required String? componentId,
    required String? spool,
    String? nde,
    bool? pwht,
    String? position,
    required AiConfidence confidence,
  }) {
    final sizes = {
      for (final s in segs) (s.dn, s.diameterMm, s.wallThicknessMm),
    };
    String? sizeKey;
    PlannedSegment? seg = segs.firstOrNull;
    final branch = jointType?.trim().toUpperCase() == WeldJointType.branch;
    PlannedSegment? header;
    if (sizes.length > 1 || branch) {
      sizeKey = jsonEncode([
        marked.length, number, componentId, spool, jointType,
        if (branch) fitting(componentId),
        if (requiredHeaderId != null) requiredHeaderId,
        for (final s in segs)
          [
            s.sourceId, s.spoolId, s.dn, s.diameterMm, s.wallThicknessMm,
            if (branch) ...[
              s.sourceParts,
              fitting(s.start.componentId), s.start.role?.name,
              fitting(s.end.componentId), s.end.role?.name,
            ],
          ],
      ]);
      final choice = sizeChoices[sizeKey];
      seg = segs.where((s) => s.sourceId == choice).singleOrNull;
      if (branch) {
        final main = headerChoices[sizeKey];
        header = segs.where((s) => s.sourceId == main).singleOrNull;
        if (header == null || seg == null ||
            !validBranchPair(seg, header, requiredHeaderId: requiredHeaderId)) {
          seg = header = null;
        }
      }
    }
    final pipes = segs.map((s) => s.spoolId).whereType<String>().toSet();
    // Some readers return a printed label instead of its internal spool id.
    final candidates = spoolIndex.options(spool);
    final printed = candidates.singleOrNull;
    final options = {...candidates, ...pipes};
    var assigned = printed ?? (pipes.length == 1 ? pipes.single : null);
    WeldSpoolReview? review;
    if (options.length > 1 && (printed == null || !pipes.contains(printed))) {
      // Scope the answer to this exact reading, not only the weld number.
      final key = jsonEncode([
        marked.length,
        number,
        componentId,
        spool,
        ...candidates,
        for (final s in segs) [s.sourceId, s.spoolId]
      ]);
      review = WeldSpoolReview(key, printed, options);
      final choice = spoolChoices[key];
      assigned = options.contains(choice) ? choice : null;
    }
    return PlannedWeld(
      number: number?.trim() ?? '',
      source: WeldSource.drawing,
      location: location,
      jointType: branch ? WeldJointType.branch : jointType ?? '',
      segmentIds: [for (final s in segs) s.sourceId],
      componentId: componentId,
      spoolId: assigned,
      spoolReview: review,
      sizeReviewKey: sizeKey,
      sizeSegmentId: sizeKey == null ? null : seg?.sourceId,
      requiredHeaderId: requiredHeaderId,
      headerSegmentId: header?.sourceId,
      headerOdMm: header?.diameterMm,
      dn: seg?.dn,
      odMm: seg?.diameterMm,
      wallMm: seg?.wallThicknessMm,
      nde: nde,
      pwht: pwht,
      position: position,
      confidence: confidence,
    );
  }

  // Some drawings name only the two pipe spans at a BR. Resolve the
  // junction from the actual endpoints, never from matching diameters or
  // a stale branchId left behind when the fitter disconnected a pipe.
  final headers = <String, PlannedSegment?>{};
  PlannedSegment? headerAt(String id) => headers.putIfAbsent(id,
      () => segments.where((s) => isHeaderAt(s, scan, id)).singleOrNull);
  String? sharedOutlet(List<PlannedSegment> pipes) {
    if (pipes.length != 2) return null;
    final matches = <String>{};
    for (final pipe in pipes) {
      for (final id in {pipe.start.componentId, pipe.end.componentId}) {
        if (id == null || !isOletComponent(components[id])) continue;
        final header = headerAt(id);
        if (header != null && header != pipe && pipes.contains(header)) {
          matches.add(id);
        }
      }
    }
    return matches.singleOrNull;
  }

  for (final w in scan.weldMarks) {
    final segs = <PlannedSegment>[];
    String? requiredHeaderId;
    String? comp;
    var incomplete = false;
    for (final id in w.betweenIds) {
      final s = byPart[id];
      if (s != null) {
        if (!segs.contains(s)) segs.add(s);
      } else if (components.containsKey(id)) {
        if (comp != null && comp != id &&
            w.jointType?.trim().toUpperCase() == WeldJointType.branch) {
          incomplete = true;
        }
        comp ??= id;
      } else {
        incomplete = true;
      }
    }
    // A fitting alone does not tell us which side of an elbow was welded.
    // Never use the first pipe as a substitute for an unresolved endpoint.
    if (incomplete) {
      segs.clear();
    } else if (w.jointType?.trim().toUpperCase() == WeldJointType.branch) {
      comp ??= sharedOutlet(segs);
      final fitting = comp;
      if (fitting != null && isOletComponent(components[fitting])) {
        final header = headerAt(fitting);
        final outlet = touching(fitting).singleOrNull;
        if (header == null || outlet == null || header == outlet ||
            segs.any((pipe) => pipe != header && pipe != outlet)) {
          segs.clear();
        } else {
          requiredHeaderId = header.sourceId;
          if (!segs.contains(outlet)) segs.add(outlet);
          if (!segs.contains(header)) segs.add(header);
        }
      } else if (fitting != null) {
        segs.addAll(touching(fitting).where((pipe) => !segs.contains(pipe)));
      } else if (segs.any((pipe) => pipe.partIds.length > 1)) {
        // The recorded pipe no longer meets this through-run, or there
        // are several possible junctions. Keep the printed number only.
        segs.clear();
      }
    } else if (segs.isEmpty && comp != null && w.betweenIds.length == 1) {
      final adjacent = touching(comp);
      if (adjacent.length == 1) segs.add(adjacent.single);
    }
    marked.add(fromDrawing(
      number: w.number,
      location: w.location,
      jointType: w.jointType,
      segs: segs,
      requiredHeaderId: requiredHeaderId,
      componentId: comp,
      spool: w.spoolId,
      nde: w.nde,
      pwht: w.pwht,
      position: w.position,
      confidence: w.confidence,
    ));
  }
  // Legacy markers: weld / field-weld components (a v1 reading).
  final markedNumbers = marked.map((w) => w.number).toSet();
  for (final c in scan.welds) {
    final no = c.weldNo;
    if (no != null && markedNumbers.contains(no)) continue;
    final field = c.isField == true || scanToolName(c) == 'fieldWeld';
    marked.add(fromDrawing(
      number: no,
      location: field ? 'field' : (c.type == 'weld' ? 'shop' : null),
      jointType: c.weldType == 'FW' ? 'FW' : c.weldType,
      segs: touching(c.id),
      componentId: c.id,
      spool: c.spoolId,
      nde: c.weldNde,
      pwht: c.weldPwht,
      position: c.weldPosition,
      confidence: c.confidence,
    ));
  }
  if (marked.isNotEmpty) return _numberMissing(marked);

  // ── Derived: one joint per pipe end on a welded fitting ───────────────
  final derived = <PlannedWeld>[];
  final seen = <String>{};
  String? spoolAt(String componentId) {
    final spools = touching(componentId).map((s) => s.spoolId).toSet();
    if (spools.length == 1) return spools.single;
    return null;
  }

  String? locationAt(String componentId) {
    final spools = touching(componentId).map((s) => s.spoolId).toSet();
    if (spools.contains(null) || spools.isEmpty) return null;
    return spools.length == 1 ? 'shop' : 'field';
  }

  for (final s in segments) {
    for (final e in [s.start, s.end]) {
      final id = e.componentId;
      if (id == null || !e.isResolved) continue;
      final c = components[id];
      final tool = e.tool;
      if (c == null || tool == null || _notJoined.contains(tool)) continue;
      final end = scanEndType(c);
      if (end == 'THD') continue; // screwed, not welded
      // A valve is welded only when the drawing says so (BW / SW ends);
      // otherwise it is flanged — bolted, not a weld.
      if (tool.endsWith('Valve') && c.endType != 'BW' && c.endType != 'SW') {
        continue;
      }
      if (tool == 'blindFlange') continue;
      final key = '$id@${s.sourceId}';
      if (!seen.add(key)) continue;
      final joint = end == 'SW' || (tool == 'flange' && scanIsSlipOnFlange(c))
          ? (end == 'SW' ? WeldJointType.socket : WeldJointType.fillet)
          : WeldJointType.butt;
      derived.add(PlannedWeld(
        number: '',
        source: WeldSource.derived,
        location: locationAt(id),
        jointType: joint,
        segmentIds: [s.sourceId],
        componentId: id,
        spoolId: s.spoolId ?? spoolAt(id),
        dn: s.dn,
        odMm: s.diameterMm,
        wallMm: s.wallThicknessMm,
        confidence: AiConfidence.unknown,
      ));
    }
  }
  // An olet is welded onto its header too (a branch connection).
  for (final c in components.values) {
    if (!isOletComponent(c)) continue;
    final header = segments.where((s) => isHeaderAt(s, scan, c.id));
    final h = header.singleOrNull;
    final outlet = touching(c.id).singleOrNull;
    final linked = h != null && outlet != null && validBranchPair(outlet, h);
    derived.add(PlannedWeld(
      number: '',
      source: WeldSource.derived,
      location: h == null ? null : 'shop',
      jointType: WeldJointType.branch,
      segmentIds: linked ? [outlet.sourceId, h.sourceId] : const [],
      componentId: c.id,
      spoolId: h?.spoolId ?? c.spoolId,
      sizeSegmentId: linked ? outlet.sourceId : null,
      headerSegmentId: linked ? h.sourceId : null,
      headerOdMm: linked ? h.diameterMm : null,
      dn: linked ? outlet.dn : null,
      odMm: linked ? outlet.diameterMm : null,
      wallMm: linked ? outlet.wallThicknessMm : null,
    ));
  }
  return _numberMissing(derived);
}

/// Whether merged header [s] was split at olet [oletId] on the drawing.
bool isHeaderAt(PlannedSegment s, AiScanResult scan, String oletId) {
  // A branch can itself carry other outlets. Merely touching this fitting
  // with one end of a merged pipe does not make that pipe its header.
  if (s.partIds.length < 2) return false;
  final spans = s.partIds.toSet();
  String? first;
  for (final raw in scan.segments) {
    if (!spans.contains(raw.id) ||
        (raw.fromId != oletId && raw.toId != oletId)) {
      continue;
    }
    if (first != null && first != raw.id) return true;
    first = raw.id;
  }
  return false;
}

/// Gives every weld without a number the next free `W-001`… .
List<PlannedWeld> _numberMissing(List<PlannedWeld> welds) {
  final taken = welds.map((w) => w.number.toUpperCase()).toSet();
  var n = 0;
  String next() {
    String candidate;
    do {
      n++;
      candidate = 'W-${n.toString().padLeft(3, '0')}';
    } while (taken.contains(candidate));
    taken.add(candidate);
    return candidate;
  }

  return [
    for (final w in welds)
      w.number.isNotEmpty
          ? w
          : w.withNumber(next(), automatic: true),
  ];
}

// ─────────────────────────────────────────────────────────────────────────
// Spools
// ─────────────────────────────────────────────────────────────────────────

class ScanSpoolSummary {
  /// Spool id, or null for runs the drawing puts in no spool.
  final String? id;
  final String label;
  final List<PlannedSegment> segments;
  final List<PlannedWeld> welds;

  const ScanSpoolSummary({
    required this.id,
    required this.label,
    required this.segments,
    required this.welds,
  });

  /// Sum of the known cuts, mm.
  double get knownCutMm => segments
      .map((s) => s.cutMm)
      .whereType<double>()
      .fold(0.0, (a, b) => a + b);

  /// Runs with no cut yet.
  int get missingCuts => segments.where((s) => s.cutMm == null).length;

  int get fieldWelds => welds.where((w) => w.isField).length;
}

/// Spools in drawing order, each with its runs and welds. Runs and welds
/// outside every spool end up in one last group (id null).
List<ScanSpoolSummary> buildSpools(AiScanResult scan,
    List<PlannedSegment> segments, List<PlannedWeld> welds) {
  final display = ScanSpoolIndex(scan.spools).labels;
  final order = <String?>[];
  void note(String? id) {
    if (!order.contains(id)) order.add(id);
  }

  for (final s in scan.spools) {
    note(s.id);
  }
  for (final s in segments) {
    note(s.spoolId);
  }
  for (final w in welds) {
    note(w.spoolId);
  }
  // The "no spool" group goes last.
  if (order.remove(null)) order.add(null);
  if (order.length == 1 && order.single == null) {
    return [
      ScanSpoolSummary(
          id: null, label: '—', segments: segments, welds: welds),
    ];
  }
  return [
    for (final id in order)
      ScanSpoolSummary(
        id: id,
        label: id == null ? '—' : (display[id] ?? id),
        segments: segments.where((s) => s.spoolId == id).toList(),
        welds: welds.where((w) => w.spoolId == id).toList(),
      ),
  ];
}

// ─────────────────────────────────────────────────────────────────────────
// Bill of materials: scan vs drawing
// ─────────────────────────────────────────────────────────────────────────

enum BomLineStatus { ok, mismatch, notCompared }

class BomLine {
  final String labelPl;
  final String labelEn;

  /// BOM position number(s) on the drawing, when matched.
  final String? bomItem;

  /// Quantity in the drawing's table, in [unit].
  final double? drawingQty;

  /// Quantity the scan gives (components counted, pipe summed), in [unit].
  final double? scanQty;

  /// `szt` / `pcs` for pieces, `m` for pipe.
  final String unit;
  final BomLineStatus status;
  final String notePl;
  final String noteEn;

  const BomLine({
    required this.labelPl,
    required this.labelEn,
    this.bomItem,
    this.drawingQty,
    this.scanQty,
    required this.unit,
    required this.status,
    this.notePl = '',
    this.noteEn = '',
  });
}

/// Tolerance of the pipe comparison: a BOM usually rounds pipe up and adds
/// a cutting allowance, so the scan's sum is "ok" when it is not more than
/// the BOM and the BOM is not more than this share above it.
const double kBomPipeAllowance = 0.10;

/// Minimum absolute pipe tolerance, mm.
const double kBomPipeToleranceMm = 100;

String? _categoryOfTool(String? tool) {
  if (tool == null) return null;
  if (tool.endsWith('Valve')) return 'valve';
  const known = {
    'elbow90', 'elbow45', 'tee', 'olet', 'reducer', 'flange', 'blindFlange',
    'cap',
  };
  return known.contains(tool) ? tool : null;
}

const Map<String, (String, String)> _categoryNames = {
  'elbow90': ('Kolano 90°', 'Elbow 90°'),
  'elbow45': ('Kolano 45°', 'Elbow 45°'),
  'tee': ('Trójnik', 'Tee'),
  'olet': ('Olet', 'Olet'),
  'reducer': ('Redukcja', 'Reducer'),
  'flange': ('Kołnierz', 'Flange'),
  'blindFlange': ('Kołnierz ślepy', 'Blind flange'),
  'cap': ('Dennica / zaślepka', 'Cap'),
  'valve': ('Zawór', 'Valve'),
};

String _qty(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

/// The scan's own bill of materials — fittings counted off the route, pipe
/// summed from the cuts — compared with the table on the drawing.
///
/// A component that names its BOM position (`bomItem`) is compared with
/// exactly that position. Otherwise fittings are matched by kind and size
/// (by kind alone when either side has no size). Gaskets and bolts are not
/// on the route and are listed as not compared. Pipe: the sum of the cuts
/// that are known against the pipe positions converted to mm — only when
/// the table gives a length unit.
List<BomLine> compareBom(AiScanResult scan, List<PlannedSegment> segments) {
  final notation = scan.sizeNotation;
  final lines = <BomLine>[];

  // DN a component sits on: its printed large size, else the largest run.
  int? componentDn(AiComponent c) {
    final (large, _) = scanComponentSizes(c, notation);
    if (large != null) return large;
    int? best;
    for (final s in segments) {
      if (s.start.componentId == c.id || s.end.componentId == c.id) {
        final d = s.dn;
        if (d != null && (best == null || d > best)) best = d;
      }
    }
    return best;
  }

  final fittings = <AiComponent>[
    for (final c in scan.components)
      if (c.id.isNotEmpty && _categoryOfTool(scanToolName(c)) != null) c,
  ];

  // ── By BOM position ──────────────────────────────────────────────────
  final byItem = <String, List<AiComponent>>{};
  for (final c in fittings) {
    final item = c.bomItem;
    if (item != null) (byItem[item] ??= []).add(c);
  }
  final usedItems = <String>{};
  for (final e in byItem.entries) {
    final bom = scan.billOfMaterials.where((b) => b.item == e.key);
    final item = bom.isEmpty ? null : bom.first;
    final cat = _categoryOfTool(scanToolName(e.value.first))!;
    final names = _categoryNames[cat]!;
    usedItems.add(e.key);
    final scanQty = e.value.length.toDouble();
    final drawingQty = item?.quantity;
    final status = drawingQty == null
        ? BomLineStatus.mismatch
        : ((drawingQty - scanQty).abs() < 1e-9
            ? BomLineStatus.ok
            : BomLineStatus.mismatch);
    lines.add(BomLine(
      labelPl: '${names.$1} — poz. ${e.key}${item == null ? '' : ' (${item.description})'}',
      labelEn: '${names.$2} — item ${e.key}${item == null ? '' : ' (${item.description})'}',
      bomItem: e.key,
      drawingQty: drawingQty,
      scanQty: scanQty,
      unit: 'szt',
      status: status,
      notePl: item == null
          ? 'Pozycji ${e.key} nie ma w tabeli materiałowej.'
          : (status == BomLineStatus.ok
              ? ''
              : 'Na trasie ${_qty(scanQty)} szt., w tabeli ${_qty(drawingQty!)}.'),
      noteEn: item == null
          ? 'Item ${e.key} is not in the bill of materials.'
          : (status == BomLineStatus.ok
              ? ''
              : 'Route has ${_qty(scanQty)} pcs, the table ${_qty(drawingQty!)}.'),
    ));
  }

  // ── By kind and size ─────────────────────────────────────────────────
  final scanCount = <String, Map<int?, int>>{};
  for (final c in fittings) {
    if (c.bomItem != null) continue;
    final cat = _categoryOfTool(scanToolName(c))!;
    final m = scanCount[cat] ??= {};
    final dn = componentDn(c);
    m[dn] = (m[dn] ?? 0) + 1;
  }
  final bomCount = <String, Map<int?, double>>{};
  final bomItems = <String, List<String>>{};
  final pipeItems = <AiBomItem>[];
  for (final b in scan.billOfMaterials) {
    if (usedItems.contains(b.item)) continue;
    final cat = scanBomCategory(b.description);
    if (cat == 'pipe') {
      pipeItems.add(b);
      continue;
    }
    if (cat == null) {
      lines.add(BomLine(
        labelPl: 'poz. ${b.item}: ${b.description}',
        labelEn: 'item ${b.item}: ${b.description}',
        bomItem: b.item,
        drawingQty: b.quantity,
        unit: b.unit?.toLowerCase() ?? 'szt',
        status: BomLineStatus.notCompared,
        notePl: 'Nie ma tego na trasie rurociągu (np. uszczelki, śruby) — '
            'nie porównywane.',
        noteEn: 'Not part of the pipe route (gaskets, bolts…) — not '
            'compared.',
      ));
      continue;
    }
    final dn = scanSizeToDn(b.size, notation) ??
        scanComponentSizes(
                AiComponent(id: '_', type: cat, label: b.size), notation)
            .$1;
    final m = bomCount[cat] ??= {};
    m[dn] = (m[dn] ?? 0) + (b.quantity ?? 0);
    (bomItems[cat] ??= []).add(b.item);
  }
  final cats = {...scanCount.keys, ...bomCount.keys};
  for (final cat in _categoryNames.keys.where(cats.contains)) {
    final names = _categoryNames[cat]!;
    final s = scanCount[cat] ?? const <int?, int>{};
    final b = bomCount[cat] ?? const <int?, double>{};
    final bySize = !s.containsKey(null) && !b.containsKey(null);
    final keys = bySize ? {...s.keys, ...b.keys}.toList() : <int?>[null];
    keys.sort((x, y) => (x ?? 0).compareTo(y ?? 0));
    for (final dn in keys) {
      final scanQty = bySize
          ? (s[dn] ?? 0).toDouble()
          : s.values.fold<int>(0, (a, v) => a + v).toDouble();
      final drawingQty =
          bySize ? (b[dn] ?? 0) : b.values.fold<double>(0, (a, v) => a + v);
      final inBom = bomCount.containsKey(cat);
      final ok = inBom && (scanQty - drawingQty).abs() < 1e-9;
      final size = dn == null ? '' : ' DN$dn';
      lines.add(BomLine(
        labelPl: '${names.$1}$size',
        labelEn: '${names.$2}$size',
        bomItem: bomItems[cat]?.join(', '),
        drawingQty: inBom ? drawingQty : null,
        scanQty: scanQty,
        unit: 'szt',
        status: ok ? BomLineStatus.ok : BomLineStatus.mismatch,
        notePl: ok
            ? ''
            : !inBom
                ? 'Na trasie ${_qty(scanQty)} szt., w tabeli materiałowej brak '
                    'takiej pozycji.'
                : 'Na trasie ${_qty(scanQty)} szt., w tabeli '
                    '${_qty(drawingQty)} szt.',
        noteEn: ok
            ? ''
            : !inBom
                ? 'Route has ${_qty(scanQty)} pcs, no such item in the bill '
                    'of materials.'
                : 'Route has ${_qty(scanQty)} pcs, the table '
                    '${_qty(drawingQty)} pcs.',
      ));
    }
  }

  // ── Pipe ─────────────────────────────────────────────────────────────
  final pipeByDn = <int?, (double, int)>{}; // dn → (known cuts mm, missing)
  for (final seg in segments) {
    final cur = pipeByDn[seg.dn] ?? (0.0, 0);
    pipeByDn[seg.dn] = seg.cutMm == null
        ? (cur.$1, cur.$2 + 1)
        : (cur.$1 + seg.cutMm!, cur.$2);
  }
  double? toMm(AiBomItem b) {
    final q = b.quantity;
    if (q == null) return null;
    switch (b.unit) {
      case 'M':
      case 'MTR':
      case 'MB':
        return q * 1000;
      case 'MM':
        return q;
      case 'FT':
        return q * 304.8;
      default:
        return null;
    }
  }

  final pipeBomByDn = <int?, double>{};
  final unknownUnit = <AiBomItem>[];
  for (final b in pipeItems) {
    final mm = toMm(b);
    if (mm == null) {
      unknownUnit.add(b);
      continue;
    }
    final dn = scanSizeToDn(b.size, notation);
    pipeBomByDn[dn] = (pipeBomByDn[dn] ?? 0) + mm;
  }
  final pipeBySize = !pipeBomByDn.containsKey(null) && !pipeByDn.containsKey(null);
  final pipeKeys = pipeBySize
      ? {...pipeByDn.keys, ...pipeBomByDn.keys}.toList()
      : <int?>[null];
  pipeKeys.sort((x, y) => (x ?? 0).compareTo(y ?? 0));
  if (pipeItems.isNotEmpty || segments.isNotEmpty) {
    for (final dn in pipeKeys) {
      final scanMm = pipeBySize
          ? (pipeByDn[dn]?.$1 ?? 0)
          : pipeByDn.values.fold<double>(0, (a, v) => a + v.$1);
      final missing = pipeBySize
          ? (pipeByDn[dn]?.$2 ?? 0)
          : pipeByDn.values.fold<int>(0, (a, v) => a + v.$2);
      final hasBom = pipeBySize
          ? pipeBomByDn.containsKey(dn)
          : pipeBomByDn.isNotEmpty;
      final bomMm = pipeBySize
          ? pipeBomByDn[dn]
          : (hasBom ? pipeBomByDn.values.fold<double>(0, (a, v) => a + v) : null);
      final size = dn == null ? '' : ' DN$dn';
      BomLineStatus status;
      String notePl;
      String noteEn;
      if (bomMm == null) {
        status = unknownUnit.isEmpty
            ? BomLineStatus.mismatch
            : BomLineStatus.notCompared;
        notePl = unknownUnit.isEmpty
            ? 'W tabeli materiałowej brak rury$size.'
            : 'Tabela nie podaje jednostki długości rury — nie porównuję.';
        noteEn = unknownUnit.isEmpty
            ? 'No$size pipe in the bill of materials.'
            : 'The table gives no length unit for the pipe — not compared.';
      } else {
        final tol = [kBomPipeToleranceMm, bomMm * kBomPipeAllowance]
            .reduce((a, b) => a > b ? a : b);
        final tooShort = scanMm > bomMm + 1e-6;
        final tooLong = bomMm - scanMm > tol;
        if (tooShort) {
          status = BomLineStatus.mismatch;
        } else if (missing > 0) {
          status = BomLineStatus.notCompared;
        } else {
          status = tooLong ? BomLineStatus.mismatch : BomLineStatus.ok;
        }
        final diff = bomMm - scanMm;
        notePl = [
          'Suma cięć ${_qty(scanMm / 1000)} m, w tabeli ${_qty(bomMm / 1000)} m '
              '(różnica ${_qty(diff / 1000)} m).',
          if (tooShort) 'W tabeli jest MNIEJ rury niż wychodzi z cięć.',
          if (!tooShort && tooLong && missing == 0)
            'Tabela ma więcej rury niż cięcia + ${(kBomPipeAllowance * 100).round()} % zapasu.',
          if (missing > 0) '$missing odcinków bez CUT — suma niepełna.',
        ].join(' ');
        noteEn = [
          'Cuts add up to ${_qty(scanMm / 1000)} m, the table '
              '${_qty(bomMm / 1000)} m (difference ${_qty(diff / 1000)} m).',
          if (tooShort) 'The table has LESS pipe than the cuts need.',
          if (!tooShort && tooLong && missing == 0)
            'The table has more pipe than the cuts + '
                '${(kBomPipeAllowance * 100).round()} % allowance.',
          if (missing > 0) '$missing runs without a CUT — the sum is partial.',
        ].join(' ');
      }
      lines.add(BomLine(
        labelPl: 'Rura$size',
        labelEn: 'Pipe$size',
        bomItem: pipeItems.map((b) => b.item).join(', '),
        drawingQty: bomMm == null ? null : bomMm / 1000,
        scanQty: scanMm / 1000,
        unit: 'm',
        status: status,
        notePl: notePl,
        noteEn: noteEn,
      ));
    }
  }
  return lines;
}

// ─────────────────────────────────────────────────────────────────────────
// Weld journal
// ─────────────────────────────────────────────────────────────────────────

String _fmtMm(double? v) {
  if (v == null) return '';
  var t = v.toStringAsFixed(2);
  t = t.replaceFirst(RegExp(r'0+$'), '');
  if (t.endsWith('.')) t = t.substring(0, t.length - 1);
  return t;
}

/// Journal entries for [welds] of a saved project — only for welds whose
/// run was saved, so no entry points at a cut that does not exist.
///
/// [identity] is the project's line / ISO / revision as saved (schema v22,
/// possibly corrected by the fitter on the review screen): each of its
/// fields that is filled in wins over the title block, so the journal and
/// the cut list name the same line and drawing. The spool comes from the
/// weld itself ([spoolLabels] maps its id to the printed form).
WeldJournalImport weldJournalEntries({
  required List<PlannedWeld> welds,
  List<String> excluded = const [],
  required AiScanResult scan,
  required String projectId,
  required String projectName,
  required Set<String> savedSegmentIds,
  required Iterable<WeldEntry> existing,
  required String Function() newId,
  Map<String, String> spoolLabels = const {},
  ProjectIdentity? identity,
}) {
  final tb = scan.titleBlock;
  final drawing = identity?.isoNo ?? tb.drawingNumber?.trim() ?? '';
  final line = identity?.lineNo ?? tb.lineNumber?.trim() ?? '';
  final rev = identity?.isoRev ?? tb.revision?.trim() ?? '';
  final keyBase = weldDrawingOrProject(drawing, projectName);
  final counts = <String, int>{};
  for (final weld in welds) {
    final key = weldJournalKey(keyBase, weld.number);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  final taken = <String, Set<String?>>{};
  for (final e in existing) {
    if (e.isDeleted) continue;
    final key = weldJournalKey(
        weldDrawingOrProject(e.isoDrawing, e.projectName), e.weldNo);
    if (counts[key] == 1) {
      (taken[key] ??= <String?>{}).add(e.projectId);
    }
  }
  final skippedSources = <String, Set<String?>>{};
  final candidates = <String, WeldEntry>{};
  final out = <WeldEntry>[];
  final skipped = <String>[];
  final repeated = <String>[];
  final unlinked = <String>[];
  final pendingSpools = <String>[];
  final pendingSizes = <String>[];
  for (final w in welds) {
    // Do not guess which joint owns a repeated number or attach an
    // unlocated weld to a partially saved project.
    final key = weldJournalKey(keyBase, w.number);
    if (counts[key]! > 1) {
      repeated.add(w.number);
      continue;
    }
    final requiredIds = w.headerSegmentId == null
        ? w.segmentIds
        : [w.sizeSegmentId!, w.headerSegmentId!];
    if (requiredIds.isEmpty || !requiredIds.every(savedSegmentIds.contains)) {
      unlinked.add(w.number);
      continue;
    }
    if (taken[key] case final sources?) {
      skippedSources[w.number] = sources;
      skipped.add(w.number);
      if (w.needsReview || w.needsNumberCheck ||
          w.numberAssigned || w.source != WeldSource.drawing ||
          sources.contains(null)) {
        continue;
      }
    }
    if (w.needsSpoolCheck) pendingSpools.add(w.number);
    if (w.needsSizeCheck) pendingSizes.add(w.number);
    if (w.needsReview) continue;
    final nde = <NdtMethod, WeldNdt>{};
    for (final m in NdtMethod.values) {
      if ((w.nde ?? '').toUpperCase().contains(m.code)) {
        nde[m] = const WeldNdt(scope: NdtScope.required);
      }
    }
    final position =
        kWeldPositions.contains(w.position?.toUpperCase()) ? w.position!.toUpperCase() : '';
    final entry = WeldEntry(
      id: newId(),
      weldNo: w.number,
      cutSlot: 'scan',
      projectName: projectName,
      projectId: projectId,
      pipeName: line,
      isoDrawing: drawing,
      isoRev: rev,
      spool: w.spoolId == null ? '' : (spoolLabels[w.spoolId] ?? w.spoolId!),
      jointType: WeldJointType.values.contains(w.jointType) ? w.jointType : '',
      shopField: w.location == 'field'
          ? WeldLocation.field
          : (w.location == 'shop' ? WeldLocation.shop : ''),
      position: position,
      material: tb.material?.trim() ?? '',
      od: _fmtMm(w.odMm),
      headerOd: _fmtMm(w.headerOdMm),
      t: _fmtMm(w.wallMm),
      // A joint type (BW, SW...) says nothing about mechanization. Do not
      // let the manual-entry form default appear as a fact on a scan PDF.
      weldType: '',
      method: '',
      welder: '',
      date: '',
      notes: [
        'Ze skanu ISO',
        if (w.reviewedFrom != null)
          w.reviewedFrom == w.number
              ? 'numer potwierdzony'
              : 'odczyt ${w.reviewedFrom}, po korekcie ${w.number}'
        else if (w.numberAssigned || w.source != WeldSource.drawing)
          'numer nadany automatycznie',
        if (w.dn != null) 'DN${w.dn}',
      ].join(' · '),
      status: WeldStatus.pending,
      pwhtRequired: w.pwht,
      ndt: nde,
    );
    if (taken.containsKey(key)) {
      candidates[w.number] = entry;
    } else {
      out.add(entry);
    }
  }
  return WeldJournalImport(keyBase,
      candidates: candidates,
      toInsert: out,
      skipped: skipped,
      skippedSources: skippedSources,
      excluded: excluded,
      repeated: repeated,
      unlinked: unlinked,
      pendingSpools: pendingSpools,
      pendingSizes: pendingSizes);
}
