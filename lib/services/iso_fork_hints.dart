part of 'iso_dimension_locations.dart';

// For each directed pipe, classify the connections at both ends. The
// order of strokes, the camera angle and the OCR values carry no identity.
enum _Port { open, elbow, through, branch }

typedef _Leg = ({IsoDotLine span, Offset start, Offset end});

/// A short stroke at a verified junction. It describes only the start
/// and direction of an outlet. It cannot provide a measurement or a pin.
class IsoOutletOrigin {
  const IsoOutletOrigin._(this.id, this.joint, this.stroke, this._hash,
      {this.previewOnly = false});
  final bool previewOnly;
  final String id, joint, _hash;
  final IsoDotLine stroke;

  bool matches(AiScanResult scan) {
    final part = scan.segments.where((p) => p.id == id).singleOrNull;
    return scan.sourceHash == _hash &&
        part != null &&
        !part.auxiliary &&
        part.printLink == null &&
        !scan.printConflicts.contains(id) &&
        !scan.isAnglePrint(id) &&
        !scan.printUnlocated(id) &&
        (part.fromId == joint &&
                (part.toId == null || scan.openEndName(part.toId) != null) ||
            part.toId == joint &&
                (part.fromId == null ||
                    scan.openEndName(part.fromId) != null)) &&
        scan.components
                .where((c) => c.id == joint && c.type == 'tee')
                .singleOrNull
                ?.branchId ==
            id;
  }
}

/// Allow exactly one unmeasured terminal. All complete mappings must put
/// the detected stroke at the same open tee outlet. Reject a crossing,
/// an internal leg and an end that already has an AI dimension or mark.
IsoOutletOrigin? locateIsoOutlet(
  AiScanResult scan,
  IsoSheetLines sheet,
  IsoLocations clear,
  IsoLocations observed,
  IsoDotLine stroke,
) {
  final hash = scan.sourceHash;
  final result = scan.envelope?['result'];
  if (hash == null ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      !needsIsoPrintHints(scan) ||
      result is! Map ||
      result['segments'] is! List ||
      sheet.pipes.containsKey(stroke) ||
      sheet.lines.contains(stroke) ||
      [stroke.a, stroke.b].any(
          (p) => !p.isFinite || p.dx < 0 || p.dx > 1 || p.dy < 0 || p.dy > 1)) {
    return null;
  }
  final rows = (result['segments'] as List).whereType<Map>().toList();
  final anchor = _IsoAnchors(scan, sheet, clear, rows);
  final missing = {for (final p in anchor.parts.where(_missingPrint)) p.id};
  if (anchor.parts.length < 3 ||
      anchor.parts.length > 32 ||
      !scan.components
          .any((c) => c.type == 'tee' && missing.contains(c.branchId))) {
    return null;
  }
  final map = anchor
      ._withStroke(stroke, rows)
      ._treeOptions(missing, observed, sampled: true);
  final entry = map.entries.where((e) => e.value.contains(stroke)).singleOrNull;
  if (entry == null || entry.value.length != 1) {
    // A real scan may have lengths without dimensionLine coordinates and
    // an uncertain 3D direction. Only point out the tee for manual review.
    if (missing.length != 1 || map.isNotEmpty) return null;
    return anchor._unmarkedOutlet(missing.single, stroke, hash, rows, observed);
  }
  final part = anchor.parts.singleWhere((p) => p.id == entry.key);
  final node = part.fromId ?? part.toId;
  final raw = rows.where((r) => r['id'] == part.id).singleOrNull;
  if (node == null ||
      raw == null ||
      raw['dimensionLine'] != null ||
      raw['dimensionMm'] != null) {
    return null;
  }
  final proof = IsoOutletOrigin._(part.id, node, stroke, hash);
  return proof.matches(scan) ? proof : null;
}

