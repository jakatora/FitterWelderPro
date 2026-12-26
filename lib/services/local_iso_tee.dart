part of 'local_iso_offset.dart';

/// One verified fork. Walk the two collinear arms first and the outlet last.
/// The drawing determines connectivity, not DN, fitting family or north.
final class LocalIsoTee extends LocalIsoChain {
  LocalIsoTee._(super.rows, super.path, super.refs, List<Rect> order,
      this.through, this.outlet,
      {this.mainDn, this.outletDn})
      : super._(photoOrder: order);

  // Index of the first pipe after the tee and the first on the side path.
  final int through, outlet;
  final int? mainDn, outletDn;
  int get bends => prints.length - 3;
  LocalIsoTee withOutlet(int size) =>
      LocalIsoTee._(prints, pipes, references, photoOrder, through, outlet,
          mainDn: mainDn, outletDn: size);

  String? from(int i) => i == 0
      ? null
      : i == through || i == outlet
          ? 'T1'
          : 'E$i';
  String? to(int i) =>
      i == outlet - 1 || i == prints.length - 1 ? null : from(i + 1);
  LocalIsoEnd _kind(String? id) => id == null
      ? LocalIsoEnd.open
      : id == 'T1'
          ? LocalIsoEnd.tee
          : LocalIsoEnd.elbow90;

  @override
  LocalIsoTee? withCheckedRuns(Map<Rect, LocalIsoRun> checked) {
    if (checked.isEmpty) return this;
    final rows = [...prints];
    int? header, branch;
    for (final entry in checked.entries) {
      final i = rows.indexWhere((p) => p.box == entry.key);
      final r = entry.value;
      if (i < 0 ||
          r.start != _kind(from(i)) ||
          r.end != _kind(to(i)) ||
          localIsoMm(localIsoNumber(r.mm)) != r.mm ||
          r.dn <= 0) {
        return null;
      }
      if (i >= outlet) {
        branch ??= r.dn;
        if (branch != r.dn) return null;
      } else {
        header ??= r.dn;
        if (header != r.dn) return null;
      }
      final p = rows[i], w = p.witness;
      final source = w.unread || p.readings.contains(r.mm)
          ? w
          : LocalIsoWitness(
              span: w.span,
              pipe: w.pipe,
              sourcePrint: w.sourcePrint,
              label: LocalIsoLabel.corrected);
      rows[i] = (box: p.box, witness: source, readings: [r.mm]);
    }
    return LocalIsoTee._(rows, pipes, references, photoOrder, through, outlet,
        mainDn: header, outletDn: branch);
  }

