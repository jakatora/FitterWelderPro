import 'dart:convert';
import 'dart:math' as math;

import 'iso_dimension_locations.dart' show IsoDimensionTrace;
import 'iso_scanner_ai.dart';
import 'scan_geometry.dart';
import 'scan_graph.dart' show isTeeComponent, normaliseScanType, outwardAt;
import 'scan_to_project.dart';

/// The heading through the elbow if there were no bend, in the source
/// run's fromId-to-toId direction. Reversing the view never changes it.
class ScanOffsetBend {
  final String elbowId;
  final double expected;
  final Vec3 _straight;
  const ScanOffsetBend._(this.elbowId, this.expected, this._straight);

  double angle(String code) {
    final vector = ScanDirections._vector(code);
    return vector == null ? double.nan : bendAngleDeg(_straight, vector);
  }

  bool fits(String code) =>
      (angle(code) - expected).abs() <= kAngleToleranceDeg;
}

/// Direction is from fromId to toId, independent of flow or list order.
/// Only explicit choices are stored. No changes to the evidence envelope.
class ScanDirections {
  static const axes = ['N', 'S', 'E', 'W', 'UP', 'DOWN'];
  static const diagonals = [
    'NE',
    'NW',
    'SE',
    'SW',
    'E+UP',
    'W+UP',
    'N+UP',
    'S+UP',
    'E+DOWN',
    'W+DOWN',
    'N+DOWN',
    'S+DOWN',
  ];

  /// Only the review overlay may replace one incomplete projection, and
  /// only for this exact ISO length confirmed along the pipe by the fitter.
  final Map<String, double> travelMm;
  final Map<String, String> runs, ports;

  /// Source stroke ID to confirmed outward direction. Kept apart from
  /// ordinary ports so unchecking restores the original pipe and its gap.
  final Map<String, String> outlets;

  /// Acknowledgement only. A fixed slope is never an axis override.
  final Map<String, String> checkedSlopes;
  const ScanDirections(
      {this.runs = const {},
      this.ports = const {},
      this.outlets = const {},
      this.checkedSlopes = const {},
      this.travelMm = const {}});
  bool get isEmpty =>
      runs.isEmpty &&
      ports.isEmpty &&
      outlets.isEmpty &&
      travelMm.isEmpty &&
      checkedSlopes.isEmpty;

  /// Confirming the same heading must not rotate the preview.
  bool changesRunDirections(AiScanResult source) => source.segments.any((s) =>
      runs.containsKey(s.id) &&
      (travelMm.containsKey(s.id) || heading(s.direction) != runs[s.id]));

  static Vec3? _vector(String code) {
    if (!diagonals.contains(code)) return axisVector(code);
    final pair = code.contains('+') ? code.split('+') : code.split('');
    return (axisVector(pair.first)! + axisVector(pair.last)!).unit;
  }

  static Object _direction(String code) {
    if (!diagonals.contains(code)) return code;
    final v = _vector(code)!;
    return {'x': v.x, 'y': v.y, 'z': v.z};
  }

  static String? heading(Object? direction) {
    final v = directionVector(direction);
    if (v == null) return null;
    return axis(direction) ??
        diagonals
            .where((code) => _vector(code)!.dot(v) > .99999999)
            .firstOrNull;
  }

  static bool canConfirmTravel(AiSegment s) {
    if (s.auxiliary ||
        s.projections.length != 1 ||
        (s.slope ?? '').trim().isNotEmpty ||
        scanDimensionMismatch(s)) {
      return false;
    }
    final mm = scanDimensionMm(s);
    final entry = s.projections.entries.single;
    return mm != null &&
        entry.value.isFinite &&
        entry.value > 0 &&
        axisVector(entry.key) != null &&
        (s.userConfirmed || (entry.value - mm).abs() < .001);
  }

  ScanDirections withoutTravel(String id) {
    if (!travelMm.containsKey(id)) return this;
    return ScanDirections(
        runs: {...runs}..remove(id),
        ports: ports,
        outlets: outlets,
        travelMm: {...travelMm}..remove(id));
  }