/// Locate printed ISO lengths when the scan provided the route but no
/// coordinates. Require a complete mapping of pipe legs and witness arms.
/// A number can reject an incompatible placement, never identify a leg on
/// its own. Only spans shared by every remaining solution can be shown.
/// These traces are for photo review, never automatic cut approval.
Map<String, IsoDimensionTrace> locateIsoTreePrints(
  AiScanResult scan,
  IsoLocations observed,
  IsoLocations clear,
  IsoSheetLines sheet, {
  List<Rect> angles = const [],
}) {
  final options = _treePlacements(scan, observed, clear, sheet, angles: angles);
  return Map.unmodifiable({
    for (final entry in options.entries)
      if (entry.value.singleOrNull case final trace?) entry.key: trace,
  });
}

Map<String, List<IsoDimensionTrace>> _treePlacements(
  AiScanResult scan,
  IsoLocations observed,
  IsoLocations clear,
  IsoSheetLines sheet, {
  List<Rect> angles = const [],
  Map<String, IsoDimensionTrace> pins = const {},
  bool manual = false,
}) {
  final hash = scan.sourceHash;
  final result = scan.envelope?['result'];
  final offset = _offsetWithPrints(scan);
  if (hash == null ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      result is! Map ||
      result['segments'] is! List ||
      result['titleBlock'] is! Map ||
      result['titleBlock']['units']?.toString().trim().toLowerCase() != 'mm' ||
      scan.titleBlock.units.trim().toLowerCase() != 'mm' ||
      scan.isError ||
      scan.printConflicts.isNotEmpty ||
      !(scan.components.any((c) => c.type == 'tee') || offset)) {
    return const {};
  }
  final parts = scan.segments.where((s) => !s.auxiliary).toList();
  if (parts.length < 3 ||
      parts.length > 32 ||
      sheet.pipes.length < parts.length) {
    return const {};
  }
  final rows = (result['segments'] as List).whereType<Map>().toList();
  final loose = <String>{};
  final expected = <String, double>{};
  final topology = <AiSegment>[];
  for (final s in parts) {
    final row = rows.where((r) => r['id'] == s.id).singleOrNull;
    if (row == null ||
        row['fromId'] != s.fromId ||
        row['toId'] != s.toId ||
        row['refFrom'] != s.refFrom ||
        row['refTo'] != s.refTo ||
        (offset && !manual && row['dimensionLine'] != null) ||
        (s.userConfirmed || s.printLink != null) &&
            (!offset ||
                !s.userConfirmed ||
                s.printLink == null ||
                row['dimensionMm'] != null ||
                row['rawDimension'] != null) ||
        scan.printUnlocated(s.id) ||
        scan.isAnglePrint(s.id) ||
        s.projections.isNotEmpty ||
        s.partialProjections.isNotEmpty ||
        s.projectionsConfirmed ||
        (s.slope ?? '').trim().isNotEmpty &&
            !(offset &&
                s.fromId != null &&
                s.toId != null &&
                s.dimensionMm != null &&
                !s.userConfirmed)) {
      return const {};
    }
    if (s.printLink != null) {
      topology.add(s);
      // The fitter has located this leg. _fixedSpans will check its source,
      // original number, witness points and physical stroke again.
      continue;
    }
    if (row['dimensionLine'] == null) {
      loose.add(s.id);
    } else if (IsoDimensionTrace.forPart(scan, s.id) == null) {
      return const {};
    }
    if (_missingPrint(s)) {
      if (row['dimensionMm'] != null || row['rawDimension'] != null) {
        return const {};
      }
    } else {
      if (!_checkablePrint(s) || s.confidence != AiConfidence.high) {
        return const {};
      }
      expected[s.id] = scanDimensionMm(s)!;
    }
    // A named EOP is an isolated ray for matching only. Keep the actual
    // endpoint unresolved in the scan until the fitter accepts it.
    String? node(String? id) => scan.openEndName(id) == null ? id : null;
    topology.add(s.copyWith(fromId: node(s.fromId), toId: node(s.toId)));
  }
  if (loose.isEmpty || expected.isEmpty) return const {};
  final labels = <IsoDotLine, IsoDimensionTrace>{};
  final seen = <IsoDotLine?>{
    for (final box in angles) isoPrintedSpan(sheet.lines, box.center),
  };
  for (final entry in observed.entries) {
    for (final box in entry.value) {
      final span = isoPrintedSpan(sheet.lines, box.center);
      if (span == null || !sheet.pipes.containsKey(span)) continue;
      if (!seen.add(span)) {
        labels.remove(span);
        continue;
      }
      final mm = entry.key;
      if (mm.isFinite && mm > 0 && clear[mm]?.contains(box) == true) {
        labels[span] = IsoDimensionTrace(span.a, span.b, box.center, mm, hash);
      }
    }
  }
  // The fitter can compare two verified prints even if one different
  // arm has no OCR text. Never relax automatic placement, accept a
  // disputed line, or use an unlabelled span as a selectable option.
  final partial = manual &&
      !offset &&
      expected.length == parts.length &&
      labels.length + 1 == expected.length &&
      !seen.contains(null) &&
      seen.length == labels.length;
  if (!partial && labels.length < expected.length) return const {};
  final graph =
      _IsoAnchors(scan.copyWith(segments: topology), sheet, clear, rows);
  if (offset) {
    // All three labels and the two physical elbows must be visible.
    // The middle alone cannot identify the starting end.
    if (labels.length != 3 || graph.uniqueRole() == null) return const {};
  }
  final options = graph._treeOptions(loose, observed, accepts: (part, line) {
    final mm = expected[part.id];
    final pin = pins[part.id];
    if (pin != null && (pin.a != line.a || pin.b != line.b)) return false;
    return mm == null ||
        labels[line]?.mm == mm ||
        partial &&
            !seen.contains(line) &&
            !labels.values.any((t) => t.mm == mm);
  });
  return {
    for (final entry in options.entries)
      if (entry.value.every(labels.containsKey))
        entry.key: [for (final line in entry.value) labels[line]!],
  };
}

