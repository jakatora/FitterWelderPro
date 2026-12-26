import 'dart:math' as math;
import 'dart:ui';
import 'iso_dimension_dots.dart' show IsoDotLine;
import 'iso_dimension_locations.dart' show OfflineIsoPrint, offlineIsoPaths;
import 'iso_scanner_ai.dart';
import 'local_iso_dimensions.dart';
import 'scan_geometry.dart';
import 'takeout_catalog.dart';

part 'local_iso_tee.dart';

/// Connected pipes ordered by their measured endpoints. The photo gives
/// the relative direction of each run, never the compass or the scale.
sealed class LocalIsoRoute {
  LocalIsoRoute(this.prints, this.pipes);
  final List<OfflineIsoPrint> prints;
  final List<IsoDotLine> pipes;
  static const axes = ['N', 'S', 'E', 'W', 'UP', 'DOWN'];

  /// One explicit direction per projection. The parallel projection also
  /// defines both straight runs. Opposite signs of the same axis conflict.
  static bool independent(String a, String b) =>
      axes.contains(a) &&
      axes.contains(b) &&
      axisVector(a)!.dot(axisVector(b)!) == 0;

  int welds(int run, {bool terminalElbow = false}) =>
      !terminalElbow && (run == 0 || run == pipes.length - 1) ? 1 : 2;

  /// A lower bound before the fitter supplies weld gaps. Apply it only
  /// to a whole run, never to the individual projections of an offset.
  int? elbowSpaceMm(int dn, int run, {bool terminalElbow = false}) {
    final takeout = (this is LocalIsoChain
        ? TakeoutCatalog.elbow90LR
        : TakeoutCatalog.elbow45LR)[dn];
    if (takeout == null) return null;
    return takeout * welds(run, terminalElbow: terminalElbow);
  }

  /// Do not infer LR from an assumed catalogue takeout. Only the local
  /// wizard writes this choice after explicit confirmation by the fitter.
  static ({int dn, int angle})? confirmedLr(AiScanResult scan) {
    final data = scan.envelope;
    if (data == null || data['localIso'] != true) return null;
    final offset = data['localOffsetLr45Dn'], chain = data['localChainLr90Dn'];
    if ((offset == null) == (chain == null)) return null;
    final dn = offset ?? chain, angle = offset == null ? 90 : 45;
    final count = scan.segments.length;
    final start = scan.segments.firstOrNull?.fromId == 'E0';
    final end = scan.segments.lastOrNull?.toId == 'E$count';
    final first = start ? 0 : 1, limit = end ? count + 1 : count;
    if ((start || end) && angle != 90) return null;
    if (dn is! int ||
        dn < 1 ||
        dn > 9999 ||
        count < 2 ||
        (angle == 45 && count != 3) ||
        scan.components.length != limit - first) {
      return null;
    }
    final ids = {for (int i = first; i < limit; i++) 'E$i'};
    for (final c in scan.components) {
      if (c.id == 'E0' || c.id == 'E$count') {
        final ray =
            (c.id == 'E0' ? scan.segments.first : scan.segments.last).direction;
        final free = c.freeDirection;
        if (ray is! String || free is! String || !independent(ray, free)) {
          return null;
        }
      }
      if (!ids.remove(c.id) ||
          c.type != 'elbow$angle' ||
          c.endType != 'BW' ||
          c.sizeLarge != 'DN$dn') {
        return null;
      }
    }
    for (final (i, s) in scan.segments.indexed) {
      if (s.id != 'S${i + 1}' ||
          s.dn != dn ||
          s.fromId != (i == 0 && !start ? null : 'E$i') ||
          s.toId != (i == count - 1 && !end ? null : 'E${i + 1}')) {
        return null;
      }
    }
    return (dn: dn, angle: angle);
  }

  AiScanResult? draft({
    required List<String> directions,
    required List<double> lengths,
    required int dn,
    required String hash,
    required bool confirmedBw,
    double gapMm = 0,
    String drawing = '',
    String sheet = '',
    String revision = '',
  });