  static LocalIsoTee? inspect(List<OfflineIsoPrint> rows, Size size,
      {Rect? startAt}) {
    if (rows.length < 3 ||
        rows.length > 100 ||
        size.isEmpty ||
        !size.isFinite ||
        rows.map((r) => r.box).toSet().length != rows.length ||
        rows.any((p) => p.witness.isOffset)) {
      return null;
    }
    Offset px(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
    final tolerance = (size.shortestSide * .008).clamp(2.0, 10.0);
    bool near(Offset a, Offset b) => px(a - b).distance <= tolerance;
    // Endpoint 2*i belongs to pipe i at a, 2*i+1 at b. Never split a
    // stroke at a crossing in the middle or bridge two nearly touching nodes.
    final ends = <Offset>[], tips = <Offset>[];
    for (final p in rows) {
      final w = p.witness, line = w.pipe;
      if (!line.a.isFinite ||
          !line.b.isFinite ||
          !w.span.a.isFinite ||
          !w.span.b.isFinite ||
          px(line.b - line.a).distance < tolerance * 5) {
        return null;
      }
      ends.addAll([line.a, line.b]);
      tips.addAll([w.span.a, w.span.b]);
    }
    final nodes = [
      for (final p in ends)
        [
          for (final (i, q) in ends.indexed)
            if (near(p, q)) i
        ]
    ];
    if (nodes.where((n) => n.length == 1).length != 3 ||
        nodes.where((n) => n.length == 3).length != 3 ||
        nodes.any((n) =>
            n.length > 3 ||
            n.any((i) =>
                nodes[i].length != n.length || !nodes[i].every(n.contains)))) {
      return null;
    }
    final centre = nodes.firstWhere((n) => n.length == 3);
    Offset unit(int i) {
      final v = px(ends[i ^ 1] - ends[i]);
      return v / v.distance;
    }

    double dot(int a, int b) {
      final u = unit(a), v = unit(b);
      return u.dx * v.dx + u.dy * v.dy;
    }

    final seen = <int>{};
    List<int>? arm(int i) {
      final path = <int>[];
      while (seen.add(i ~/ 2)) {
        path.add(i);
        final far = i ^ 1, connected = nodes[far];
        if (connected.length == 1) return path;
        if (connected.length != 2) return null;
        i = connected.firstWhere((j) => j != far);
        // Collinear welds and a skew between projections are not LR elbows.
        final angle = dot(far, i).abs();
        if (angle < .26 || angle > .72) return null;
      }
      return null;
    }

    final [x, y, z] = centre;
    for (final (a, b, d) in [(x, y, z), (x, z, y), (y, z, x)]) {
      if (dot(a, b) > -.985 ||
          !near(tips[a], tips[b]) ||
          near(tips[a], tips[d]) ||
          near(tips[b], tips[d]) ||
          dot(a, d).abs() > .72 ||
          dot(b, d).abs() > .72) {
        continue;
      }
      final left = arm(a), right = arm(b), side = arm(d);
      if (left == null ||
          right == null ||
          side == null ||
          seen.length != rows.length) {
        return null;
      }
      // A raw page has no chosen start. Once the fitter reverses the
      // numbered route, honour that exact outer pin, never a length or a
      // tee outlet. Recompute the compass references along the new walk.
      final leftFirst = startAt == null
          ? left.length >= right.length
          : rows[left.last ~/ 2].box == startAt;
      if (startAt != null && !leftFirst && rows[right.last ~/ 2].box != startAt) {
        return null;
      }
      final (first, last) = leftFirst ? (left, right) : (right, left);
      final through = first.length, outlet = first.length + last.length;
      final walk = [
        for (final end in first.reversed) end ^ 1,
        ...last,
        ...side
      ];
      final refs = <int>[];
      for (final (i, end) in walk.indexed) {
        var ref = i + 1;
        for (var j = 0; j < i; j++) {
          final cos = dot(end, walk[j]);
          if (cos.abs() >= .985) {
            final expected = cos > 0 ? refs[j] : -refs[j];
            if (ref != i + 1 && ref != expected) return null;
            ref = expected;
          } else if (cos.abs() > .72 || ref.abs() == refs[j].abs()) {
            return null;
          }
        }
        refs.add(ref);
      }
      if (refs.map((v) => v.abs()).toSet().length > 3 ||
          refs[through] != refs[through - 1] ||
          refs[outlet].abs() == refs[through].abs()) {
        return null;
      }
      return LocalIsoTee._(
          [for (final e in walk) rows[e ~/ 2]],
          [for (final e in walk) (a: ends[e], b: ends[e ^ 1])],
          refs,
          [for (final r in rows) r.box],
          through,
          outlet);
    }
    return null;
  }

  @override
  int welds(int run, {bool terminalElbow = false}) =>
      (from(run) == null ? 0 : 1) + (to(run) == null ? 0 : 1);

  @override
  int? elbowSpaceMm(int dn, int run, {bool terminalElbow = false}) =>
      deductions(dn, run)?.fold<int>(0, (sum, mm) => sum + mm);

  List<int>? deductions(int dn, int run) {
    final side = run >= outlet;
    final size = side ? outletDn : dn;
    if (size == null) return null;
    final values = <int>[];
    for (final id in [from(run), to(run)]) {
      if (id == null) continue;
      final reach = id != 'T1'
          ? TakeoutCatalog.elbow90LR[size]
          : size != dn
              ? (TakeoutCatalog.reducingTeeOutletM[dn]?[size])
              : TakeoutCatalog.tee[dn];
      if (reach == null) return null;
      values.add(reach);
    }
    return values;
  }

  // Restore LR only for the exact, user-confirmed topology and sizes.
  static Map<String, int> confirmedBends(AiScanResult scan) {
    final meta = scan.envelope?['localTeeLr90'];
    const empty = <String, int>{};
    if (scan.envelope?['localIso'] != true || meta is! Map) return empty;
    final t = meta['through'],
        b = meta['outlet'],
        dn = meta['dn'],
        branch = meta['branch'];
    final count = scan.segments.length;
    if (t is! int ||
        b is! int ||
        dn is! int ||
        branch is! int ||
        dn <= 0 ||
        branch <= 0 ||
        t < 1 ||
        b <= t ||
        b >= count ||
        count < 4 ||
        scan.components.length != count - 2) {
      return empty;
    }
    final parts = {for (final f in scan.components) f.id: f};
    final tee = parts['T1'];
    if (tee == null ||
        tee.type != 'tee' ||
        tee.endType != 'BW' ||
        tee.sizeLarge != 'DN$dn' ||
        tee.sizeSmall != 'DN$branch' ||
        tee.branchId != 'S${b + 1}' ||
        tee.runIds.length != 2 ||
        !tee.runIds.contains('S$t') ||
        !tee.runIds.contains('S${t + 1}')) {
      return empty;
    }
    final result = <String, int>{};
    for (final (i, s) in scan.segments.indexed) {
      final size = i >= b ? branch : dn;
      final start = i == 0
          ? null
          : i == t || i == b
              ? 'T1'
              : 'E$i';
      final end = i == count - 1 || i == b - 1
          ? null
          : i == t - 1
              ? 'T1'
              : 'E${i + 1}';
      if (s.id != 'S${i + 1}' ||
          s.dn != size ||
          s.fromId != start ||
          s.toId != end) {
        return empty;
      }
      if (start == null || start == 'T1') continue;
      final elbow = parts[start];
      if (elbow == null ||
          elbow.type != 'elbow90' ||
          elbow.sizeLarge != 'DN$size' ||
          elbow.endType != 'BW' ||
          elbow.label != '90° LR') {
        return empty;
      }
      result[start] = size;
    }
    return result;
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
    final branch = outletDn;
    if (!confirmedBw ||
        branch == null ||
        directions.length != prints.length ||
        lengths.length != prints.length ||
        !directions.indexed
            .every((entry) => accepts(entry.$1, entry.$2, directions)) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      return null;
    }
    for (final (i, mm) in lengths.indexed) {
      final space = elbowSpaceMm(dn, i);
      if (space == null ||
          localIsoMm(localIsoNumber(mm)) != mm ||
          mm <= space + gapMm * welds(i)) {
        return null;
      }
    }
    LocalIsoWitness source(int i) {
      final p = prints[i], w = p.witness;
      if (w.unread || p.readings.contains(lengths[i])) return w;
      return LocalIsoWitness(
          span: w.span, pipe: w.pipe, label: LocalIsoLabel.corrected);
    }

    final base = localIsoDraft(
        [
          for (final (i, mm) in lengths.indexed)
            (
              mm: mm,
              dn: i >= outlet ? branch : dn,
              start: LocalIsoEnd.open,
              end: LocalIsoEnd.open
            )
        ],
        photoHash: hash,
        gapMm: gapMm,
        photoOrder: photoOrder,
        pins: {for (final (i, p) in prints.indexed) i: p.box},
        witnesses: {for (int i = 0; i < prints.length; i++) i: source(i)},
        drawing: drawing,
        sheet: sheet,
        revision: revision);
    final env = base.envelope!, raw = env['result'] as Map;
    final segments = raw['segments'] as List;
    final linked = AiScanResult.fromEnvelope({
      ...env,
      if (bends > 0)
        'localTeeLr90': {
          'through': through,
          'outlet': outlet,
          'dn': dn,
          'branch': branch
        },
      'result': {
        ...raw,
        'segments': [
          for (final (i, segment) in segments.indexed)
            {
              ...segment as Map<String, dynamic>,
              'direction': directions[i],
              'fromId': from(i),
              'toId': to(i),
              'refFrom': from(i) == null ? 'EOP' : 'CL',
              'refTo': to(i) == null ? 'EOP' : 'CL'
            }
        ],
        'components': [
          {
            'id': 'T1',
            'type': 'tee',
            'sizeLarge': 'DN$dn',
            'sizeSmall': 'DN$branch',
            'endType': 'BW',
            'runIds': ['S$through', 'S${through + 1}'],
            'branchId': 'S${outlet + 1}'
          },
          for (int i = 1; i < prints.length; i++)
            if (i != through && i != outlet)
              {
                'id': 'E$i',
                'label': '90° LR',
                'type': 'elbow90',
                'sizeLarge': 'DN${i >= outlet ? branch : dn}',
                'endType': 'BW'
              }
        ]
      }
    });
    if (linked.segments
        .any((s) => localIsoWitness(linked, s.id, s.dimensionMm) == null)) {
      return null;
    }
    return linked;
  }
}