// The complete geometric check is in _treePlacements. This cheap
// preflight also allows the middle print to be the only known length.
bool _offsetWithPrints(AiScanResult scan) {
  if (scan.components.length != 2 ||
      scan.components.any((c) => c.type != 'elbow45' && c.type != 'elbow90')) {
    return false;
  }
  final parts = scan.segments.where((s) => !s.auxiliary).toList();
  return parts.length == 3 && parts.any(_checkablePrint);
}

/// An unlocated warning on one outer leg must not hide a clear middle
/// dimension. Show the competing readings without picking one. The far
/// leg becomes a suggestion only after the comparison has been settled.
Map<String, IsoDimensionTrace> reviewIsoOffsetPrints(
  AiScanResult source,
  AiScanResult review,
  IsoLocations observed,
  IsoLocations clear,
  IsoSheetLines sheet, {
  List<Rect> angles = const [],
  required Map<String, IsoDimensionTrace> disputes,
}) {
  final id = source.printConflicts.singleOrNull;
  final hash = source.sourceHash;
  if (id == null ||
      hash == null ||
      review.sourceHash != hash ||
      !needsIsoPrintHints(source) ||
      !_offsetWithPrints(source) ||
      source.isError ||
      sheet.pipes.length != 3 ||
      source.segments.length != 3 ||
      review.segments.length != 3 ||
      source.segments.where(_missingPrint).length != 2) {
    return const {};
  }
  final result = source.envelope?['result'];
  if (result is! Map || result['segments'] is! List) {
    return const {};
  }
  final rows = (result['segments'] as List).whereType<Map>().toList();
  final known = source.segments.where((s) => s.id == id).singleOrNull;
  if (known == null ||
      known.confidence != AiConfidence.high ||
      known.dimensionMm == null ||
      !_checkablePrint(known) ||
      known.fromId != null && known.toId != null) {
    return const {};
  }
  for (final original in source.segments) {
    final row = rows.where((r) => r['id'] == original.id).singleOrNull;
    final current =
        review.segments.where((s) => s.id == original.id).singleOrNull;
    if (row == null ||
        current == null ||
        row['dimensionLine'] != null ||
        original.id != id &&
            (row['dimensionMm'] != null || row['rawDimension'] != null) ||
        original.fromId != current.fromId ||
        original.toId != current.toId ||
        original.refFrom != current.refFrom ||
        original.refTo != current.refTo ||
        original.dn != current.dn ||
        source.isAnglePrint(original.id) ||
        current.projections.isNotEmpty ||
        current.partialProjections.isNotEmpty ||
        current.projectionsConfirmed ||
        (current.slope ?? '').trim().isNotEmpty) {
      return const {};
    }
  }
  final ink = IsoPrintSearch(source, id).possibleBox(observed, sheet.lines);
  if (ink == null) {
    return const {};
  }
  final suspect = isoPrintedSpan(sheet.lines, ink.center);
  if (suspect == null ||
      !sheet.pipes.containsKey(suspect) ||
      angles.any((r) =>
          sheet.pipes.containsKey(isoPrintedSpan(sheet.lines, r.center)))) {
    return const {};
  }
  final graph = _IsoAnchors(review, sheet, clear, rows);
  final middle = graph.uniqueRole();
  if (middle == null || middle.line == suspect || middle.id == id) {
    return const {};
  }
  final placed = graph._treeOptions(
      {for (final s in review.segments) s.id}, observed,
      accepts: (part, line) => (part.id == id) == (line == suspect));
  if (placed.length != 3 || placed.values.any((v) => v.length != 1)) {
    return const {};
  }
  final readings = <IsoDotLine, List<(double, Rect)>>{};
  for (final entry in observed.entries) {
    for (final box in entry.value) {
      final span = isoPrintedSpan(sheet.lines, box.center);
      if (span != null && sheet.pipes.containsKey(span)) {
        (readings[span] ??= []).add((entry.key, box));
      }
    }
  }
  final pair = _comparisonAt(suspect, readings[suspect] ?? const [], observed,
      clear, sheet.lines, hash);
  if (pair == null || pair.chosen(known.dimensionMm!) == null) {
    return const {};
  }
  final confirmed = review.segments.singleWhere((s) => s.id == id);
  if (!confirmed.userConfirmed && confirmed.dimensionMm != known.dimensionMm) {
    return const {};
  }
  final resolved = confirmed.userConfirmed &&
      pair.chosen(confirmed.dimensionMm ?? 0) != null;
  final hints = <String, IsoDimensionTrace>{};
  for (final part in review.segments.where((p) => p.id != id)) {
    final span = placed[part.id]!.single;
    final read = readings[span]?.singleOrNull;
    if (read == null ||
        !read.$1.isFinite ||
        read.$1 <= 0 ||
        clear[read.$1]?.contains(read.$2) != true) {
      return const {};
    }
    final trace =
        IsoDimensionTrace(span.a, span.b, read.$2.center, read.$1, hash);
    if (part.userConfirmed) {
      if (part.printLink != null &&
          !part.printLink!.sameLine(trace.link.mark)) {
        return const {};
      }
      continue;
    }
    if (_missingPrint(part) && (part.id == middle.id || resolved)) {
      hints[part.id] = trace;
    }
  }
  if (!confirmed.userConfirmed) {
    // A comparison frame is not a permanent line assignment.
    disputes[id] = IsoDimensionTrace(pair.a, pair.b, pair.label, pair.mm, hash);
  }
  return hints;
}

