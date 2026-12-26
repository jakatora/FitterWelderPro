part of 'iso_dimension_locations.dart';

/// Publish one coherent result, never half a page while OCR is running.
typedef OfflineIsoPage = ({
  IsoLocations strict,
  IsoLocations all,
  IsoLocations excluded,
  List<OfflineIsoPrint> prints,
});

Future<OfflineIsoPage> readOfflineIsoPage(
    Uint8List bytes, ValueChanged<int> progress) async {
  IsoLocations all = const {}, excluded = const {};
  List<OfflineIsoPrint> prints = const [];
  final strict = await readLocalIsoLengths(bytes, progress,
      allNumbers: (v) => all = v,
      onOfflineExcluded: (v) => excluded = v,
      onOfflinePrints: (v) => prints = v);
  return (strict: strict, all: all, excluded: excluded, prints: prints);
}

/// One place on the drawing. A choice here never creates a measurement,
/// a DN, a connection, or a direction. Those require fitter input.
typedef OfflineIsoPrint = ({
  Rect box,
  List<double> readings,
  LocalIsoWitness witness,
});

List<OfflineIsoPrint> offlineIsoPrints(
  IsoSheetLines sheet,
  IsoLocations seen,
  IsoLocations clear,
  List<Rect> angles, {
  List<IsoOffsetPath> offsets = const [],
  IsoLocations? excluded,
  bool includeUnread = false,
  Map<IsoDotLine, Uint8List> sourcePrints = const {},
  Set<IsoDotLine> headerEnds = const {},
  Map<IsoDotLine, IsoDotLine> blankSpans = const {},
  List<Rect> partialLabels = const [],
}) {
  // A total running over a shorter pipe or an offset leg is not a cut.
  // Keep the original OCR index intact for the rest of the scanner.
  final totals = sheet.pipes.entries
      .where(
          (e) => sheet.pipes.values.any((other) => _coversRun(e.value, other)))
      .map((e) => e.key)
      .toSet();
  final legs = offsets.expand((path) => path.legs).toSet();
  final groups = <IsoDotLine, List<(double, Rect)>>{};
  for (final entry in seen.entries) {
    for (final box in entry.value) {
      final line = sourcePrints.isNotEmpty
          ? _inlineDetailSpan(sheet.lines, box.center, sourcePrints.containsKey,
              headerEnds: headerEnds, hasPipe: sheet.pipes.containsKey)
          : isoPrintedSpan(sheet.lines, box.center);
      if (line != null &&
          (legs.contains(line) || totals.contains(line)) &&
          excluded != null) {
        (excluded[entry.key] ??= []).add(box);
      }
      if (line != null &&
          (sheet.pipes.containsKey(line) || legs.contains(line))) {
        (groups[line] ??= []).add((entry.key, box));
      }
    }
  }
  final blocked =
      angles.map((r) => isoPrintedSpan(sheet.lines, r.center)).toSet();
  final singles = <IsoDotLine, (double, Rect)>{};
  final results = <OfflineIsoPrint>[];
  for (final entry in groups.entries) {
    final line = entry.key;
    if (legs.contains(line) || !sheet.pipes.containsKey(line)) continue;
    final pipe = sheet.pipes[line]!;
    if (blocked.contains(line) ||
        totals.contains(line) ||
        sheet.pipes.values
                .where(
                    (leg) => leg == pipe || leg.a == pipe.b && leg.b == pipe.a)
                .length !=
            1) {
      continue;
    }
    final items = entry.value;
    if (items.any((v) => localIsoMm(localIsoNumber(v.$1)) != v.$1)) continue;
    if (items.length == 1) {
      singles[line] = items.single;
      continue;
    }
    // On small sloping labels the page and the two rectified orientations
    // can all disagree. Keep the span for explicit review only if every
    // pass refers to the same ink and all readings were vetoed as ambiguous.
    final threeWay = includeUnread && items.length == 3 &&
        items.map((item) => item.$1).toSet().length == 3 &&
        items.every((item) =>
            clear[item.$1]?.isEmpty == true &&
            seen[item.$1]?.length == 1 &&
            items.every((other) => item.$2.contains(other.$2.center)));
    if (!threeWay &&
        _comparisonAt(line, items, seen, clear, sheet.lines, '') == null) {
      continue;
    }
    final box = items.map((item) => item.$2).reduce((a, b) => a.expandToInclude(b));
    if (isoPrintedSpan(sheet.lines, box.center) != line) continue;
    results.add((
      box: box,
      readings: [for (final item in items) item.$1]..sort(),
      witness: LocalIsoWitness(span: line, pipe: pipe, sourcePrint: sourcePrints[line],
          endsAtHeader: headerEnds.contains(line))
    ));
  }
  for (final entry in singles.entries) {
    final (mm, box) = entry.value;
    // A conflict on a different pipe may have hidden a clean repetition.
    // Require that the only other occurrence is in a verified pair, and
    // that no other reading overlaps this label (including unlocated ink).
    if (clear[mm]?.contains(box) != true) {
      final peer = seen[mm]?.where((r) => r != box).singleOrNull;
      if (peer == null ||
          seen[mm]!.length != 2 ||
          !results.any((p) =>
              p.readings.length == 2 &&
              p.readings.contains(mm) &&
              p.box.contains(peer.center) &&
              p.witness.span != entry.key &&
              !p.box.overlaps(box)) ||
          seen.entries.any((e) => e.key != mm && e.value.any(box.overlaps))) {
        continue;
      }
    }
    results.add((
      box: box,
      readings: [mm],
      witness: LocalIsoWitness(span: entry.key, pipe: sheet.pipes[entry.key]!,
          sourcePrint: sourcePrints[entry.key], endsAtHeader: headerEnds.contains(entry.key))
    ));
  }
  // Locate the solid pipe even when one projection is missing. In
  // that case require a manual entry before a length becomes available.
  bool samePipe(IsoDotLine a, IsoDotLine b) {
    bool close(Offset p, Offset q) => (p - q).distance < .014;
    return close(a.a, b.a) && close(a.b, b.b) ||
        close(a.b, b.a) && close(a.a, b.b);
  }

  for (final path in offsets) {
    if (path.legs.any((line) =>
            blocked.contains(line) || sheet.pipes.containsKey(line)) ||
        sheet.pipes.values
            .any((v) => samePipe(v, path.pipe) || _coversRun(path.pipe, v)) ||
        offsets
                .where((o) =>
                    o.legs.any(path.legs.contains) ||
                    samePipe(o.pipe, path.pipe))
                .length !=
            1) {
      continue;
    }
    final readings = <LocalIsoLeg>[];
    for (final line in path.legs) {
      final items = groups[line] ?? const <(double, Rect)>[];
      final label = items.singleOrNull;
      if (items.isEmpty) {
        readings.add((mm: null, box: Rect.zero, span: line));
      } else if (label != null && clear[label.$1]?.contains(label.$2) == true) {
        readings.add((mm: label.$1, box: label.$2, span: line));
      } else if (_comparisonAt(line, items, seen, clear, sheet.lines, '') !=
          null) {
        readings.add((
          mm: null,
          box: items.first.$2.expandToInclude(items.last.$2),
          span: line
        ));
      } else {
        break;
      }
    }
    if (readings.length != path.legs.length) continue;
    // Left-to-right is a browsing order, never a compass direction.
    double x(LocalIsoLeg l) => (l.span.a.dx + l.span.b.dx) / 2;
    readings.sort((a, b) => x(a).compareTo(x(b)));
    final offset = LocalIsoWitness.offset(path.pipe, readings);
    if (offset == null) continue;
    results.add((
      box: offset.bounds,
      readings: [if (offset.total case final mm?) mm],
      witness: offset
    ));
  }
  if (includeUnread) {
    // No length can be inferred from the size of a drawing. Keep the two
    // endpoints and their solid run so the fitter can read this one line.
    for (final entry in sheet.pipes.entries) {
      final line = entry.key, pipe = entry.value;
      if (groups.containsKey(line) ||
          !sheet.lines.contains(line) ||
          blocked.contains(line) ||
          legs.contains(line) ||
          totals.contains(line) ||
          sheet.pipes.values.where((v) => samePipe(v, pipe)).length != 1 ||
          offsets
              .any((o) => samePipe(o.pipe, pipe) || _coversRun(pipe, o.pipe))) {
        continue;
      }
      final witness =
          LocalIsoWitness(span: line, pipe: pipe, endsAtHeader: headerEnds.contains(line),
              sourcePrint: sourcePrints[line], label: LocalIsoLabel.missing);
      final box = witness.lineBounds;
      if (box.isEmpty || results.any((r) => r.box == box)) continue;
      results.add((box: box, readings: const [], witness: witness));
    }
  }
  // Unlabelled breaks must be backed by both extension lines and the
  // solid pipe. Keep them only if ALL spans form one unambiguous walk.
  // Choosing a subset could hide a branch or move a dimension to a neighbour.
  Rect? fragmentFor(IsoDotLine line) => partialLabels.where((box) =>
      blankSpans.keys.where((candidate) =>
          LocalIsoWitness.containsFragment(candidate, box)).singleOrNull == line)
      .singleOrNull;
  // On a two-pipe bend the second label still has visible digits. Only
  // accept that pair if the same path and overlap checks below also pass.
  final partialPair = results.length == 1 &&
      results.single.readings.isNotEmpty &&
      blankSpans.length == 1 &&
      fragmentFor(blankSpans.keys.single) != null;
  if (includeUnread && blankSpans.isNotEmpty && offsets.isEmpty &&
      results.length == sheet.pipes.length &&
      (partialPair || results.where((p) => p.readings.isNotEmpty).length >= 2)) {
    final combined = [...results];
    for (final entry in blankSpans.entries) {
      final line = entry.key, pipe = entry.value;
      final fragment = fragmentFor(line);
      final witness = LocalIsoWitness(
          span: line,
          pipe: pipe,
          label: fragment != null ? LocalIsoLabel.partial : LocalIsoLabel.missing);
      final box = fragment ?? witness.lineBounds;
      // A neighbouring label can land inside the bounding rectangle of
      // a sloping span. Test the line normal too, not just horizontal and
      // vertical overlap. Keep the centre clear for the missing number.
      bool conflicts(Rect label) {
        if (isoPrintedSpan([line], label.center) != null) return true;
        if (!witness.lineBounds.overlaps(label)) return false;
        final d = line.b - line.a, c = label.center - line.a;
        final distance = (d.dx * c.dy - d.dy * c.dx).abs();
        final extent = d.dx.abs() * (label.height / 2 + .001) +
            d.dy.abs() * (label.width / 2 + .001);
        return distance <= extent;
      }
      if (box.isEmpty ||
          sheet.lines.contains(line) ||
          angles.any(conflicts) ||
          seen.values.expand((boxes) => boxes).any(conflicts) ||
          combined.any((p) {
            final other = p.witness.pipe;
            return p.box == box || samePipe(other, pipe) ||
                _coversRun(pipe, other) || _coversRun(other, pipe);
          })) {
        break;
      }
      combined.add((box: box, readings: const [], witness: witness));
    }
    if (combined.length == results.length + blankSpans.length) {
      final walk = _orderedOfflinePath(combined);
      if (walk != null) return walk;
    }
  }
  final all = _orderedOfflinePath(results);
  if (all != null) return all;
  results.sort((a, b) => _position(a.box.center, b.box.center));
  // On large multi-run sheets follow the measured legs of each path.
  // Leave isolated locations in view and never invent a link across them.
  if (sourcePrints.isNotEmpty) {
    final paths = offlineIsoPaths(results).toList();
    // Complete paths first. Keep measurements up to an unresolved header
    // together, without advertising that junction as an open end in 3D.
    bool incomplete(List<OfflineIsoPrint> runs) =>
        runs.any((r) => r.witness.endsAtHeader);
    final groups = [...paths.where((p) => !incomplete(p)), ...paths.where(incomplete)];
    if (groups.length > 1) {
      final ordered = groups.expand((path) => path).toList();
      final used = ordered.map((p) => p.box).toSet();
      return [...ordered, ...results.where((p) => !used.contains(p.box))];
    }
  }
  return results;
}