  AiScanResult? _link({
    required List<double> dims,
    required List<Object> headings,
    required int dn,
    required String hash,
    required double gapMm,
    required String drawing,
    required String sheet,
    required String revision,
    LocalIsoWitness? skew,
    String? startPort,
    String? endPort,
    List<Rect> photoOrder = const [],
  }) {
    final first = startPort == null ? 1 : 0;
    final limit = endPort == null ? dims.length : dims.length + 1;
    for (final (i, mm) in dims.indexed) {
      final terminal = i == 0 && startPort != null ||
          i == dims.length - 1 && endPort != null;
      final required = elbowSpaceMm(dn, i, terminalElbow: terminal);
      final allowance = gapMm * welds(i, terminalElbow: terminal);
      if (required != null && mm <= required + allowance) {
        return null;
      }
    }
    final elbow = skew == null ? LocalIsoEnd.elbow90 : LocalIsoEnd.elbow45;
    LocalIsoWitness source(int i) {
      if (i == 1 && skew != null) return skew;
      final p = prints[i], w = p.witness;
      if (w.unread || p.readings.contains(dims[i])) return w;
      return LocalIsoWitness(
          span: w.span, pipe: w.pipe, label: LocalIsoLabel.corrected);
    }

    final draft = localIsoDraft(
        [
          for (final (i, mm) in dims.indexed)
            (
              mm: mm,
              dn: dn,
              start: i == 0 ? LocalIsoEnd.open : elbow,
              end: i == dims.length - 1 ? LocalIsoEnd.open : elbow
            )
        ],
        photoHash: hash,
        gapMm: gapMm,
        photoOrder: photoOrder,
        pins: {for (final (i, p) in prints.indexed) i: p.box},
        witnesses: {for (int i = 0; i < dims.length; i++) i: source(i)},
        drawing: drawing,
        sheet: sheet,
        revision: revision);
    final old = draft.envelope!, result = old['result'] as Map;
    final segments = result['segments'] as List;
    // Keep the low confidence and photo evidence. Review still checks the
    // dimensions and CUT. No duplicated fitting at the far end of a run.
    final linked = AiScanResult.fromEnvelope({
      ...old,
      if (skew != null) 'localOffsetLr45Dn': dn else 'localChainLr90Dn': dn,
      'result': {
        ...result,
        'segments': [
          for (int i = 0; i < dims.length; i++)
            {
              ...segments[i] as Map<String, dynamic>,
              'fromId': i < first ? null : 'E$i',
              'toId': i + 1 >= limit ? null : 'E${i + 1}',
              'refFrom': i < first ? 'EOP' : 'CL',
              'refTo': i + 1 >= limit ? 'EOP' : 'CL',
              'direction': headings[i],
            }
        ],
        'components': [
          for (int n = first; n < limit; n++)
            {
              'id': 'E$n',
              if (n == 0) 'freeDirection': startPort,
              if (n == dims.length) 'freeDirection': endPort,
              'type': elbow.name,
              'label': skew == null ? '90° LR' : '45° LR',
              'sizeLarge': 'DN$dn',
              'endType': 'BW',
              // The fitter explicitly chose BW elbows and centre references.
              // Like manual ends in localIsoDraft, these have no OCR score.
            }
        ],
      }
    });
    for (final s in linked.segments) {
      if (localIsoWitness(linked, s.id, s.dimensionMm) == null) return null;
    }
    return linked;
  }
}

/// A simple offset between two parallel pipes. The photograph supplies
/// connectivity and reading order, never scale or compass directions.
class LocalIsoOffset extends LocalIsoRoute {
  LocalIsoOffset._(super.prints, super.pipes, this.arrows, this.along);
  final List<IsoDotLine> arrows;
  final int along;
  static IsoDotLine _flip(IsoDotLine v) => (a: v.b, b: v.a);