/// User-selected photo locations. Only offer placements compatible with
/// a complete route. A choice is a bookmark, never a new CUT measurement.
class IsoPhotoPins {
  IsoPhotoPins(this._scan, this._observed, this._clear, this._sheet,
      {List<Rect> angles = const []})
      : _angles = angles;
  final AiScanResult _scan;
  final IsoLocations _observed, _clear;
  final IsoSheetLines _sheet;
  final List<Rect> _angles;
  late final _automatic =
      _treePlacements(_scan, _observed, _clear, _sheet, angles: _angles);
  late final _all = _automatic.isEmpty ? _solve(const {}) : _automatic;
  Map<String, List<IsoDimensionTrace>> _solve(
          Map<String, IsoDimensionTrace> pins) =>
      _treePlacements(_scan, _observed, _clear, _sheet,
          angles: _angles, pins: pins, manual: true);

  final _chosen = <String, IsoDimensionTrace>{};
  Map<String, List<IsoDimensionTrace>>? _remaining;
  String? _stored;
  String? get stored => _stored;
  IsoDimensionTrace? chosen(String id) => _chosen[id];
  IsoDimensionTrace? _trace(String id) =>
      _chosen[id] ?? _automatic[id]?.singleOrNull;

  bool ambiguous(String id) =>
      (_all[id]?.length ?? 0) > 1 &&
      _scan.segments.any((s) => s.id == id && _checkablePrint(s)) &&
      _scan.segments.where((s) => !s.auxiliary).every((s) =>
          _checkablePrint(s) ||
          _missingPrint(s) && _automatic[s.id]?.singleOrNull != null);