  static String? axis(Object? value) {
    final v = directionVector(value);
    if (v == null) return null;
    return axes
        .where((key) => axisVector(key)!.dot(v) > 0.99999999)
        .firstOrNull;
  }

  static bool canEdit(AiSegment s) =>
      !s.auxiliary &&
      s.projections.isEmpty &&
      (s.slope ?? '').trim().isEmpty &&
      (directionVector(s.direction) == null || axis(s.direction) != null);

  /// A 45-degree vector inferred from the image is not a measured
  /// triangle. Only allow a replacement when the scan actually asks to
  /// check its direction. Keep measured slopes and incomplete legs locked.
  static bool canReviewVector(AiSegment s, Set<String> pending) =>
      !s.auxiliary &&
      s.id.isNotEmpty &&
      pending.contains(s.id) &&
      s.projections.isEmpty &&
      s.partialProjections.isEmpty &&
      !s.projectionsConfirmed &&
      (s.slope ?? '').trim().isEmpty &&
      diagonals.contains(heading(s.direction));

  /// Constrain a named tee outlet only when the two known through arms
  /// leave the same fitting in opposite directions. A sheet has no depth
  /// cue that can determine which of the remaining headings is correct.
  Map<String, ({String tee, Set<String> choices})> teeChoices(
      AiScanResult scan) {
    final guides = <String, ({String tee, Set<String> choices})>{};
    final pipes = <String, AiSegment>{};
    final incident = <String, Set<String>>{};
    final seen = <String>{};
    for (final s in scan.segments) {
      if (s.auxiliary || outlets.containsKey(s.id)) continue;
      if (s.id.isEmpty || pipes.containsKey(s.id)) return {};
      pipes[s.id] = s;
      for (final id in [s.fromId, s.toId].whereType<String>()) {
        (incident[id] ??= <String>{}).add(s.id);
      }
    }
    for (final tee in scan.components) {
      if (!seen.add(tee.id)) return {};
      final branch = tee.branchId;
      if (!isTeeComponent(tee) ||
          normaliseScanType(tee.type) == 'cross' ||
          tee.angleDeg != null && tee.angleDeg != 90 ||
          branch == null ||
          tee.id.isEmpty ||
          tee.runIds.length != 2 ||
          tee.runIds.toSet().length != 2 ||
          tee.runIds.contains(branch) ||
          incident[tee.id]?.length != 3 ||
          !incident[tee.id]!.containsAll([...tee.runIds, branch]) ||
          pipes[branch]!.fromId == pipes[branch]!.toId) {
        continue;
      }
      Vec3? arm(String id) {
        final s = pipes[id]!;
        if (s.fromId == s.toId ||
            s.partialProjections.isNotEmpty ||
            (s.slope ?? '').trim().isNotEmpty ||
            s.projections.length == 1 && !travelMm.containsKey(id)) {
          return null;
        }
        final code = runs[id];
        if (code == null) return outwardAt(s, tee.id);
        final v = _vector(code);
        return v == null || s.fromId == tee.id ? v : -v;
      }

      final a = arm(tee.runIds.first), b = arm(tee.runIds.last);
      if (a == null || b == null || a.dot(b) > -math.cos(math.pi / 180)) {
        continue;
      }
      final choices = {
        for (final code in [...axes, ...diagonals])
          if (a.dot(_vector(code)!).abs() < math.sin(math.pi / 180) &&
              b.dot(_vector(code)!).abs() < math.sin(math.pi / 180))
            code
      };
      if (choices.isEmpty) continue;
      if (guides.containsKey(branch)) return {};
      guides[branch] = (tee: tee.id, choices: choices);
    }
    return guides;
  }

  static Set<String> terminalPorts(AiScanResult scan) {
    final degree = <String?, int>{};
    for (final s in scan.segments.where((s) => !s.auxiliary)) {
      for (final id in [s.fromId, s.toId]) {
        degree[id] = (degree[id] ?? 0) + 1;
      }
    }
    return {
      for (final c in scan.components)
        if (c.id.isNotEmpty &&
            degree[c.id] == 1 &&
            scanToolName(c) == 'elbow90' &&
            (c.angleDeg == null || c.angleDeg == 90) &&
            (directionVector(c.freeDirection) == null ||
                axis(c.freeDirection) != null))
          c.id
    };
  }