  static LocalIsoOffset? detect(List<OfflineIsoPrint> rows, Size size) {
    if (rows.length != 3 ||
        !size.isFinite ||
        size.isEmpty ||
        !rows[1].witness.isOffset ||
        rows.first.witness.isOffset ||
        rows.last.witness.isOffset ||
        rows.map((p) => p.box).toSet().length != 3) {
      return null;
    }
    final lines = rows.map((p) => p.witness.pipe).toList();
    bool near(Offset a, Offset b) => (a - b).distance < .014;
    Offset vector(IsoDotLine l) =>
        Offset((l.b.dx - l.a.dx) * size.width, (l.b.dy - l.a.dy) * size.height);
    double cosine(IsoDotLine x, IsoDotLine y) {
      final a = vector(x), b = vector(y);
      return (a.dx * b.dx + a.dy * b.dy) / (a.distance * b.distance);
    }

    for (final l in lines) {
      if (!l.a.isFinite || !l.b.isFinite || (l.a - l.b).distance < .03) {
        return null;
      }
    }
    // Require two distinct corners, no branch, loop or missing joint.
    final directed = <List<IsoDotLine>>[];
    for (int bits = 0; bits < 8; bits++) {
      final path = [
        for (final (i, l) in lines.indexed)
          (bits & (1 << i)) == 0 ? l : _flip(l)
      ];
      if (!near(path[0].b, path[1].a) || !near(path[1].b, path[2].a)) continue;
      final ends = [path[0].a, path[0].b, path[1].b, path[2].b];
      if (ends.any((p) => ends.where((q) => near(p, q)).length != 1)) continue;
      if (cosine(path.first, path.last) < .99) continue;
      directed.add(path);
    }
    final path = directed.singleOrNull;
    if (path == null) return null;
    final legs = rows[1].witness.legs;
    final solutions = <List<IsoDotLine>>[];
    // Each dimension line is a translated projection. Only a unique
    // orientation closing the dashed path can supply the displayed arrows.
    for (int bits = 0; bits < (1 << legs.length); bits++) {
      final steps = [
        for (final (i, l) in legs.indexed)
          (bits & (1 << i)) == 0 ? l.span : _flip(l.span)
      ];
      final end = steps.fold<Offset>(path[1].a, (at, l) => at + (l.b - l.a));
      if (near(end, path[1].b)) solutions.add(steps);
    }
    final arrows = solutions.singleOrNull;
    if (arrows == null) return null;
    final along = arrows.indexed
        .where((v) =>
            cosine(v.$2, path.first) > .99 && cosine(v.$2, path.last) > .99)
        .singleOrNull
        ?.$1;
    if (along == null) return null;
    return LocalIsoOffset._(List.unmodifiable(rows), List.unmodifiable(path),
        List.unmodifiable(arrows), along);
  }

  LocalIsoWitness? withLegs(List<double> values) {
    final legs = prints[1].witness.legs;
    if (values.length != legs.length) return null;
    return LocalIsoWitness.offset(prints[1].witness.pipe, [
      for (final (i, l) in legs.indexed)
        (mm: values[i], box: l.box, span: l.span)
    ]);
  }

  /// Use the same angular precision as the notebook sketch codec. A rounded
  /// value may be plausible, but silently rotating a measured pipe is not.
  ({double run, double rise, double degrees})? mismatch(List<double> legs) {
    final run = legs[along];
    var squared = 0.0;
    for (final (i, value) in legs.indexed) {
      if (i != along) squared += value * value;
    }
    final rise = math.sqrt(squared);
    final degrees = math.atan2(rise, run) * 180 / math.pi;
    if ((degrees - 45).abs() <= 1e-7) return null;
    return (run: run, rise: rise, degrees: degrees);
  }

  @override
  AiScanResult? draft({
    required List<String> directions,
    required List<double> lengths,
    required int dn,
    required String hash,
    required bool confirmedBw,
    double gapMm = 0,
    String drawing = '',
    String sheet = '',
    String revision = '',
  }) {
    if (!confirmedBw ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        dn < 1 ||
        dn > 9999 ||
        directions.length != arrows.length ||
        directions.toSet().length != arrows.length ||
        !directions.every(LocalIsoRoute.axes.contains) ||
        lengths.length != arrows.length + 2 ||
        lengths.any((n) => localIsoMm(localIsoNumber(n)) != n)) {
      return null;
    }
    final projections = lengths.sublist(1, lengths.length - 1);
    final skew = withLegs(projections);
    if (skew == null || skew.total == null) return null;
    final vector = projectionVector(
        {for (final (i, d) in directions.indexed) d: lengths[i + 1]});
    final main = directions[along];
    if (vector == null || mismatch(projections) != null) {
      return null;
    }
    final dims = [lengths.first, skew.total!, lengths.last];

    return _link(
        dims: dims,
        headings: [
          main,
          {'x': vector.x, 'y': vector.y, 'z': vector.z},
          main
        ],
        dn: dn,
        hash: hash,
        gapMm: gapMm,
        drawing: drawing,
        sheet: sheet,
        revision: revision,
        skew: skew);
  }
}