  // A separately verified leg must not block a matching pair elsewhere.
  // Stop if the fitter has assigned a different line or changed that pair.
  bool compatibleWith(Iterable<AiSegment> reviewed) {
    for (final part in reviewed) {
      final link = part.printLink;
      if (link == null) continue;
      final original = _automatic[part.id]?.singleOrNull;
      if (original == null ||
          original.hash != link.hash ||
          original.mm != link.mm ||
          !link.sameLine(original.link.mark)) {
        return false;
      }
    }
    return true;
  }

  List<IsoDimensionTrace> options(String id) {
    if (!ambiguous(id) || _chosen.containsKey(id)) return const [];
    final valid = _remaining ?? _all;
    return List.unmodifiable(valid[id] ?? const <IsoDimensionTrace>[]);
  }

  /// null [trace] removes only this bookmark. Re-evaluate the whole
  /// assignment after each change, including when restoring an archive.
  String? change(String id, IsoDimensionTrace? trace) {
    if (trace == null
        ? !_chosen.containsKey(id)
        : !options(id).contains(trace)) {
      throw StateError('ISO photo choice is no longer available');
    }
    final updated = {..._chosen};
    if (trace == null) {
      updated.remove(id);
    } else {
      updated[id] = trace;
    }
    return updated.isEmpty
        ? null
        : jsonEncode([
            for (final entry in updated.entries)
              entry.value.link.encode(entry.key),
          ]);
  }

  void restore(String? raw) {
    _stored = raw;
    _chosen.clear();
    _remaining = null;
    if (raw == null || raw.length > 32768) return;
    try {
      final rows = jsonDecode(raw);
      if (rows is! List || rows.isEmpty || rows.length > 32) return;
      final found = <String, IsoDimensionTrace>{};
      for (final row in rows) {
        if (row is! List || row.isEmpty) return;
        final id = row.first;
        if (id is! String || !ambiguous(id) || found.containsKey(id)) return;
        final link =
            IsoPrintLink.restore(row, id, _scan.sourceHash, _all[id]!.first.mm);
        if (link == null) return;
        final trace =
            _all[id]!.where((t) => t.link.mark == link.mark).singleOrNull;
        if (trace == null) return;
        found[id] = trace;
      }
      final possible = _solve(found);
      if (!found.keys.every(possible.containsKey)) return;
      _chosen.addAll(found);
      _remaining = possible;
    } on FormatException {
      // Invalid archive metadata cannot supply evidence for a line.
    }
  }
}