  /// Only the fitter can decide whether an undimensioned open stroke
  /// depicts the outlet of an elbow. Never suppress an actual measurement,
  /// a weld mark, a spool assignment or a second attached component.
  static Map<String, String> outletCandidates(AiScanResult scan) {
    final parts = <String, AiComponent>{};
    final incident = <String, List<AiSegment>>{};
    final raw = scan.envelope?['result'];
    final printed = <String>{
      if (raw is Map && raw['segments'] is List)
        for (final row in (raw['segments'] as List).whereType<Map>())
          if (row['dimensionLine'] != null) row['id'].toString(),
    };
    for (final c in scan.components) {
      if (parts.containsKey(c.id)) return {};
      parts[c.id] = c;
    }
    final ids = <String>{};
    for (final s in scan.segments) {
      if (!ids.add(s.id)) return {};
      if (s.auxiliary) continue;
      for (final id in [s.fromId, s.toId]) {
        if (id != null && id.isNotEmpty) (incident[id] ??= []).add(s);
      }
    }
    final eligible = <String, String>{};
    for (final s in scan.segments) {
      if (s.id.isEmpty ||
          !canEdit(s) ||
          s.userConfirmed ||
          (s.confidence != AiConfidence.low &&
              s.confidence != AiConfidence.unknown) ||
          s.dimensionMm != null ||
          (s.rawDimension ?? '').trim().isNotEmpty ||
          (s.spoolId ?? '').isNotEmpty ||
          printed.contains(s.id) ||
          (s.fromId == null) == (s.toId == null)) {
        continue;
      }
      final id = s.fromId ?? s.toId!;
      final c = parts[id], legs = incident[id];
      if (c == null ||
          scanToolName(c) != 'elbow90' ||
          c.freeDirection != null ||
          (c.angleDeg != null && c.angleDeg != 90) ||
          c.weldNo != null ||
          c.weldType != null ||
          legs == null ||
          legs.length != 2 ||
          c.branchId != null ||
          (s.fromId == null ? s.refFrom : s.refTo)?.toUpperCase() == 'FACE' ||
          (s.fromId == null ? s.refTo : s.refFrom)?.toUpperCase() == 'EOP') {
        continue;
      }
      final main = legs.firstWhere((other) => other != s);
      if (!canEdit(main) ||
          (scanDimensionMm(main) ?? 0) <= 0 ||
          (s.dn != null && main.dn != null && s.dn != main.dn)) {
        continue;
      }
      if (scan.weldMarks.any((m) => m.betweenIds.contains(s.id)) ||
          scan.elevationPoints.any((p) => p.atId == s.id) ||
          scan.overallDimensions
              .any((d) => d.fromId == s.id || d.toId == s.id) ||
          scan.components.any((part) =>
              part.connectedTo.contains(s.id) ||
              part.branchId == s.id ||
              (part != c && part.runIds.contains(s.id)))) {
        continue;
      }
      eligible[s.id] = id;
    }
    return eligible;
  }

  /// Same involution for reading source codes and writing route edits.
  static String opposite(String code) {
    final v = _vector(code);
    if (v == null) throw FormatException('Unknown direction', code);
    return [...axes, ...diagonals]
        .singleWhere((other) => _vector(other)!.dot(v) < -.99999999);
  }

  /// A stroke ending AT the elbow points opposite to the free outlet.
  static String? outward(AiSegment s, Object? direction) {
    final code = axis(direction);
    if (s.fromId != null) return code;
    return code == null ? null : opposite(code);
  }

  /// Allowed compass choices for a free 90° elbow. Match the preview's
  /// projection priority and one-degree angular tolerance. A missing axis
  /// cannot rule out any choice. An empty set means no cardinal axis fits.
  Set<String>? perpendicularAxes(AiSegment main) {
    final edit = runs[main.id];
    final direction = edit != null
        ? _vector(edit)
        : projectionVector(main.projections)?.unit ??
            directionVector(main.direction);
    if (direction == null) return null;
    return {
      for (final code in axes)
        if (direction.dot(axisVector(code)!).abs() < math.sin(math.pi / 180))
          code,
    };
  }