/// A single, unbranched path on an isometric grid. The fitter identifies
/// each new axis. A repeated heading follows its first occurrence, including
/// its sign, regardless of whether the two printed numbers are identical.
/// Only a search region. Two nearby ends do not imply a connection, a
/// bend, or a particular fitting. Never pass this to a route or CUT.
typedef IsoBreak = ({int first, int next, Rect region});

List<IsoBreak> isoBreaks(List<OfflineIsoPrint> rows, Size size) =>
    _isoBreaks(rows, size);

List<IsoBreak> _isoBreaks(List<OfflineIsoPrint> rows, Size size,
    {void Function(Rect, Rect)? onBranch}) {
  if (rows.length < 2 || rows.length > 64 || size.isEmpty || !size.isFinite) {
    return const [];
  }
  final tips = [
    for (final (i, row) in rows.indexed)
      for (final reversed in [false, true])
        (
          n: i + 1,
          tip: reversed ? row.witness.pipe.b : row.witness.pipe.a,
          away: reversed ? row.witness.pipe.a : row.witness.pipe.b,
          mark: reversed ? row.witness.span.b : row.witness.span.a,
          offset: row.witness.isOffset,
        ),
  ];
  Offset pixels(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
  // A branch can end exactly at one end of the gap. It is not a
  // competing candidate if its dimension line is on a different axis.
  // Keep the uniqueness check at both ends, including reversed drawings.
  final neighbours = {
    for (final a in tips)
      a: tips.where((t) => a.n != t.n && (t.tip - a.tip).distance < .050).toList(),
  };
  final result = <IsoBreak>[];
  for (final a in tips) {
    if (a.offset || neighbours[a]!.length > 2) continue;
    for (final b in neighbours[a]!) {
      if (b.offset || b.n <= a.n || (a.tip - b.tip).distance < .014 ||
          neighbours[b]!.length > 2) {
        continue;
      }
      final others = {...neighbours[a]!, ...neighbours[b]!}..removeAll([a, b]);
      int? sharedIndex;
      if (others.isNotEmpty) {
        final t = others.singleOrNull;
        if (t == null || t.offset || t.n == a.n || t.n == b.n) continue;
        final shared = (t.tip - a.tip).distance < .0055 ? a : b;
        sharedIndex = shared.n;
        final other = shared == a ? b : a;
        if ((t.tip - shared.tip).distance >= .0055) continue;
        final axis = pixels(shared.tip - shared.away);
        final arm = pixels(t.tip - t.away);
        if ((axis.dx * arm.dx + axis.dy * arm.dy).abs() >=
                .85 * axis.distance * arm.distance ||
            (pixels(t.mark - other.mark) - pixels(t.tip - other.tip)).distance <=
                .30 * pixels(t.tip - other.tip).distance) {
          continue;
        }
      }
      final delta = pixels(b.tip - a.tip);
      final marks = pixels(b.mark - a.mark);
      bool forward(Offset axis) {
        final dot = delta.dx * axis.dx + delta.dy * axis.dy;
        return dot > 0 && dot >= .97 * delta.distance * axis.distance;
      }
      if (!forward(marks) || (marks - delta).distance > .30 * delta.distance ||
          !(forward(pixels(a.tip - a.away)) || forward(pixels(b.away - b.tip)))) {
        continue;
      }
      if (sharedIndex != null) {
        onBranch?.call(rows[sharedIndex - 1].box, rows[others.single.n - 1].box);
      }
      final center = (pixels(a.mark) + pixels(b.mark)) / 2;
      final radius = math.max(delta.distance * 1.65,
          math.max(pixels(a.tip - a.mark).distance, pixels(b.tip - b.mark).distance) * 2.2);
      if (!radius.isFinite || radius > size.shortestSide * .14 || radius < 10) continue;
      final region = Rect.fromCenter(center: center, width: radius * 2,
          height: radius * 2).intersect(Offset.zero & size);
      if (!region.isEmpty && !result.any((r) => r.region.overlaps(region))) {
        result.add((first: a.n, next: b.n, region: region));
      }
    }
  }
  return result;
}

class LocalIsoChain extends LocalIsoRoute {
  LocalIsoChain._(super.prints, super.pipes, this.references,
      {this.photoOrder = const [], this.startPort = open, this.endPort = open});
  static const open = 'open';
  final List<Rect> photoOrder;
  final String? startPort, endPort;
  bool get fragment => photoOrder.isNotEmpty;
  List<int> get numbers => [
        for (final (i, p) in prints.indexed)
          fragment ? photoOrder.indexOf(p.box) + 1 : i + 1
      ];

  LocalIsoChain withEnds(String? start, String? end) =>
      LocalIsoChain._(prints, pipes, references,
          photoOrder: photoOrder, startPort: start, endPort: end);

  /// Reapply the fitter's edits by exact photo location after walking the
  /// graph. The spatial list, the tap order and the route can all differ.
  /// Never discard an independent entry when opening a partial 3D route.
  LocalIsoChain? withCheckedRuns(Map<Rect, LocalIsoRun> checked) {
    if (checked.isEmpty) return this;
    if (checked.values.map((r) => r.dn).toSet().length != 1) return null;
    final rows = [...prints];
    var start = startPort, end = endPort;
    for (final entry in checked.entries) {
      final i = rows.indexWhere((p) => p.box == entry.key);
      if (i < 0) return null;
      final r = entry.value;
      if (i != 0 && r.start != LocalIsoEnd.elbow90 ||
          i != rows.length - 1 && r.end != LocalIsoEnd.elbow90) {
        return null;
      }
      // The elbow's free ray still needs an explicit compass direction.
      if (i == 0) {
        if (r.start != LocalIsoEnd.elbow90 && r.start != LocalIsoEnd.open) return null;
        start = r.start == LocalIsoEnd.open ? open : '';
      }
      if (i == rows.length - 1) {
        if (r.end != LocalIsoEnd.elbow90 && r.end != LocalIsoEnd.open) return null;
        end = r.end == LocalIsoEnd.open ? open : '';
      }
      final p = rows[i], w = p.witness;
      if (w.isOffset || localIsoMm(localIsoNumber(r.mm)) != r.mm) return null;
      final source = w.unread || p.readings.contains(r.mm)
          ? w
          : LocalIsoWitness(span: w.span, pipe: w.pipe, sourcePrint: w.sourcePrint,
              label: LocalIsoLabel.corrected);
      rows[i] = (box: p.box, witness: source, readings: [r.mm]);
    }
    return LocalIsoChain._(List.unmodifiable(rows), pipes, references,
        photoOrder: photoOrder, startPort: start, endPort: end);
  }

  static Iterable<LocalIsoChain> fragments(
      List<OfflineIsoPrint> rows, Size size) sync* {
    final order = List<Rect>.unmodifiable(rows.map((p) => p.box));
    // A branch touching an incomplete main run can look like an elbow
    // when the missing leg is ignored. Do not offer that pair as a bend.
    final branches = <(Rect, Rect)>[];
    if (rows.length >= 3) {
      _isoBreaks(rows, size, onBranch: (a, b) => branches.add((a, b)));
    }
    for (final group in offlineIsoPaths(rows)) {
      if (branches.isNotEmpty) {
        final boxes = group.map((p) => p.box).toSet();
        if (branches.any((pair) =>
            boxes.contains(pair.$1) && boxes.contains(pair.$2))) {
          continue;
        }
      }
      final path = detect(group, size);
      if (path == null) continue;
      yield LocalIsoChain._(path.prints, path.pipes, path.references,
          photoOrder: order, startPort: null, endPort: null);
    }
  }

  // One-based first pipe on this axis, negative when travelling back.
  final List<int> references;
  static LocalIsoChain? detect(List<OfflineIsoPrint> rows, Size size) {
    if (rows.length < 2 ||
        !size.isFinite ||
        size.isEmpty ||
        rows.any((p) => p.witness.isOffset || p.witness.endsAtHeader) ||
        rows.map((r) => r.box).toSet().length != rows.length) {
      return null;
    }
    final lines = [for (final p in rows) p.witness.pipe];
    final ends = [
      for (final l in lines) ...[l.a, l.b]
    ];
    bool near(Offset a, Offset b) => (a - b).distance < .014;
    final path = <IsoDotLine>[];
    final units = <Offset>[];
    final refs = <int>[];
    for (final (i, l) in lines.indexed) {
      // A short terminal return can occupy less than 3% of a whole
      // sheet. Only accept it with a source crop and a measured span
      // matching the pipe. Both ends still have to be distinct nodes.
      final witness = rows[i].witness;
      final span = witness.span.b - witness.span.a;
      final deltaLine = l.b - l.a;
      final shortReturn = (i == 0 || i == lines.length - 1) &&
          witness.sourcePrint != null && !witness.unread &&
          deltaLine.distance >= .021 &&
          (span - deltaLine).distance < .002;
      if (!l.a.isFinite || !l.b.isFinite ||
          deltaLine.distance < .03 && !shortReturn) {
        return null;
      }
      bool connects(Offset p) => i > 0
          ? near(path.last.b, p)
          : near(lines[1].a, p) || near(lines[1].b, p);
      if (connects(l.a) == connects(l.b)) return null;
      final reverse = i == 0 ? connects(l.a) : connects(l.b);
      final v = reverse ? (a: l.b, b: l.a) : l;
      if (ends.where((p) => near(v.a, p)).length != (i == 0 ? 1 : 2) ||
          ends.where((p) => near(v.b, p)).length !=
              (i == lines.length - 1 ? 1 : 2)) {
        return null;
      }
      path.add(v);
      final delta = v.b - v.a;
      final pixels = Offset(delta.dx * size.width, delta.dy * size.height);
      final unit = pixels / pixels.distance;
      // In an ISO view the three axes are 60° apart (modulo 180°).
      // Reject in-between angles and adjacent collinear spans, including
      // dimension chains split by welds rather than a real corner.
      int ref = i + 1;
      for (final (j, prior) in units.indexed) {
        final dot = unit.dx * prior.dx + unit.dy * prior.dy;
        if (dot.abs() >= .985) {
          if (j == i - 1) return null;
          final expected = dot > 0 ? refs[j] : -refs[j];
          if (ref != i + 1 && ref != expected) return null;
          ref = expected;
        } else if (dot.abs() < .26 ||
            dot.abs() > .72 ||
            ref.abs() == refs[j].abs()) {
          return null;
        }
      }
      refs.add(ref);
      if (refs.map((r) => r.abs()).toSet().length > 3) return null;
      units.add(unit);
    }
    // A detail pass can find one connected portion of a much larger
    // drawing. Its outermost measured points need not be open pipe ends.
    final detail = rows.any((p) => p.witness.sourcePrint != null);
    return LocalIsoChain._(List.unmodifiable(rows), List.unmodifiable(path),
        List.unmodifiable(refs),
        photoOrder: detail ? List<Rect>.unmodifiable(rows.map((p) => p.box)) : const [],
        startPort: detail ? null : open,
        endPort: detail ? null : open);
  }

  String? repeated(int index, List<String?> directions) {
    final ref = references[index];
    if (ref == index + 1) return null;
    final source = directions[ref.abs() - 1];
    if (source == null || ref > 0) return source;
    return const {
      'N': 'S',
      'S': 'N',
      'E': 'W',
      'W': 'E',
      'UP': 'DOWN',
      'DOWN': 'UP'
    }[source];
  }

  bool accepts(int index, String code, List<String?> directions) {
    if (!LocalIsoRoute.axes.contains(code)) return false;
    if (references[index] != index + 1) {
      return repeated(index, directions) == code;
    }
    for (int i = 0; i < index; i++) {
      final d = directions[i];
      if (d == null || !LocalIsoRoute.independent(d, code)) return false;
    }
    return true;
  }

  @override
  AiScanResult? draft({
    required List<String> directions,
    required List<double> lengths,
    required int dn,
    required String hash,
    required bool confirmedBw,
    double gapMm = 0,
    String drawing = '',
    String sheet = '',
    String revision = '',
  }) {
    if (!confirmedBw ||
        dn < 1 ||
        dn > 9999 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        directions.length != prints.length ||
        lengths.length != prints.length ||
        lengths.any((n) => localIsoMm(localIsoNumber(n)) != n)) {
      return null;
    }
    for (final (i, code) in directions.indexed) {
      if (!accepts(i, code, directions)) return null;
    }
    bool valid(String? port, String ray) =>
        port == open || port != null && LocalIsoRoute.independent(ray, port);
    if (!valid(startPort, directions.first) ||
        !valid(endPort, directions.last)) {
      return null;
    }
    return _link(
        startPort: startPort == open ? null : startPort,
        endPort: endPort == open ? null : endPort,
        photoOrder: photoOrder,
        dims: lengths,
        headings: directions,
        dn: dn,
        hash: hash,
        gapMm: gapMm,
        drawing: drawing,
        sheet: sheet,
        revision: revision);
  }
}