extension _BranchedPrints on _IsoAnchors {
  IsoOutletOrigin? _unmarkedOutlet(
    String id,
    IsoDotLine stroke,
    String hash,
    List<Map> rows,
    IsoLocations observed,
  ) {
    final tee = scan.components
        .where((f) => f.type == 'tee' && f.branchId == id)
        .singleOrNull;
    final raw = rows.where((r) => r['id'] == id).singleOrNull;
    if (tee == null ||
        tee.runIds.length != 2 ||
        tee.runIds.toSet().length != 2 ||
        tee.runIds.contains(id) ||
        raw == null ||
        raw['dimensionLine'] != null ||
        raw['dimensionMm'] != null ||
        parts.where((p) => p.fromId == tee.id || p.toId == tee.id).length !=
            3 ||
        parts.length != sheet.pipes.length + 1) {
      return null;
    }
    final proof =
        IsoOutletOrigin._(id, tee.id, stroke, hash, previewOnly: true);
    if (!proof.matches(scan)) return null;
    final contact = sheet.pipes.keys
        .where((l) => touches(sheet.pipes[l]!, stroke.a))
        .toList();
    if (contact.length != 2) return null;
    final graph = _withStroke(stroke, rows);
    final lines = graph.sheet.pipes.keys.toList();
    if (graph._paperPort(stroke, stroke.a, lines) != _Port.branch ||
        graph._paperPort(stroke, stroke.b, lines) != _Port.open ||
        contact.any((line) => _crossesTee(sheet.pipes[line]!, sheet))) {
      return null;
    }

    // Require two independently identified through arms at THIS joint.
    // One arm can have two OCR readings of the very same digits on
    // Android. This may locate a junction for display only, never decide
    // between those readings or infer a length, direction or size.
    var disputed = false;
    final used = <IsoDotLine>{};
    for (final key in tee.runIds) {
      final part = parts.where((p) => p.id == key).singleOrNull;
      if (part == null ||
          scan.sharedPrints.contains(key) ||
          scan.isAnglePrint(key) ||
          part.userConfirmed ||
          part.confidence != AiConfidence.high ||
          scanUsesProjection(part) ||
          scanDimensionMismatch(part) ||
          !(part.fromId == tee.id && part.refFrom == 'CL' ||
              part.toId == tee.id && part.refTo == 'CL')) {
        return null;
      }
      final mm = scanDimensionMm(part);
      if (mm == null ||
          parts.where((p) => scanDimensionMm(p) == mm).length != 1) {
        return null;
      }
      final box = observed[mm]?.singleOrNull;
      if (box == null) return null;
      final line = isoPrintedSpan(sheet.lines, box.center);
      if (line == null ||
          !contact.contains(line) ||
          !used.add(line) ||
          (reserved[line]?.any((owner) => owner != key) ?? false) ||
          marks[key] != null && !fits(marks[key]!, line)) {
        return null;
      }
      final others = [
        for (final entry in observed.entries)
          if (entry.key != mm)
            for (final other in entry.value)
              if (isoPrintedSpan(sheet.lines, other.center) == line)
                (entry.key, other)
      ];
      if (others.isEmpty) {
        if (clear[mm]?.singleOrNull != box ||
            conflicts.contains(key) ||
            scan.printUnlocated(key)) {
          return null;
        }
        continue;
      }
      // Preflight records the same two readings as an unlocated conflict.
      // Keep that warning on the run. Only the outlet preview uses its dot.
      if (disputed ||
          others.length != 1 ||
          conflicts.contains(key) != scan.printUnlocated(key) ||
          marks.containsKey(key)) {
        return null;
      }
      final (alt, other) = others.single;
      if (!box.contains(other.center) ||
          !other.contains(box.center) ||
          clear[mm]?.isNotEmpty == true ||
          clear[alt]?.isNotEmpty == true ||
          parts.any((p) => scanDimensionMm(p) == alt)) {
        return null;
      }
      disputed = true;
    }
    return proof;
  }

  // A transient edge for connectivity only. Never include it in
  // sheet.lines, marks, OCR reads or any other selectable evidence.
  _IsoAnchors _withStroke(IsoDotLine stroke, List<Map> rows) => _IsoAnchors(
      scan,
      (lines: sheet.lines, pipes: {...sheet.pipes, stroke: stroke}),
      clear,
      rows);

  Map<String, Set<IsoDotLine>> _outletOptions(
    Set<String> missing,
    IsoLocations observed,
    IsoOutletOrigin? outlet,
    List<Map> rows,
  ) {
    if (outlet == null || outlet.previewOnly || !outlet.matches(scan)) {
      return _treeOptions(missing, observed);
    }
    final map = _withStroke(outlet.stroke, rows)
        ._treeOptions({...missing, outlet.id}, observed, sampled: true);
    if (map[outlet.id]?.singleOrNull != outlet.stroke) return const {};
    return {
      for (final e in map.entries)
        if (e.key != outlet.id && !e.value.contains(outlet.stroke))
          e.key: e.value,
    };
  }