  /// Compare a proposed offset with the neighbouring runs as currently
  /// edited. Ignore ambiguous joins, folded outlets and unknown headings.
  /// Several planes can produce the same bend, so never select one here.
  Map<String, List<ScanOffsetBend>> offsetBends(AiScanResult scan) {
    final result = <String, List<ScanOffsetBend>>{};
    final incident = <String, List<AiSegment>>{};
    final ids = <String>{};
    for (final s in scan.segments) {
      if (s.auxiliary || outlets.containsKey(s.id)) continue;
      if (s.id.isEmpty || !ids.add(s.id)) return {};
      for (final node in [s.fromId, s.toId]) {
        if (node != null && node.isNotEmpty) (incident[node] ??= []).add(s);
      }
    }
    final seen = <String>{};
    for (final c in scan.components) {
      if (!seen.add(c.id)) return {};
      final pair = incident[c.id];
      if (pair == null || pair.length != 2 || pair.first == pair.last) continue;
      final tool = scanToolName(c);
      if (tool != 'elbow45' && tool != 'elbow90') continue;
      final degrees = c.angleDeg ?? (tool == 'elbow45' ? 45.0 : 90.0);
      if (!degrees.isFinite || degrees <= 0 || degrees > 90) continue;
      for (final s in pair) {
        final peer = s == pair.first ? pair.last : pair.first;
        final code = runs[peer.id];
        if (code == null && travelMm.containsKey(peer.id)) continue;
        final edited = code == null ? null : _vector(code);
        final away = edited == null
            ? outwardAt(peer, c.id)
            : peer.fromId == c.id
                ? edited
                : -edited;
        if (away == null) continue;
        final straight = s.fromId == c.id ? -away : away;
        (result[s.id] ??= []).add(ScanOffsetBend._(c.id, degrees, straight));
      }
    }
    return result;
  }

  // The two elbows constrain the angles, not the plane or the sign. Require
  // a separate signed slope and let the fitter compare it with the sheet.
  static final _incline = RegExp(
      r'^(RISE|UP|DROP|FALL|DOWN)\s*45(?:[.,]0+)?\s*(?:DEG|°)$',
      caseSensitive: false);

  Map<String, String> slopeEvidence(AiScanResult scan, Set<String> targets) {
    final result = <String, String>{};
    if (targets.isEmpty) return result;
    Map<String, List<ScanOffsetBend>>? bends;
    for (final s in scan.segments) {
      if (!targets.contains(s.id) ||
          s.auxiliary ||
          s.projections.isNotEmpty ||
          s.fromId == null ||
          s.toId == null ||
          s.fromId == s.toId ||
          runs.containsKey(s.id) ||
          outlets.containsKey(s.id)) {
        continue;
      }
      final slope = s.slope?.trim().toUpperCase() ?? '';
      final match = _incline.firstMatch(slope);
      if (match == null) continue;
      final code = heading(s.direction);
      final up = match[1] == 'RISE' || match[1] == 'UP';
      final mm = scanDimensionMm(s);
      if (code == null ||
          !code.endsWith(up ? '+UP' : '+DOWN') ||
          mm == null ||
          !mm.isFinite ||
          mm <= 0 ||
          scanDimensionMismatch(s) ||
          scan.segments.where((r) => r.id == s.id).length != 1) {
        continue;
      }
      bends ??= offsetBends(scan);
      final pair = bends[s.id];
      if (pair == null ||
          pair.length != 2 ||
          pair.any((b) => b.expected != 45 || !b.fits(code))) {
        continue;
      }
      result[s.id] = jsonEncode([
        scan.sourceHash,
        s.id,
        s.fromId,
        s.toId,
        code,
        slope,
        mm,
        for (final b in pair)
          [b.elbowId, b.expected, b._straight.x, b._straight.y, b._straight.z],
      ]);
    }
    return result;
  }

