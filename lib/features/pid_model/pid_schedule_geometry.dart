import 'dart:math' as math;
import 'dart:ui';
import 'pid_info.dart';
import 'pid_reader.dart';
import 'pid_schedule.dart';
import 'pid_vector_anchor.dart';

typedef ScheduleGeometryResult = ({List<PipeTrace> parts, Map<String, dynamic> previous});

/// Materialize only source glyphs supported by one valve-list row on this sheet.
/// Store prior review marks to restore them if the workbook changes. A user's
/// edits or deletions take precedence over any subsequent reimport.
ScheduleGeometryResult applyScheduleGeometry(
    List<PipeTrace> saved,
    List<PidScheduleRow> rows,
    List<PidVectorAnchor> anchors,
    Map<String, dynamic> previous,
    int width,
    int height,
    int turns) {
  final known = indexPidSchedule(rows), reserved = <String>{}, next = <PipeTrace>[];
  final prior = <String, dynamic>{};
  final present = {
    for (final t in saved)
      if (t.info.vectorKey.isNotEmpty) t.info.vectorKey: t
  };
  for (final e in previous.entries) {
    final existing = present[e.key];
    if (existing == null || existing.info.source == PidSource.edited) {
      reserved.add(e.key);
      prior[e.key] = e.value;
    }
  }
  for (final t in saved) {
    final id = t.info.vectorKey;
    if (id.isEmpty || !previous.containsKey(id) || reserved.contains(id)) {
      next.add(t);
      continue;
    }
    if (previous[id] case final Map original) next.add(PipeTrace.read(original));
  }
  Offset mapped(Offset p) {
    for (int i = 0; i < turns % 4; i++) {
      p = Offset(1 - p.dy, p.dx);
    }
    return Offset(p.dx * width, p.dy * height);
  }

  String coords(Offset p) => '${(p.dx * 100).round()},${(p.dy * 100).round()}';
  double distanceToSegment(Offset p, Offset a, Offset b) {
    final diff = b - a;
    if (diff.distanceSquared == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * diff.dx + (p.dy - a.dy) * diff.dy) / diff.distanceSquared)
        .clamp(0.0, 1.0);
    return (p - (a + diff * t)).distance;
  }

  // Importing a list must not draw a new pipe on top of a manually traced one.
  bool overlaps(PipeTrace p, Offset a, Offset b) {
    if (p.info.kind != PidKind.pipe || p.length <= 0) return false;
    final x = Offset(p.x1, p.y1), y = Offset(p.x2, p.y2), u = y - x, v = b - a;
    if (v.distance == 0 || (u.dx * v.dy - u.dy * v.dx).abs() > u.distance * v.distance * .07) {
      return false;
    }
    final tol = math.max(.8, math.max(width, height) * .0012);
    final small = u.distance < v.distance ? [x, y] : [a, b],
        large = u.distance < v.distance ? [a, b] : [x, y];
    return small.every((p) => distanceToSegment(p, large[0], large[1]) < tol);
  }

  final segmentRoutes = <String, Set<String>>{};
  void addPipeRuns(PidVectorAnchor anchor, PidScheduleRow row) {
    for (final (start, end) in anchor.runs) {
      final x = mapped(start), y = mapped(end), ends = [coords(x), coords(y)]..sort();
      final id = 'pipe:${ends.join('/')}';
      final route = row.fields['line'];
      if (route != null && route.isNotEmpty) (segmentRoutes[id] ??= <String>{}).add(route);
      if (reserved.contains(id) || prior.containsKey(id) || next.any((t) => overlaps(t, x, y))) {
        continue;
      }
      next.add(PipeTrace(x.dx, x.dy, y.dx, y.dy, TraceInk.monochrome, PidInfo(vectorKey: id)));
      prior[id] = null;
    }
  }

  final anchorCounts = <String, int>{};
  for (final a in anchors) {
    anchorCounts.update(PidScheduleRow.key(a.tag), (n) => n + 1, ifAbsent: () => 1);
  }
  for (final anchor in anchors) {
    final tag = PidScheduleRow.key(anchor.tag), group = known[tag];
    if (group == null || group.length != 1 || anchorCounts[tag] != 1) continue;
    final row = group.single, family = row.family;
    if (family.$2 != PidKind.valve) continue;
    final a = mapped(anchor.a), b = mapped(anchor.b);
    final label = Rect.fromPoints(mapped(anchor.label.topLeft), mapped(anchor.label.bottomRight));
    final key = 'valve:$tag:${coords((a + b) / 2)}';
    if (reserved.contains(key)) {
      // Valve and pipe edits are independent, including deletion of either component.
      addPipeRuns(anchor, row);
      continue;
    }
    final parts = next.where((t) => PidScheduleRow.key(t.info.tag) == tag).toList();
    if (parts.any((t) =>
        t.info.source == PidSource.edited ||
        t.info.source == PidSource.engineering ||
        t.info.source == PidSource.reviewed ||
        t.info.kind != PidKind.drawingMark)) {
      continue;
    }
    final eligible = parts
        .where((t) => label.inflate(2).contains(Offset((t.x1 + t.x2) / 2, (t.y1 + t.y2) / 2)))
        .toList();
    if (eligible.length > 1) continue;
    final original = eligible.firstOrNull;
    if (original != null) next.remove(original);
    prior[key] = original?.toJson();
    final d1 = row.dn('dn1'), d2 = row.dn('dn2'), dn = d1 != null && d1 == d2 ? d1 : '';
    final glyph = Rect.fromPoints(a, b).inflate((b - a).distance * .26);
    next.add(PipeTrace(
        a.dx,
        a.dy,
        b.dx,
        b.dy,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.valve,
            tag: row.tag,
            valveType: family.$3,
            dn: dn,
            dnOrigin: dn.isEmpty ? '' : 'schedule',
            route: row.fields['line'] ?? '',
            vectorKey: key,
            evidence: label.expandToInclude(glyph),
            original: anchor.tag)));
    addPipeRuns(anchor, row);
  }
  for (var i = 0; i < next.length; i++) {
    final t = next[i], ids = segmentRoutes[t.info.vectorKey];
    if (t.info.kind != PidKind.pipe ||
        t.info.source == PidSource.edited ||
        ids == null ||
        ids.length != 1) {
      continue;
    }
    final tag = ids.single,
        records = known[PidScheduleRow.key(tag)]?.where((r) => r.isPipeLine).toList();
    final dn = records?.length == 1 ? records!.single.uniformDn : null;
    next[i] = t.withInfo(PidInfo.read({
      ...t.info.toJson(),
      'route': tag,
      if (dn != null) 'dn': dn,
      if (dn != null) 'dnOrigin': 'lineSchedule'
    }));
  }
  return (parts: next, previous: prior);
}