  // A through pair must have two opposed strokes and one common dimension
  // dot over the junction. Intersecting strokes alone do not form a tee.
  _Port? _paperPort(
    IsoDotLine span,
    Offset at,
    List<IsoDotLine> lines,
  ) {
    final contact = lines.where((l) => touches(sheet.pipes[l]!, at)).toList();
    if (contact.length == 1) return _Port.open;
    if (contact.length > 3) return null;
    final rays = <IsoDotLine, Offset>{};
    final dots = <IsoDotLine, Offset>{};
    for (final l in contact) {
      final pipe = sheet.pipes[l]!;
      final first = near(pipe.a, at);
      if (first == near(pipe.b, at)) return null;
      final ray = first ? pipe.b - pipe.a : pipe.a - pipe.b;
      rays[l] = ray / ray.distance;
      dots[l] = first ? l.a : l.b;
    }
    bool turns(Offset u, Offset v) => (u.dx * v.dy - u.dy * v.dx).abs() > .15;
    if (contact.length == 2) {
      return turns(rays.values.first, rays.values.last) ? _Port.elbow : null;
    }
    IsoMark mark(IsoDotLine l) => (a: l.a, b: l.b, label: (l.a + l.b) / 2);
    final branch = contact.where((tap) {
      final pair = contact.where((l) => l != tap);
      final a = pair.first, b = pair.last;
      final u = rays[a]!, v = rays[b]!;
      return u.dx * v.dx + u.dy * v.dy < -.985 &&
          turns(u, rays[tap]!) &&
          turns(v, rays[tap]!) &&
          near(dots[a]!, dots[b]!) &&
          shareIsoChainDot(mark(a), mark(b));
    }).singleOrNull;
    if (branch == null) return null;
    return branch == span ? _Port.branch : _Port.through;
  }

  bool _validJoint(AiComponent joint, List<AiSegment> arms) {
    final id = joint.id;
    if (joint.confidence == AiConfidence.low ||
        joint.confidence == AiConfidence.unknown) {
      return false;
    }
    final tee = joint.type == 'tee';
    if (arms.length != (tee ? 3 : 2)) return false;
    if (tee &&
        (joint.runIds.length != 2 ||
            joint.branchId == null ||
            !{...joint.runIds, joint.branchId}
                .containsAll(arms.map((a) => a.id)))) {
      return false;
    }
    final main = arms.where((a) => !tee || a.id != joint.branchId);
    final a = main.first, b = main.last;
    if (a.dn != null && b.dn != null && a.dn != b.dn) return false;
    final u = _outward(a, id)!, v = _outward(b, id)!;
    if (!tee) {
      final cos = joint.type == 'elbow45' ? math.sqrt1_2 : 0.0;
      return (u.dot(v) + cos).abs() <= .06;
    }
    final tap = arms.singleWhere((a) => a.id == joint.branchId);
    final w = _outward(tap, id)!;
    final (large, small) = scanComponentSizes(joint, scan.sizeNotation);
    final header = a.dn ?? b.dn;
    return u.dot(v) < -.985 &&
        u.dot(w).abs() < .1 &&
        v.dot(w).abs() < .1 &&
        (large == null || header == null || header == large) &&
        (small == null || tap.dn == null || tap.dn == small);
  }