  String? invalidOutlet(AiScanResult scan) {
    if (outlets.isEmpty) return null;
    final candidates = outletCandidates(scan);
    for (final e in outlets.entries) {
      final id = candidates[e.key];
      if (id == null || runs.containsKey(e.key) || !axes.contains(e.value)) {
        return e.key;
      }
      final main = scan.segments
          .where((s) =>
              !s.auxiliary && s.id != e.key && (s.fromId == id || s.toId == id))
          .singleOrNull;
      if (main == null) return e.key;
      final v = runs.containsKey(main.id)
          ? _vector(runs[main.id]!)
          : directionVector(main.direction);
      if (v == null || v.dot(axisVector(e.value)!).abs() > .001) return e.key;
    }
    return null;
  }

  bool validFor(AiScanResult scan) {
    if (isEmpty) return true;
    // An override is keyed by ID. Count locked and auxiliary rows too:
    // filtering first can turn an ambiguous target into a unique one.
    final targets = <String>{};
    for (final s in scan.segments) {
      if (runs.containsKey(s.id) && !targets.add(s.id)) return false;
    }
    final eligible = terminalPorts(scan);
    bool valid(Map<String, String> edits, Iterable<String> ids,
        {bool allowDiagonal = false}) {
      final seen = <String>{};
      for (final id in ids) {
        if (edits.containsKey(id) &&
            (id.isEmpty ||
                !seen.add(id) ||
                (!axes.contains(edits[id]) &&
                    !(allowDiagonal && diagonals.contains(edits[id]))))) {
          return false;
        }
      }
      return seen.length == edits.length;
    }

    for (final entry in travelMm.entries) {
      final s = scan.segments.where((s) => s.id == entry.key).singleOrNull;
      if (s == null ||
          !runs.containsKey(s.id) ||
          !canConfirmTravel(s) ||
          entry.value != scanDimensionMm(s)) {
        return false;
      }
    }
    late final uncertain = ScanDirectionReview.forScan(scan).runs;
    return invalidOutlet(scan) == null &&
        valid(
            runs,
            scan.segments
                .where((s) =>
                    canEdit(s) ||
                    travelMm.containsKey(s.id) ||
                    runs.containsKey(s.id) && canReviewVector(s, uncertain))
                .map((s) => s.id),
            allowDiagonal: true) &&
        valid(
            ports,
            scan.components
                .where((c) => eligible.contains(c.id))
                .map((c) => c.id));
  }

  AiScanResult apply(AiScanResult scan) {
    if (isEmpty) return scan;
    if (!validFor(scan)) {
      throw const FormatException('Incompatible scan directions');
    }
    final candidates =
        outlets.isEmpty ? const <String, String>{} : outletCandidates(scan);
    final terminal = {
      for (final e in outlets.entries) candidates[e.key]!: e.value
    };
    return scan.copyWith(segments: [
      for (final s in scan.segments)
        if (!outlets.containsKey(s.id))
          if (!s.auxiliary && runs.containsKey(s.id))
            s.copyWith(
                direction: _direction(runs[s.id]!),
                // A direction edit must never clear a conflicting OCR reading
                // or raise the confidence of an unverified dimension.
                projections: travelMm.containsKey(s.id) ? const {} : null)
          else
            s
    ], components: [
      for (final c in scan.components)
        if (terminal.containsKey(c.id))
          c.copyWith(
              freeDirection: terminal[c.id],
              runIds: c.runIds.where((id) => !outlets.containsKey(id)).toList())
        else if (ports.containsKey(c.id))
          c.copyWith(freeDirection: ports[c.id])
        else
          c
    ]);
  }
}

/// Orientation in the currently upright view. A dimension line has no
/// intrinsic sign, so it can suggest an axis but never a direction of travel.
enum SheetNorth {
  upRight,
  upLeft,
  downRight,
  downLeft;