int _position(Offset a, Offset b) =>
    a.dx == b.dx ? a.dy.compareTo(b.dy) : a.dx.compareTo(b.dx);

// A drawing may contain several separate sets of measured runs. Never
// skip a branch or an incompatible member to manufacture a shorter path.
Iterable<List<OfflineIsoPrint>> offlineIsoPaths(List<OfflineIsoPrint> rows) sync* {
  if (rows.length < 3 || rows.length > 100 ||
      rows.map((p) => p.box).toSet().length != rows.length) {
    return;
  }
  final rest = [...rows];
  while (rest.isNotEmpty) {
    final group = [rest.removeAt(0)];
    for (int i = 0; i < group.length; i++) {
      final run = group[i].witness.pipe;
      for (int j = rest.length - 1; j >= 0; j--) {
        final other = rest[j].witness.pipe;
        if ([run.a,run.b].any((p) =>
            (p - other.a).distance < .014 || (p - other.b).distance < .014)) {
          group.add(rest.removeAt(j));
        }
      }
    }
    if (group.length < 2 || group.length == rows.length) continue;
    final ordered = _orderedOfflinePath(group);
    if (ordered != null) yield ordered;
  }
}

// Display order only. Walk an unbranched path from the leftmost free end.
List<OfflineIsoPrint>? _orderedOfflinePath(List<OfflineIsoPrint> prints) {
  if (prints.length < 2) return prints;
  final endpoints = <Offset>[];
  for (final p in prints) {
    endpoints.addAll([p.witness.pipe.a, p.witness.pipe.b]);
  }
  bool near(Offset a, Offset b) => (a - b).distance < .014;
  final free = <Offset>[];
  for (final point in endpoints) {
    final count = endpoints.where((other) => near(point, other)).length;
    if (count > 2) return null;
    if (count == 1) free.add(point);
  }
  if (free.length != 2) return null;
  var at = (free..sort(_position)).first;
  final remaining = [...prints], ordered = <OfflineIsoPrint>[];
  while (remaining.isNotEmpty) {
    final next = remaining
        .where((p) => near(p.witness.pipe.a, at) || near(p.witness.pipe.b, at))
        .singleOrNull;
    if (next == null) return null;
    ordered.add(next);
    remaining.remove(next);
    final pipe = next.witness.pipe;
    at = near(pipe.a, at) ? pipe.b : pipe.a;
  }
  return ordered;
}