  /// Enumerate complete maps only. A partial solution, an ambiguous port,
  /// a loop or exhaustion of the search budget supplies no evidence.
  Map<String, Set<IsoDotLine>> _treeOptions(
    Set<String> missing,
    IsoLocations observed, {
    bool sampled = false,
    bool Function(AiSegment, IsoDotLine)? accepts,
  }) {
    final n = parts.length;
    final joints = {for (final f in scan.components) f.id: f};
    final tees = joints.values.where((f) => f.type == 'tee').length;
    if (missing.isEmpty ||
        n < (sampled || accepts != null ? 3 : 4) ||
        n > 32 ||
        (tees == 0 && (accepts == null || n != 3)) ||
        joints.length != scan.components.length ||
        joints.containsKey('') ||
        joints.length + tees + 1 != n ||
        joints.values.any(
            (f) => !const {'tee', 'elbow45', 'elbow90'}.contains(f.type)) ||
        parts.map((p) => p.id).toSet().length != n ||
        sheet.pipes.length < n ||
        sheet.pipes.length > n + tees) {
      return const {};
    }
    final arms = <String, List<AiSegment>>{};
    final headings = <String, Vec3>{};
    for (final p in parts) {
      final u = directionVector(p.direction);
      if (u == null || p.id.isEmpty || p.fromId == p.toId) return const {};
      headings[p.id] = u;
      for (final (node, ref) in [(p.fromId, p.refFrom), (p.toId, p.refTo)]) {
        if (node == null) {
          if (ref != 'EOP') return const {};
        } else {
          if (!joints.containsKey(node) || ref != 'CL') return const {};
          (arms[node] ??= []).add(p);
        }
      }
    }
    for (final f in joints.values) {
      if (!_validJoint(f, arms[f.id] ?? const [])) return const {};
    }
    final fixed = _fixedSpans(missing, observed);
    if (fixed == null) return const {};
    final lines = sheet.pipes.keys
        .where((l) => !_crossesTee(sheet.pipes[l]!, sheet))
        .toList();
    if (lines.length != n) return const {};
    final ink = <(_Port, _Port), List<_Leg>>{};
    for (final line in lines) {
      final pipe = sheet.pipes[line]!;
      if (near(pipe.a, pipe.b)) return const {};
      final a = _paperPort(line, pipe.a, lines),
          b = _paperPort(line, pipe.b, lines);
      if (a == null || b == null) return const {};
      (ink[(a, b)] ??= []).add((span: line, start: pipe.a, end: pipe.b));
      (ink[(b, a)] ??= []).add((span: line, start: pipe.b, end: pipe.a));
    }
    _Port port(AiSegment part, String? id) {
      if (id == null) return _Port.open;
      final f = joints[id]!;
      if (f.type != 'tee') return _Port.elbow;
      return f.branchId == part.id ? _Port.branch : _Port.through;
    }

    final options = <AiSegment, List<_Leg>>{};
    for (final p in parts) {
      final key = (port(p, p.fromId), port(p, p.toId));
      final pin = fixed[p.id];
      final candidates = ink[key]
          ?.where((r) =>
              (accepts == null || accepts(p, r.span)) &&
              (pin != null
                  ? pin == r.span
                  : !reserved.containsKey(r.span) &&
                      !fixed.containsValue(r.span)))
          .toList();
      if (candidates == null || candidates.isEmpty) return const {};
      options[p] = candidates;
    }
    // Expand only from a known neighbour. This also rejects detached routes.
    final pending = [...parts]
      ..sort((a, b) => options[a]!.length.compareTo(options[b]!.length));
    final order = <AiSegment>[];
    final seen = <String?>{};
    while (pending.isNotEmpty) {
      final i = pending.indexWhere((p) =>
          order.isEmpty || seen.contains(p.fromId) || seen.contains(p.toId));
      if (i < 0) return const {};
      final p = pending.removeAt(i);
      order.add(p);
      if (p.fromId != null) seen.add(p.fromId);
      if (p.toId != null) seen.add(p.toId);
    }
    final placed = <AiSegment, _Leg>{};
    bool compatible(AiSegment p, _Leg leg) {
      for (final e in placed.entries) {
        final q = e.key, other = e.value;
        if (other.span == leg.span) return false;
        for (final (node, point) in [
          (p.fromId, leg.start),
          (p.toId, leg.end)
        ]) {
          if (near(point, other.start) != (node != null && node == q.fromId) ||
              near(point, other.end) != (node != null && node == q.toId)) {
            return false;
          }
        }
        final cos = headings[p.id]!.dot(headings[q.id]!);
        if (cos.abs() < .9999) continue;
        final u = leg.end - leg.start, v = other.end - other.start;
        if ((u.dx * v.dx + u.dy * v.dy) * cos.sign <
            .985 * u.distance * v.distance) {
          return false;
        }
      }
      return true;
    }

    final result = <String, Set<IsoDotLine>>{};
    var budget = 4096;
    bool walk(int i) {
      if (i == n) {
        for (final e in placed.entries) {
          if (missing.contains(e.key.id)) {
            (result[e.key.id] ??= {}).add(e.value.span);
          }
        }
        return true;
      }
      final p = order[i];
      for (final leg in options[p]!) {
        if (--budget < 0) return false;
        if (!compatible(p, leg)) continue;
        placed[p] = leg;
        if (!walk(i + 1)) return false;
        placed.remove(p);
      }
      return true;
    }

    return walk(0) ? result : const {};
  }
}