  static SheetNorth? inferred(AiScanResult scan) {
    final text = scan.northArrow?.trim().toLowerCase() ?? '';
    final rotation = RegExp(r'rotat|rotac|obró|obro', caseSensitive: false);
    final uncertain = RegExp(
        r'\?|unclear|unknown|missing|uncertain|\bnot\b|brak|niepewn|ambig|assum|possibly|probably|unsure');
    if (text.isEmpty ||
        uncertain.hasMatch(text) ||
        rotation.hasMatch(text) ||
        scan.uncertainty.any(rotation.hasMatch) ||
        scan.warnings.any(rotation.hasMatch)) {
      return null;
    }
    final matches = RegExp(r'\b(up|down)[ -](right|left)\b').allMatches(text);
    final match = matches.singleOrNull;
    if (match == null) return null;
    return switch ((match[1], match[2])) {
      ('up', 'right') => upRight,
      ('up', 'left') => upLeft,
      ('down', 'right') => downRight,
      ('down', 'left') => downLeft,
      _ => null,
    };
  }
}

/// Shared only while one 3D preview is open. Rotating a verified sheet is
/// a view preference, independent of committing or cancelling a pipe edit.
class ScanSheetView {
  ScanSheetView(AiScanResult scan)
      : _hash = scan.sourceHash,
        north = SheetNorth.inferred(scan);

  final String? _hash;
  int _turns = 0;
  int get turns => _turns;
  SheetNorth? north;

  void rotateTo(int value) {
    _turns = value % 4;
    north = null;
  }

  ScanDirectionReview review(AiScanResult scan) => _hash == scan.sourceHash
      ? ScanDirectionReview.forScan(scan,
          north: north, turns: turns, inferNorth: false)
      : ScanDirectionReview.forScan(scan);
}

enum SheetAxis {
  northSouth,
  eastWest,
  vertical;

  bool includes(String code) => switch (this) {
        northSouth => code == 'N' || code == 'S',
        eastWest => code == 'E' || code == 'W',
        vertical => code == 'UP' || code == 'DOWN',
      };

  static SheetAxis? forRun(
      AiScanResult scan, AiSegment run, SheetNorth north, int turns) {
    final size = scan.envelope?['isoInputSize'];
    if (size is! List ||
        size.length != 2 ||
        !size.every((n) => n is int && n > 0 && n <= 4096) ||
        !ScanDirections.canEdit(run) ||
        run.id.isEmpty ||
        scan.printConflicts.contains(run.id)) {
      return null;
    }
    final trace = IsoDimensionTrace.forPart(scan, run.id);
    if (trace == null) return null;
    final dx = (trace.b.dx - trace.a.dx) * (size[0] as int);
    final dy = (trace.b.dy - trace.a.dy) * (size[1] as int);
    if (dx * dx + dy * dy < 32 * 32) return null;
    final angle = (math.atan2(dy, dx) * 180 / math.pi + 90 * (turns % 4)) % 180;
    // Leave a dead zone between the three conventional isometric axes.
    if ((angle - 90).abs() <= 12) return vertical;
    final rising = (angle - 150).abs() <= 14;
    if (!rising && (angle - 30).abs() > 14) return null;
    final northRisesRight =
        north == SheetNorth.upRight || north == SheetNorth.downLeft;
    return rising == northRisesRight ? northSouth : eastWest;
  }
}

/// A direction inferred from a drawing may need checking even when its
/// length is reliable. Never turn this advisory into a CUT confirmation.
class ScanDirectionReview {
  final AiScanResult _source;
  final Set<String> runs, ports;
  final Map<String, SheetAxis> axes;
  final Map<String, AiSegment> terminalRuns;
  const ScanDirectionReview._(
      this._source, this.runs, this.ports, this.axes, this.terminalRuns);

  // Keep old drafts readable. A stale selection needs review, not a
  // rejection of the whole draft in ScanDirections.validFor.
  bool needsPort(String id, ScanDirections edits) {
    final chosen = edits.ports[id];
    if (chosen == null) return true;
    final run = terminalRuns[id];
    return run != null &&
        edits.perpendicularAxes(run)?.contains(chosen) == false;
  }

  static final _axis = RegExp(
      r'kierun|zwrot odcink|strzałk\w* (?:północ|n\b)|orientacj\w* (?:rysunk|osi)|\bdirections?\b|\bheading\b|north arrow|compass|richtung|nordpfeil|rzuty segment|projection angle');
  static final _flow =
      RegExp(r'przepływ|flow direction|direction of flow|flussrichtung');
  static final _outlet =
      RegExp(r'wylot|outlet|free port|free end of (?:an? )?elbow');
  static final _doubt = RegExp(
      r'niepewn|pewno|wywniosk|sprawd|weryfik|niejednozn|brak|nieczytel|nie podano|uncertain|unknown|missing|assum|infer|ambig|verify|check|unclear|not shown|confidence|unklar|unsicher');
  static final _identifier = RegExp(r'[a-z0-9_]+(?:[-.][a-z0-9_]+)*');

  factory ScanDirectionReview.forScan(AiScanResult scan,
      {SheetNorth? north, int turns = 0, bool inferNorth = true}) {
    final ids = {
      for (final s in scan.segments)
        if (!s.auxiliary && s.id.isNotEmpty) s.id
    };
    final runs = <String>{};
    // A terminal elbow has no second dimensioned run to verify which
    // side its outlet faces. Even a high-confidence reading can be flipped.
    final ports = ScanDirections.terminalPorts(scan);
    void collect(String message, {required bool warning}) {
      final text = message.toLowerCase();
      if (!_axis.hasMatch(text) ||
          _flow.hasMatch(text) ||
          (warning && !_doubt.hasMatch(text))) {
        return;
      }
      // Outlet warnings concern the ports already listed above.
      if (_outlet.hasMatch(text)) return;
      final tokens = _identifier.allMatches(text).map((m) => m[0]!).toSet();
      // A one-letter ID such as N may just be the north arrow.
      final named = ids
          .where((id) => id.length > 1 && tokens.contains(id.toLowerCase()))
          .toSet();
      // A fitter who supplied the signed legs has answered this specific
      // question. Keep unrelated bearings and general compass warnings.
      if (named.isNotEmpty &&
          RegExp(r'rzuty segment|projection angle').hasMatch(text) &&
          !RegExp(r'kierun|zwrot|północ|north|heading|orientacj|direction')
              .hasMatch(text)) {
        for (final id in named) {
          final part = scan.segments.where((s) => s.id == id).singleOrNull;
          if (part != null &&
              part.projectionsConfirmed &&
              part.userConfirmed &&
              scanTravelAligned(part) &&
              !scanProjectionMismatch(part)) {
            continue;
          }
          runs.add(id);
        }
        return;
      }
      runs.addAll(named.isEmpty ? ids : named);
    }

    for (final note in scan.uncertainty) {
      collect(note, warning: false);
    }
    for (final note in scan.warnings) {
      collect(note, warning: true);
    }
    final bearing =
        north ?? (inferNorth && turns == 0 ? SheetNorth.inferred(scan) : null);
    final axes = <String, SheetAxis>{};
    if (bearing != null) {
      for (final s in scan.segments) {
        final code = ScanDirections.axis(s.direction);
        if (code == null) continue;
        final axis = SheetAxis.forRun(scan, s, bearing, turns);
        if (axis == null) continue;
        axes[s.id] = axis;
        if (!axis.includes(code)) runs.add(s.id);
      }
    }
    final terminalRuns = <String, AiSegment>{};
    for (final s in scan.segments) {
      if (s.auxiliary) continue;
      for (final id in [s.fromId, s.toId]) {
        if (id != null && ports.contains(id)) terminalRuns[id] = s;
      }
    }
    return ScanDirectionReview._(
        scan,
        Set.unmodifiable(runs),
        Set.unmodifiable(ports),
        Map.unmodifiable(axes),
        Map.unmodifiable(terminalRuns));
  }

  int pending(ScanDirections edits) => pendingIds(edits).length;

  List<String> pendingIds(ScanDirections edits) {
    final evidence = edits.checkedSlopes.isEmpty
        ? const <String, String>{}
        : edits.slopeEvidence(_source, runs);
    return [
      for (final id in runs)
        if (!edits.runs.containsKey(id) &&
            !edits.outlets.containsKey(id) &&
            (evidence[id] == null || edits.checkedSlopes[id] != evidence[id]))
          id,
      for (final id in ports)
        if (needsPort(id, edits)) id,
    ];
  }
}
