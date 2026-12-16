part of 'pid_project.dart';

double pointDistance(Offset p, PipeTrace t) {
  final a = Offset(t.x1, t.y1), v = Offset(t.x2 - t.x1, t.y2 - t.y1);
  if (v.distanceSquared == 0) return (p - a).distance;
  final u = ((p.dx - a.dx) * v.dx + (p.dy - a.dy) * v.dy) / v.distanceSquared;
  return (p - a - v * u.clamp(0.0, 1.0)).distance;
}

String? componentTag(String text) {
  final match = RegExp(r'^([0-9]{2})[. ]?([0-9]{2})[. ]?([0-9]{2})$').firstMatch(text.trim());
  return match == null ? null : '${match[1]}.${match[2]}.${match[3]}';
}

// A listed pump in an equipment schedule is still searchable as a note,
// but its cell is not a second machine in the process diagram.
bool inPidTable(Rect label, img.Image image) {
  final x = label.center.dx.round(), y = label.center.dy.round();
  bool rulePixel(int xx, int yy, {bool vertical = false}) {
    final p = image.getPixel(xx, yy);
    // A flat shadow can be darker than the old absolute threshold. A
    // printed rule needs contrast across the stroke, not just dark paper.
    if (p.g >= 124) {
      final dx = vertical ? 4 : 0, dy = vertical ? 0 : 4;
      if (xx < dx || yy < dy || xx + dx >= image.width || yy + dy >= image.height ||
          math.max(image.getPixel(xx-dx,yy-dy).g, image.getPixel(xx+dx,yy+dy).g) -
              p.g < 15) {
        return false;
      }
    }
    return p.a >= 180 &&
        p.r < 186 &&
        p.g < 186 &&
        p.b < 186 &&
        math.max(p.r, math.max(p.g, p.b)) - math.min(p.r, math.min(p.g, p.b)) < 30;
  }

  final left = math.max(0, x - 48), right = math.min(image.width - 1, x + 48);
  if (right - left < 65) return false;
  final rows = <int>[];
  for (var yy = math.max(0, y - 64); yy <= math.min(image.height - 1, y + 64); yy++) {
    var count = 0, total = 0;
    for (var xx = left; xx <= right; xx += 4) {
      total++;
      if (rulePixel(xx, yy)) count++;
    }
    if (count >= total * .79 && (rows.isEmpty || yy - rows.last > 2)) rows.add(yy);
  }
  if (rows.length < 4) return false;
  final span = math.max(12.0, math.min(28.0, label.height * 3));
  if (!rows.any((r) => r < y && y - r <= span) || !rows.any((r) => r > y && r - y <= span)) {
    return false;
  }
  rows.sort((a, b) => (a - y).abs().compareTo((b - y).abs()));
  final nearby = rows.take(5).toList()..sort();
  if (nearby.last - nearby.first < 17) return false;
  var before = false, after = false;
  for (var xx = math.max(0, x - 135); xx <= math.min(image.width - 1, x + 135); xx++) {
    var count = 0, total = 0;
    for (var yy = nearby.first; yy <= nearby.last; yy += 2) {
      total++;
      if (rulePixel(xx, yy, vertical: true)) count++;
    }
    if (count < total * .80) continue;
    if (xx < label.left) before = true;
    if (xx > label.right) after = true;
    if (before && after) return true;
  }
  return false;
}

final _pipeDn = RegExp(r'\bDN\s*(\d{1,4})\b', caseSensitive: false);
  // Require an explicit diameter marker and millimetres. A bare pair of
  // numbers can also describe equipment dimensions or an imperial tube.
final _pipeDimensions = RegExp(
      r'(?:[Ø⌀]|\bOD)\s*(\d{1,4}(?:[.,]\d+)?)\s*(?:[x×]\s*(\d{1,3}(?:[.,]\d+)?)\s*)?mm\b',
      caseSensitive: false);

void _readPipeLabels(List<PipeTrace> traces,List<PidNote> notes,{int first=0}) {
  final conflicts = <(int, String)>{};
  final assigned = <int, Map<String, dynamic>>{};
  for (final n in notes) {
    final tag = printedLineId(n.text);
    final nominal = _pipeDn.allMatches(n.text).map((m) => m[1]!).toSet();
    final size = nominal.firstOrNull;
    final dimensions = _pipeDimensions.firstMatch(n.text);
    if (tag == null && size == null && dimensions == null) continue;
    final spaced = _spacedLine.hasMatch(n.text.trim());
    bool parallelToLabel(PipeTrace pipe) {
      // Labels with several fields run along their pipe, even at crossings.
      if (!spaced) return true;
      final dx = (pipe.x2 - pipe.x1).abs(), dy = (pipe.y2 - pipe.y1).abs();
      final vertical = n.box.height > n.box.width;
      final centre = n.box.center;
      return vertical
          ? dy > dx * 3 &&
              centre.dy >= math.min(pipe.y1, pipe.y2) &&
              centre.dy <= math.max(pipe.y1, pipe.y2)
          : dx > dy * 3 &&
              centre.dx >= math.min(pipe.x1, pipe.x2) &&
              centre.dx <= math.max(pipe.x1, pipe.x2);
    }

    final ranked = [
      for (var i = 0; i < traces.length; i++)
        if (traces[i].info.kind==PidKind.pipe && parallelToLabel(traces[i])) (i, pointDistance(n.box.center, traces[i]))
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final simpleDn = size != null && _pipeDn.stringMatch(n.text.trim()) == n.text.trim();
    final maxDistance = spaced
        ? (n.box.shortestSide * 2.2).clamp(7.0, 22.0)
        : simpleDn ? (n.box.shortestSide * 1.1).clamp(32.0, 46.0) : 32.0;
    if (ranked.isEmpty ||
        ranked.first.$2 > maxDistance ||
        (ranked.length > 1 && ranked[1].$2 - ranked.first.$2 < 4)) {
      continue;
    }
    if (ranked.first.$2 > 32) {
      final pipe = traces[ranked.first.$1];
      final horizontal = n.box.width > n.box.height;
      final center = n.box.center;
      if (horizontal != ((pipe.x2 - pipe.x1).abs() > (pipe.y2 - pipe.y1).abs()) ||
          (horizontal
              ? (center.dx - pipe.x1) * (center.dx - pipe.x2) > 0
              : (center.dy - pipe.y1) * (center.dy - pipe.y2) > 0)) {
        continue;
      }
    }
    if(ranked.first.$1<first)continue;
    final m = assigned.putIfAbsent(ranked.first.$1, () => {});
    void observed(String key, Object value) {
      final item = (ranked.first.$1, key);
      if (conflicts.contains(item)) return;
      if (m[key] != null && m[key] != value) {
        conflicts.add(item);
        m.remove(key);
      } else {
        m[key] = value;
      }
    }

    if (tag != null) {
      observed('tag', tag);
      if (m['tag'] != null) {
        m['route'] = tag;
        if (spaced && n.text.length > (m['original'] as String? ?? '').length) {
          m['original'] = n.text;
        }
      } else {
        m.remove('route');
        m.remove('original');
        m['routeConflict'] = true;
      }
    }
    if (size != null) {
      for (final dn in nominal) {
        observed('dn', dn);
      }
      if (m.containsKey('dn') && m['dnOrigin'] != 'pdfText') {
        m['dnOrigin'] = n.pdfText ? 'pdfText' : 'label';
      }
    }
    if (dimensions != null) {
      final od = parseDecimal(dimensions[1]);
      final wall = parseDecimal(dimensions[2]);
      if (od != null && od > 0 && (wall == null || wall > 0 && wall * 2 < od)) {
        observed('odMm', od);
        if (n.pdfText) m['odOrigin'] = 'pdfText';
        if (wall != null) {
          observed('wallMm', wall);
          if (n.pdfText) m['wallOrigin'] = 'pdfText';
        }
      }
    }
    final prev = m['box'] as List<double>?;
    final r = prev == null
        ? n.box
        : n.box.expandToInclude(Rect.fromLTRB(prev[0], prev[1], prev[2], prev[3]));
    m['box'] = [r.left, r.top, r.right, r.bottom];
  }
  for (final e in assigned.entries) {
    if (conflicts.contains((e.key, 'odMm'))) {
      e.value.remove('wallMm');
      e.value['odConflict'] = true;
    }
    if (conflicts.contains((e.key, 'wallMm'))) e.value['wallConflict'] = true;
    if (conflicts.contains((e.key, 'dn'))) e.value['dnOrigin'] = 'conflict';
    if (e.value['odMm'] != null) e.value['odOrigin'] ??= 'label';
    if (e.value['wallMm'] != null) e.value['wallOrigin'] ??= 'label';
    traces[e.key] = traces[e.key].withInfo(PidInfo.read(e.value));
  }
}

List<PipeTrace> interpretDrawing(PidDrawing d, List<PidNote> observations, {List<PipeTrace> rasterValves = const [], List<PidPumpGlyph> rasterPumps = const []}) {
  final raster = img.decodePng(d.preview)!;
  final tables=_RasterTables.find(raster,observations);
  final notes = observations.where((n)=>!tables.at(n.box.center.dx,n.box.center.dy) && !inPidTable(n.box, raster)).toList();
  final symbols=rasterValves.where((s)=>!tables.at(s.info.evidence!.center.dx,s.info.evidence!.center.dy)
      && !inPidTable(s.info.evidence!,raster)).toList();
  final exchangers=printedPlateExchangers(raster).where((e)=>
      !tables.at(e.frame.center.dx,e.frame.center.dy) && !inPidTable(e.frame,raster)).toList();
  final confirmed=[for(final line in d.traces) ...tables.outside(line)];
  final arrowObstacles = [
      for (final n in notes)
        // OCR may interpret a printed tip as a lone V.
        if (!const {'V', 'v', '<', '>', '^'}.contains(n.text.trim())) n.box,
  ];
  if (!d.requireLineEvidence) {
    _recoverPrintedShaft(raster, tables, confirmed, [
      for (final s in symbols) s.info.evidence!,
      for (final e in exchangers) e.frame,
      ...arrowObstacles,
    ]);
  }
  for(final anchored in _valvePortRuns(raster,symbols,tables,exchangers:exchangers)){
    confirmed.addAll(newPidPipeSpans(anchored, confirmed, fadedRaster: raster));
  }
  final requireEvidence = d.requireLineEvidence;
  final isolated=[for(final line in d.unconfirmedLines) ...tables.outside(line)];
  // Faded colour bands are subject to the same evidence rule as solid
  // strokes. A unique nearby DN or line label can still recover a section.
  final labels = notes.where((n) =>
      _pipeDn.hasMatch(n.text) ||
      printedLineId(n.text) != null ||
      _pipeDimensions.hasMatch(n.text));
  if (requireEvidence && labels.isNotEmpty) {
    for (final faint in _fadedProcessRuns(raster, tables, [
      for (final e in exchangers) e.frame,
    ])) {
      isolated.addAll(newPidPipeSpans(faint, [...confirmed, ...isolated]));
    }
  }
  d=PidDrawing(d.width,d.height,d.preview,confirmed,d.detail,isolated);
  final traces = [...d.traces];
  if (d.unconfirmedLines.isNotEmpty) {
    final all = [...traces, ...d.unconfirmedLines];
    final accepted = <PipeTrace>{};
    for (final n in labels) {
      final close = all.where((t) => pointDistance(n.box.center, t) < 24).toList();
      if (close.length == 1 && d.unconfirmedLines.contains(close.single)) {
        accepted.add(close.single);
      }
    }
    if (accepted.isNotEmpty) {
      traces.addAll(accepted);
      d=PidDrawing(d.width,d.height,d.preview,[...traces],d.detail);
    }
  }
  _readPipeLabels(traces,notes);
  bool dark(int x, int y, [int limit = 98]) {
    if (x < 0 || y < 0 || x >= d.width || y >= d.height) return false;
    final p = raster.getPixel(x, y);
    return (p.r + p.g + p.b) / 3 < limit;
  }

  // Two opposing triangle outlines on a process line; all automatic types are candidates.
  final valveCenters = <Offset>[];
  for (final t in d.traces.where((t) => t.ink == TraceInk.monochrome)) {
    final axis = Offset(t.x2 - t.x1, t.y2 - t.y1) / t.length, end = Offset(t.x2, t.y2);
    final side = Offset(-axis.dy, axis.dx);
    final facing = d.traces.where((p) {
      if (p == t || p.ink != t.ink) return false;
      final v = Offset(p.x2 - p.x1, p.y2 - p.y1) / p.length;
      final gap = Offset(p.x1, p.y1) - end, along = gap.dx * axis.dx + gap.dy * axis.dy;
      return v.dx * axis.dx + v.dy * axis.dy > .97 &&
          along >= 12 &&
          along <= 54 &&
          (gap.dx * side.dx + gap.dy * side.dy).abs() < 4;
    }).toList();
    if (facing.length != 1) continue;
    final b = Offset(facing.single.x1, facing.single.y1),
        c = (end + b) * .5,
        r = (b - end).distance * .48;
    bool ink(Offset p) =>
        [-1, 0, 1].any((dx) => [-1, 0, 1].any((dy) => dark(p.dx.round() + dx, p.dy.round() + dy)));
    var hits = 0;
    for (final sign in [-1, 1]) {
      for (final mirror in [-1, 1]) {
        for (final f in [.45, .8]) {
          if (ink(c + axis * (r * f * sign) + side * (r * f * .5 * mirror))) hits++;
        }
      }
    }
    if (hits < 7 || !ink(c) || ink(c + side * (r * .8))) continue;
    final nearby = notes
        .where((n) => n.usableValvePosition && n.readingTurns.isEven && componentTag(n.text) != null && (n.box.center - c).distance < 50)
        .toList();
    final symbol = Rect.fromCenter(center: c, width: 2 * r + 8, height: 2 * r + 8);
    traces.add(PipeTrace(
        end.dx,
        end.dy,
        b.dx,
        b.dy,
        t.ink,
        PidInfo(
            kind: PidKind.valve,
            tag: nearby.length == 1 ? componentTag(nearby.single.text)! : '',
            evidence: nearby.length == 1 ? symbol.expandToInclude(nearby.single.box) : symbol)));
  }
  for (final t in d.traces.where((t) => t.ink != TraceInk.monochrome)) {
    final horiz = (t.x2 - t.x1).abs() > (t.y2 - t.y1).abs();
    for (final end in [Offset(t.x1, t.y1), Offset(t.x2, t.y2)]) {
      for (var q = -22; q <= 22; q += 2) {
        final c = end + (horiz ? Offset(q.toDouble(), 0) : Offset(0, q.toDouble()));
        bool stroke(int x, int y) {
          final a = c.dx.round() + (horiz ? x : y), b = c.dy.round() + (horiz ? y : x);
          // A dark red run in shadow can satisfy every point of the
          // small valve template. Require distinct dark outline pixels.
          bool outline(int x, int y) {
            if (!dark(x, y)) return false;
            final p = raster.getPixel(x, y);
            return math.max(p.r, math.max(p.g, p.b)) -
                    math.min(p.r, math.min(p.g, p.b)) < 46;
          }
          return outline(a, b) ||
              outline(a + 1, b) ||
              outline(a - 1, b) ||
              outline(a, b + 1) ||
              outline(a, b - 1) ||
              outline(a + 1, b + 1);
        }

        if (valveCenters.any((v) => (v - c).distance < 20)) continue;
        for (final r in [6, 9, 12, 16, 19, 20]) {
          final h = (r * .55).round();
          var hits = 0;
          for (final sign in [-1, 1]) {
            for (final s in [-1, 1]) {
              if (stroke(sign * r, s * h)) hits++;
              if (stroke(sign * (r ~/ 2), s * (h ~/ 2))) hits++;
            }
          }
          if (hits < 7 || !stroke(-r, 0) || !stroke(r, 0) || stroke(0, h + 2)) continue;
          valveCenters.add(c);
          final diff = horiz ? Offset(r.toDouble(), 0) : Offset(0, r.toDouble());
          final near = notes
              .where((n) => n.usableValvePosition && n.readingTurns.isEven && componentTag(n.text) != null && (n.box.center - c).distance < 40)
              .toList();
          traces.add(PipeTrace(
              (c - diff).dx,
              (c - diff).dy,
              (c + diff).dx,
              (c + diff).dy,
              t.ink,
              PidInfo(
                  kind: PidKind.valve,
                  tag: near.length == 1 ? componentTag(near.single.text) ?? '' : '',
                  evidence: Rect.fromCenter(center: c, width: 2 * r + 8, height: 2 * r + 8))));
          break;
        }
      }
    }
  }
  // Accept ambiguous I/l as 1 only with independent layout evidence.
  final equipment = <(String, Rect)>[];
  for (final n in notes) {
    final id =
        RegExp(r'^([A-MO-Z]) *([0-9Il]{1,3})$', caseSensitive: false).firstMatch(n.text.trim());
    if (id == null) continue;
    final x = n.box.center.dx.round(), below = n.box.bottom.round();
    Rect? frame;
    for (var y = below + 2; y < math.min(below + 85, d.height - 8); y++) {
      bool top(int px) => [-2, -1, 0, 1, 2].any((dy) => dark(px, y + dy));
      if (!top(x)) continue;
      var l = x, r = x;
      while (l > 1 && top(l - 1)) {
        l--;
      }
      while (r < d.width - 2 && top(r + 1)) {
        r++;
      }
      if (r - l < 55 || r - l < n.box.width * 2.2) continue;
      int bottomOfSide(int start) {
        var xx = start, last = y, misses = 0;
        for (var yy = y + 4; yy < d.height && misses < 8; yy++) {
          final delta = [0, -1, 1, -2, 2].where((dx) => dark(xx + dx, yy, 154)).firstOrNull;
          if (delta == null) {
            misses++;
          } else {
            xx += delta;
            last = yy;
            misses = 0;
          }
        }
        return last;
      }

      // Top edges in a phone photograph can slope several pixels.
      int side(int pos) =>
          [for (var dx = -5; dx <= 5; dx++) bottomOfSide(pos + dx)].reduce(math.max);
      final bottom = math.min(side(l), side(r));
      if (bottom - y < 22) continue;
      if (bottom - y < 45) {
        // Short equipment symbols need a closed bottom and a real external
        // continuation of the port, so a label box is not read as a vessel.
        final tentative =
            Rect.fromLTRB(l.toDouble(), y.toDouble(), r.toDouble(), bottom.toDouble());
        final edgeHits = [
          for (var k = 1; k <= 8; k++)
            [-2, -1, 0, 1, 2].any((dy) => dark(l + (k * (r - l) / 9).round(), bottom + dy, 154))
        ].where((v) => v).length;
        bool externalPort(PipeTrace t) {
          final a = Offset(t.x1, t.y1), b = Offset(t.x2, t.y2);
          for (final (near, far) in [(a, b), (b, a)]) {
            if (tentative.inflate(9).contains(near) &&
                !tentative.deflate(7).contains(near) &&
                !tentative.inflate(20).contains(far) &&
                t.length >= 25) {
              return true;
            }
          }
          return false;
        }

        if (edgeHits < 6 || !d.traces.any(externalPort)) continue;
      }
      frame = Rect.fromLTRB(l.toDouble(), y.toDouble(), r.toDouble(), bottom.toDouble());
      break;
    }
    if (frame == null) continue;
    final tag = id[1]!.toUpperCase() + id[2]!.replaceAll(RegExp('[Il]'), '1');
    equipment.add((tag, frame));
    traces.add(PipeTrace(frame.left, frame.top, frame.right, frame.bottom, TraceInk.symbol,
        PidInfo(kind: PidKind.equipment, tag: tag, evidence: n.box)));
  }

  final framed = [
    ..._exchangerSymbols(d.traces, notes, raster),
    ..._tankSymbols(d.traces, notes, raster)
  ];
  for(final shell in exchangers){
    if(framed.any((e)=>e.frame.inflate(3).contains(shell.frame.center)))continue;
    final box=shell.frame;
    final ports=[for(final p in shell.ports)
      PidPortReference('','','',const [],onSymbol:(
        x:((p.point.dx-box.left)/box.width).clamp(0.0,1.0),
        y:((p.point.dy-box.top)/box.height).clamp(0.0,1.0)))];
    framed.add((frame:box,ink:TraceInk.monochrome,part:PipeTrace(
        shell.a.dx,shell.a.dy,shell.b.dx,shell.b.dy,TraceInk.symbol,
        PidInfo(kind:PidKind.plateExchanger,source:PidSource.candidate,evidence:box,
            equipmentReference:PidEquipmentReference('','',ports,[],fromPhoto:true)))));
  }
  for (final found in framed) {
    equipment.add((found.part.info.tag, found.frame));
    traces.add(found.part);
  }

  final pipeEnds = [
    for (final t in d.traces)
      for (final flip in [false, true])
        (
          t,
          flip ? Offset(t.x1, t.y1) : Offset(t.x2, t.y2),
          (flip ? Offset(t.x1 - t.x2, t.y1 - t.y2) : Offset(t.x2 - t.x1, t.y2 - t.y1)) / t.length
        )
  ];
  final sizes = notes.where((n) => _pipeDn.hasMatch(n.text)).toList();
  for (final n in notes) {
    final id = RegExp(r'^N *([0-9Ilil]{1,3}[a-z]?)$').firstMatch(n.text.trim());
    if (id == null) continue;
    final nearby = sizes
        .where((v) =>
            v.box.top >= n.box.center.dy - 2 &&
            v.box.top < n.box.bottom + 19 &&
            (v.box.left - n.box.left).abs() < 14)
        .toList();
    final nominalReadings = nearby.map((v) => _pipeDn.firstMatch(v.text)![1]!).toSet();
    final raw = id[1]!, tag = 'N${raw.replaceAll(RegExp('[Iil]'), '1')}';
    if (raw != tag.substring(1) && nominalReadings.length != 1) continue;
    final c = n.box.center;
    final ranked = <({PipeTrace t, Offset end, Offset dir, double score})>[];
    for (final (t, end, dir) in pipeEnds) {
      final delta = c - end, along = delta.dx * dir.dx + delta.dy * dir.dy;
      final cross = (delta.dx * dir.dy - delta.dy * dir.dx).abs();
      if (along < -4 || along > 65 || cross > math.max(16.0, n.box.height * .9)) continue;
      ranked.add((t: t, end: end, dir: dir, score: cross * 3 + delta.distance));
    }
    ranked.sort((a, b) => a.score.compareTo(b.score));
    if (ranked.isEmpty || ranked.length > 1 && ranked[1].score - ranked.first.score < 4) continue;
    final hit = ranked.first;
    final units = equipment
        .where((u) => u.$2.inflate(16).contains(c) && !u.$2.deflate(40).contains(c))
        .toList();
    final target = units.length == 1 ? units.single : null;
    final distance = ((c - hit.end).distance - n.box.width * .75).clamp(4.0, 48.0);
    final port = hit.end + hit.dir * distance;
    final size = nominalReadings.length == 1 ? nominalReadings.single : '';
    final evidence = nearby.length == 1 ? n.box.expandToInclude(nearby.single.box) : n.box;
    final attached = hit.t;
    traces.add(PipeTrace(
        hit.end.dx,
        hit.end.dy,
        port.dx,
        port.dy,
        attached.ink,
        PidInfo(
            kind: PidKind.nozzle, tag: tag, dn: size, to: target?.$1 ?? '', evidence: evidence)));
    final index = d.traces.indexOf(attached);
    final meta = traces[index].info.toJson();
    final portName = target == null ? tag : '${target.$1} / $tag';
    if (meta['to'] == '' || meta['to'] == portName) {
      meta['to'] = portName;
    } else if (meta['from'] == '') {
      meta['from'] = portName;
    }
    if (size.isNotEmpty && meta['dn'] == '' && meta['dnOrigin'] != 'conflict') {
      meta['dn'] = size;
      meta['dnOrigin'] = 'nozzle';
    }
    traces[index] = traces[index].withInfo(PidInfo.read(meta));
    // A port printed at a pipe termination can resemble an inline valve.
    traces.removeWhere((v) =>
        v.info.kind == PidKind.valve &&
        v.info.tag.isEmpty &&
        pointDistance(Offset((v.x1 + v.x2) / 2, (v.y1 + v.y2) / 2), traces.last) < 10);
  }

  // Look for two open triangular ports at right angles around a dark hub.
  // A number beside a line alone is insufficient to infer an angle valve.
  for (final n in notes) {
    final tag = componentTag(n.text);
    if (tag == null || n.readingTurns.isOdd || !n.usableValvePosition) continue;
    final matches = <({Offset c, PipeTrace pipe, Offset dir, Offset side, int score})>[];
    for (final (pipe, end, outward) in pipeEnds) {
      if ((end - n.box.center).distance > 64) continue;
      final dir = -outward;
      for (var gap = 0; gap <= 30; gap += 2) {
        final c = end + outward * gap.toDouble();
        if ((c.dx - n.box.center.dx).abs() > n.box.width / 2 + 4 ||
            c.dy < n.box.top - 18 ||
            c.dy > n.box.bottom + 30) {
          continue;
        }
        bool ink(Offset p) =>
            dark(p.dx.round(), p.dy.round()) || dark(p.dx.round() + 1, p.dy.round());
        if (!ink(c) || !ink(c + const Offset(0, 2)) || !ink(c + const Offset(2, 0))) continue;
        for (final side in [Offset(-dir.dy, dir.dx), Offset(dir.dy, -dir.dx)]) {
          for (final arm in [10.0, 15.0, 20.0, 24.0]) {
            int triangle(Offset axis, Offset normal) {
              var count = 0;
              for (final distance in [.42, .70, .94]) {
                for (final sign in [-1, 1]) {
                  final point =
                      c + axis * (arm * distance) + normal * (arm * distance * .46 * sign);
                  if ([-1, 0, 1].any((j) => ink(point + normal * j.toDouble()))) count++;
                }
              }
              return count;
            }

            final a = triangle(dir, side), b = triangle(side, dir);
            if (a >= 4 && b >= 5 && !ink(c - side * arm * .8) && !ink(c - dir * arm * .8)) {
              matches.add((c: c, pipe: pipe, dir: dir, side: side, score: a + b));
            }
          }
        }
      }
    }
    matches.sort((a, b) => b.score.compareTo(a.score));
    if (matches.isEmpty) continue;
    final best = matches.first, c = best.c;
    if (matches.any((m) => m.score >= best.score - 1 && (m.c - c).distance > 13)) continue;
    if (traces.any(
        (t) => t.info.kind == PidKind.valve && t.info.tag.isNotEmpty && pointDistance(c, t) < 10)) {
      continue;
    }
    final d1 = c - best.dir * 10, d2 = c + best.dir * 10;
    final source = traces[d.traces.indexOf(best.pipe)].info;
    traces.add(PipeTrace(
        d1.dx,
        d1.dy,
        d2.dx,
        d2.dy,
        best.pipe.ink,
        PidInfo(
            kind: PidKind.valve,
            valveType: ValveType.angle,
            mirrored: best.dir.dx * best.side.dy - best.dir.dy * best.side.dx < 0,
            tag: tag,
            dn: source.dn,
            to: source.to,
            evidence: n.box.expandToInclude(Rect.fromCenter(center: c, width: 36, height: 40)))));
  }
  traces.removeWhere((t) {
    if (t.info.kind == PidKind.pipe &&
        framed.any((e) =>
            e.ink == t.ink &&
            e.frame.inflate(3).contains(Offset(t.x1, t.y1)) &&
            e.frame.inflate(3).contains(Offset(t.x2, t.y2)))) {
      return true;
    }
    if (t.ink != TraceInk.monochrome || t.info.kind != PidKind.pipe) return false;
    final a = Offset(t.x1, t.y1), b = Offset(t.x2, t.y2);
    return equipment.any((unit) {
      final r = unit.$2.inflate(6);
      if (!r.contains(a) || !r.contains(b)) return false;
      return [unit.$2.left, unit.$2.right]
              .any((x) => (a.dx - x).abs() < 6 && (b.dx - x).abs() < 6) ||
          [unit.$2.top, unit.$2.bottom].any((y) => (a.dy - y).abs() < 6 && (b.dy - y).abs() < 6);
    });
  });
  bool pumpStroke(int x, int y, [int limit = 155]) {
    if (x < 0 || y < 0 || x >= raster.width || y >= raster.height) return false;
    final p = raster.getPixel(x, y);
    return dark(x, y, limit) || (p.r - p.g > 26 && p.r - p.b > 26 && p.g < 216);
  }

  // Recover faint coloured pipes after checking the hardware silhouettes.
  // A nozzle's short flange stub and an exchanger's frame do not form a valve.
  final bodies=[for(final s in symbols) if(s.info.evidence case final box?)box,
      for(final e in exchangers)e.frame,for(final f in framed) f.frame];
  final originalCount=traces.length;
  if (!requireEvidence) {
    for (final faint in _fadedProcessRuns(raster, tables, bodies)) {
      final extra = newPidPipeSpans(faint, traces, fadedRaster: raster);
      if (extra.length == 1 && extra.single.length < 12 &&
          _extendFadedEnd(faint, extra.single, traces, raster)) {
        continue;
      }
      traces.addAll(extra);
    }
    // Only the newly detected, unlabelled spans may be joined. Earlier
    // strokes still block a join at crossings, including manual edits.
    if (traces.length > originalCount + 1) {
      _recoverPrintedShaft(raster, tables, traces, [...bodies, ...arrowObstacles],
          firstFaded: originalCount);
    }
  }
  if(traces.length>originalCount)_readPipeLabels(traces,notes,first:originalCount);
  final linked = withInlinePumps(
      linkPipeRoutes(mergeRasterValveSymbols(withEquipmentEnds(withControlLeads(traces, notes), equipment), symbols), notes, raster:raster),
      notes,
      pumpStroke);
  // Follow the instrument signal line to its tap. It is not a process pipe.
  for (final note in notes) {
    final code = note.text.trim().toUpperCase();
    if (!RegExp(r'^[PTFL](?:I|T|C|R|A){1,3}$').hasMatch(code)) continue;
    final labels = notes
        .where((n) =>
            n != note &&
            n.box.top >= note.box.center.dy &&
            n.box.top - note.box.bottom < 32 &&
            (n.box.center.dx - note.box.center.dx).abs() < 16 &&
            componentTag(n.text.replaceAll(RegExp(r' [Oo]{2} '), ' 00 ')) != null)
        .toList();
    if (labels.length != 1) continue;
    final id = labels.single, x = note.box.center.dx;
    final start = id.box.bottom + 6;
    final supporting = <({PipeTrace pipe, double y})>[];
    for (final line in linked.where(
        (p) => p.info.kind == PidKind.pipe && (p.y2 - p.y1).abs() < (p.x2 - p.x1).abs() * .1)) {
      if (x < math.min(line.x1, line.x2) || x > math.max(line.x1, line.x2)) continue;
      final y = line.y1 + (x - line.x1) * (line.y2 - line.y1) / (line.x2 - line.x1);
      if (y < start + 18 || y > start + 150) continue;
      var hits = 0, total = 0;
      for (var yy = start.round(); yy < y - 2; yy += 2) {
        total++;
        if ([-2, -1, 0, 1, 2].any((dx) => dark(x.round() + dx, yy, 140))) hits++;
      }
      if (hits >= total * .80) supporting.add((pipe: line, y: y));
    }
    if (supporting.length != 1) continue;
    final support = supporting.single;
    final tag = componentTag(id.text.replaceAll(RegExp(r' [Oo]{2} '), ' 00 '))!;
    linked.add(PipeTrace(
        x,
        support.y,
        x,
        math.max(start, support.y - 36),
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.instrument,
            tag: '$code $tag',
            route: support.pipe.info.route,
            to: support.pipe.info.tag,
            evidence: note.box.expandToInclude(id.box).inflate(3))));
  }
  final pumps = withFlangedPumpSymbols(linked, notes, raster, blocked:[for(final e in exchangers)e.frame]);
  for (final glyph in rasterPumps) {
    final center = glyph.center;
    final body = Rect.fromCircle(center: center, radius: glyph.radius);
    if (tables.at(center.dx, center.dy) || inPidTable(body, raster) ||
        exchangers.any((e) => e.frame.contains(center)) ||
        pumps.any((p) => p.info.kind == PidKind.pump &&
          (center - Offset((p.x1+p.x2)/2,(p.y1+p.y2)/2)).distance < glyph.radius * 1.6)) {
      continue;
    }
    final labels = notes.where((n) => !glyph.plate.isEmpty && glyph.plate.inflate(1).contains(n.box.center) &&
        RegExp(r'^P[ -]?\d{1,4}$',caseSensitive:false).hasMatch(n.text.trim())).map((n)=>n.text.trim().toUpperCase()).toSet();
    final a = center - glyph.axis*glyph.radius, b = center + glyph.axis*glyph.radius;
    attachPhotographedPumpStems(pumps, glyph, raster);
    pumps.add(PipeTrace(a.dx, a.dy, b.dx, b.dy, TraceInk.symbol, PidInfo(
        kind: PidKind.pump, tag: labels.length == 1 ? labels.single : '', evidence: body,
        equipmentReference: PidEquipmentReference('', '', [
          for(final (id,p) in [('symbolStart',a),('symbolEnd',b)])
            PidPortReference(id, '', '', const [],
                onSymbol:(x:((p.dx-body.left)/body.width).clamp(0,1),y:((p.dy-body.top)/body.height).clamp(0,1)))
        ], const [], fromPhoto:true))));
  }
  final housings=pumps.where((p)=>p.info.kind==PidKind.pump).toList();
  final filtered=pumps.where((part)=>!_pumpFlangeMark(part,housings,raster)).toList();
  final assemblies = withEvrbAssemblies(PidDrawing(d.width, d.height, d.preview, filtered), raster,notes:notes);
  final located = mergeRasterValveSymbols(assemblies, symbols);
  final parts = clearAmbiguousValveTags(withValveTags(located, notes));
  return withDrawingMarks(withCatalogNumbers(parts, notes), notes);
}

/// Match a short, visible neck to an existing pipe ending at the housing.
/// Never jump an intervening fitting or choose between competing pipe ends.
void attachPhotographedPumpStems(List<PipeTrace> parts, PidPumpGlyph pump, img.Image raster) {
  bool visibleInk(Offset p, Offset side) {
    double light(double across) {
      final q=p+side*across;
      final x=q.dx.round(), y=q.dy.round();
      if (x<0 || y<0 || x>=raster.width || y>=raster.height) return 255;
      return raster.getPixel(x,y).luminance.toDouble();
    }
    return math.min(light(-2.8),light(2.8))-math.min(light(0),math.min(light(-.7),light(.7)))>13;
  }
  for (final sign in [-1.0,1.0]) {
    final axis=pump.axis*sign, side=Offset(-axis.dy,axis.dx), port=pump.center+axis*pump.radius;
    final options=<(int,bool)>[];
    for(final (i,line) in parts.indexed) {
      if(line.info.kind!=PidKind.pipe || line.info.source!=PidSource.candidate || line.length<6 ||
          line.info.flowMark!=null) {
        continue;
      }
      final a=Offset(line.x1,line.y1), b=Offset(line.x2,line.y2);
      final first=(a-port).distance<(b-port).distance, near=first?a:b;
      final u=(first?b-a:a-b)/line.length;
      if (u.dx*axis.dx+u.dy*axis.dy<.96)continue;
      final gap=near-port, along=gap.dx*axis.dx+gap.dy*axis.dy;
      if(along < -math.min(2.5,pump.radius*.45) || along > pump.radius*.87 ||
          (gap.dx*side.dx+gap.dy*side.dy).abs()>1.9) {
        continue;
      }
      final span=Rect.fromPoints(port,near).inflate(.55);
      if(parts.any((t)=>t.info.kind==PidKind.valve && span.contains(Offset((t.x1+t.x2)/2,(t.y1+t.y2)/2))))continue;
      if(along>1){
        final steps=gap.distance.ceil(),hits=List.generate(steps+1,(n)=>visibleInk(Offset.lerp(port,near,n/steps)!,side));
        if(hits.where((v)=>v).length<hits.length*.73)continue;
      } else if (!visibleInk(port + axis * 1.2, side)) {
        continue;
      }
      options.add((i,first));
    }
    if(options.length==1){
      final (i,first)=options.single;
      final line=parts[i];
      parts[i]=first ? PipeTrace(port.dx,port.dy,line.x2,line.y2,line.ink,line.info) :
          PipeTrace(line.x1,line.y1,port.dx,port.dy,line.ink,line.info);
    }
  }
}

/// Two short flange bars with a thin neck at a pump port are a connection
/// detail. A nearby valve with its own body or a legible tag remains a part.
bool _pumpFlangeMark(PipeTrace mark,List<PipeTrace> pumps,img.Image image) {
  if(mark.info.kind!=PidKind.valve || mark.info.valveType!=ValveType.unknown ||
      mark.info.tag.isNotEmpty || mark.ink==TraceInk.symbol || mark.length<5) {
    return false;
  }
  final center=Offset((mark.x1+mark.x2)/2,(mark.y1+mark.y2)/2);
  final axis=Offset(mark.x2-mark.x1,mark.y2-mark.y1)/mark.length,side=Offset(-axis.dy,axis.dx);
  bool dark(Offset p){
    final x=p.dx.round(),y=p.dy.round();
    if(x<0 || y<0 || x>=image.width || y>=image.height)return false;
    final px=image.getPixel(x,y);
    return px.luminance<138 && px.a>=180;
  }
  for(final pump in pumps){
    final radius=pump.length/2,fromBody=center-Offset((pump.x1+pump.x2)/2,(pump.y1+pump.y2)/2);
    final distance=fromBody.distance;
    if(distance<radius*.85 || distance>radius+mark.length*.90 || mark.length>radius*1.0)continue;
    if((fromBody.dx*axis.dx+fromBody.dy*axis.dy).abs()/distance<.96)continue;
    final half=(mark.length*.47).round().clamp(3,12);
    final bars=<int>[];
    final limit=(mark.length*.78).ceil();
    for(var d=-limit;d<=limit;d++){
      final p=center+axis*d.toDouble();
      var ink=0;
      for(var j=-half;j<=half;j++){
        if(dark(p+side*j.toDouble()))ink++;
      }
      if(ink>=(2*half+1)*.77)bars.add(d);
    }
    // A real narrow neck is visible beside the paired bars; an outlined valve
    // has lateral body edges in this region.
    for(final a in bars){
      for(final b in bars){
        if(b-a<2 || b-a>math.max(5.0,mark.length*.43) ||
            !List.generate(b-a-1,(i)=>a+i+1).any((d)=>!bars.contains(d))) {
          continue;
        }
        for(final sign in [-1,1]){
          var thin=0;
          for(var j=1;j<=5;j++){
            final p=center+axis*((sign<0?a:b)+sign*j).toDouble();
            final flank=side*(half*.80);
            if(dark(p) && !dark(p+flank) && !dark(p-flank))thin++;
          }
          if(thin>=4)return true;
        }
      }
    }
  }
  return false;
}

/// Circular pump symbol with a chevron and two perpendicular ports. Search
/// locally at process pipe ends; the symbol can face any cardinal direction.
List<PipeTrace> withFlangedPumpSymbols(
    List<PipeTrace> parts, List<PidNote> notes, img.Image raster,{List<Rect> blocked=const []}) {
  final stems = parts.where((p) =>
      p.info.kind == PidKind.pipe &&
      p.ink != TraceInk.monochrome &&
      p.length >= 17 &&
      math.min((p.y2 - p.y1).abs(), (p.x2 - p.x1).abs()) <=
          .18 * math.max((p.y2 - p.y1).abs(), (p.x2 - p.x1).abs()));
  if (raster.width < 46 || raster.height < 46) return parts;
  final w = raster.width, h = raster.height;
  final pixels = Uint8List(w * h);
  // Allow a one-pixel registration error on antialiased symbol outlines.
  for (final p in raster) {
    if (p.a < 180 || p.luminance >= 135 || p.x <= 0 || p.x >= w - 1 || p.y <= 0 || p.y >= h - 1) {
      continue;
    }
    for (var dy = -1; dy <= 1; dy++) {
      final i = (p.y + dy) * w + p.x;
      pixels[i - 1] = pixels[i] = pixels[i + 1] = 1;
    }
  }
  int pixel(double x, double y) {
    final xx = x.round(), yy = y.round();
    return xx >= 0 && yy >= 0 && xx < w && yy < h ? pixels[yy * w + xx] : 0;
  }

  final circle =
      List.generate(24, (i) => Offset(math.cos(i * math.pi / 12), math.sin(i * math.pi / 12)));
  final rimChecks = <(int,int,int),bool>{};
  final ringSamples = List.generate(32,(i) => Offset(math.cos(i*math.pi/16),math.sin(i*math.pi/16)));
  bool closedHousing(int x,int y,int radius) => rimChecks.putIfAbsent((x,y,radius),(){
    // Adjacent hatch marks or a vent cap can resemble a ring after dilation.
    // Check for actual dark strokes against both flanks in the source image.
    for (final shift in [Offset.zero, const Offset(-1,0), const Offset(1,0), const Offset(0,-1),
        const Offset(0,1), const Offset(-1,-1),const Offset(-1,1),const Offset(1,-1),const Offset(1,1)]) {
      for (final change in [0,-1,1]) {
        var hits=0;
        final crisp=[0,0,0,0];
        for (final (index,d) in ringSamples.indexed) {
          double light(double offset) => raster.getPixel(
              (x+shift.dx+(radius+change+offset)*d.dx).round(),
              (y+shift.dy+(radius+change+offset)*d.dy).round()).luminance.toDouble();
          final dark=math.min(light(0),math.min(light(-.65),light(.65)));
          final contrast=math.min(light(-2.7),light(2.7))-dark;
          if(contrast>11) hits++;
          if(contrast>170)crisp[index~/8]++;
          if(hits>=24)return true;
          if(hits+ringSamples.length-index-1<21)break;
        }
        // One-pixel line art can alias on the ring's oblique arcs.
        if(crisp.every((n)=>n>=2) && crisp.reduce((a,b)=>a+b)>=21)return true;
      }
    }
    return false;
  });
  final result = [...parts];
  final tested = Uint8List(w * h);
  void inspect(Offset end, Offset search, {required bool fallback, int? seedRadius}) {
    final across = Offset(search.dy, -search.dx);
    Offset? center;
    var radius = 0.0, best = 36;
    var inletAxis = Offset.zero;
    final stride = fallback ? 1 : 2;
    for (var u = seedRadius == null ? -6 : 0; u <= (seedRadius == null ? 6 : 0); u += stride) {
      for (var v = seedRadius == null ? 11 : 0; v <= (seedRadius != null ? 0 : fallback ? 60 : 40); v += stride) {
        final pos = end + across * u.toDouble() + search * v.toDouble();
        final x = pos.dx.round(), y = pos.dy.round();
        if (x < 22 || y < 22 || x >= w - 22 || y >= h - 22 || blocked.any((box)=>box.contains(pos))) continue;
        final direction = fallback
            ? 16
            : search.dx < 0
                ? 1
                : search.dx > 0
                    ? 2
                    : search.dy < 0
                        ? 4
                        : 8;
        final posIndex = y * w + x;
        if (seedRadius == null) {
          if ((tested[posIndex] & direction) != 0) continue;
          tested[posIndex] |= direction;
        }
        for (var r = seedRadius?.toDouble() ?? 9.0; r <= (seedRadius ?? 18); r++) {
          if (pixel(x.toDouble(), y - r) +
                  pixel(x.toDouble(), y + r) +
                  pixel(x - r, y.toDouble()) +
                  pixel(x + r, y.toDouble()) <
              4) {
            continue;
          }
          var rim = 0;
          for (final p in circle) {
            rim += pixel(x + p.dx * r, y + p.dy * r);
          }
          if (rim < 23) continue;
          for (final axis in fallback
              ? const [Offset(0, 1), Offset(0, -1), Offset(1, 0), Offset(-1, 0)]
              : [search]) {
            final side = Offset(axis.dy, -axis.dx);
            int ink(double a, double b) =>
                pixel(x + side.dx * a + axis.dx * b, y + side.dy * a + axis.dy * b);
            var score = rim;
            for (final f in [.25, .42, .6, .75]) {
              score += ink(-f * r, -r * (1 - f)) + ink(f * r, -r * (1 - f));
            }
            var left = 0, right = 0;
            for (final gap in [2, 4, 6]) {
              score += ink(0, -r - gap);
              left += ink(-r - gap, 0);
              right += ink(r + gap, 0);
            }
            score += math.max(left, right);
            if (score <= best || left == right) continue;
            var light = 0, corners = 0;
            for (final a in [-.6, -.3, 0.0, .3, .6]) {
              for (final b in [0.0, .25, .5, .65]) {
                light += 1 - ink(a * r, b * r);
              }
            }
            for (final a in [-r, r]) {
              for (final b in [-r, r]) {
                corners += 1 - ink(a, b);
              }
            }
            if (light < 7 || corners < 3) continue;
            // A hollow circle and its antialiased rim can mimic the chevron
            // after dilation. Require original ink inside the rotor field.
            var interiorInk = 0;
            final innerRadius = (r * .50).floor();
            for (var dy = -innerRadius; dy <= innerRadius && interiorInk < 2; dy++) {
              for (var dx = -innerRadius; dx <= innerRadius && interiorInk < 2; dx++) {
                if (dx * dx + dy * dy > innerRadius * innerRadius) continue;
                final original = raster.getPixel(x + dx, y + dy);
                if (original.a >= 180 && original.luminance < 135) interiorInk++;
              }
            }
            if (interiorInk < 2) {
              // Unlettered symbols have an empty central disc. Both arms
              // of their chevron must survive in the original pixels.
              bool stroke(double a, double b) {
                final original = raster.getPixel((x + side.dx * a + axis.dx * b).round(),
                    (y + side.dy * a + axis.dy * b).round());
                return original.a >= 180 && original.luminance < 135;
              }

              final arms = [-1, 1].every((sign) =>
                  [.42, .5, .58].where((f) => stroke(sign * f * r, -r * (1 - f))).length >= 2);
              if (!arms) continue;
            }
            if (seedRadius != null) {
              // Without a previously traced pipe, require a physical flange
              // across each of the two orthogonal port stems. A circle and
              // text inside an instrument bubble cannot establish a pump.
              final sign = right > left ? 1 : -1;
              final wing = math.max(3.0, r * .27);
              bool crossbar(bool axial) {
                for (var gap = 3; gap <= r * .85; gap++) {
                  final d = r + gap;
                  final hits = axial
                      ? ink(-wing, -d) + ink(0, -d) + ink(wing, -d)
                      : ink(sign * d, -wing) + ink(sign * d, 0) + ink(sign * d, wing);
                  if (hits == 3) return true;
                }
                return false;
              }
              if (!crossbar(true) || !crossbar(false)) continue;
            }
            if (!closedHousing(x,y,r.toInt())) continue;
            best = score;
            center = Offset(x.toDouble(), y.toDouble());
            radius = r;
            inletAxis = right > left ? side : -side;
          }
        }
      }
    }
    if (center == null) return;
    final c = center;
    if (result.any((p) => p.info.kind == PidKind.pump && pointDistance(c, p) < radius)) return;
    final labels = notes
        .where((n) =>
            componentTag(n.text) != null &&
            (n.box.center.dx - c.dx).abs() < radius &&
            n.box.center.dy > c.dy + radius * .85 &&
            n.box.center.dy < c.dy + radius * 2)
        .toList();
    var tag = '';
    if (labels.length == 1) {
      final guess = componentTag(labels.single.text)!;
      if (!notes.any((n) =>
          componentTag(n.text) == guess &&
          (n.box.center - labels.single.box.center).distance > radius)) {
        tag = guess;
      }
    }
    result.removeWhere((p) =>
        p.info.kind == PidKind.valve &&
        p.info.source == PidSource.candidate &&
        (Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2) - c).distance < radius + 8);
    final symbol = Rect.fromCircle(center: c, radius: radius + 3);
    result.add(PipeTrace(
        c.dx + inletAxis.dx * radius,
        c.dy + inletAxis.dy * radius,
        c.dx - inletAxis.dx * radius,
        c.dy - inletAxis.dy * radius,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.pump,
            tag: tag,
            evidence: tag.isEmpty ? symbol : symbol.expandToInclude(labels.single.box))));
  }

  // Try the port directly beyond a line end first. A scan can lose the
  // short stroke between the casing and a nearby tee. Inspect that local
  // neighbourhood only after the direct evidence has been considered.
  for (final fallback in [false, true]) {
    for (final stem in stems) {
      final start = Offset(stem.x1, stem.y1), end = Offset(stem.x2, stem.y2);
      final delta = end - start;
      final axis =
          delta.dx.abs() > delta.dy.abs() ? Offset(delta.dx.sign, 0) : Offset(0, delta.dy.sign);
      for (final (point, dir) in [(end, axis), (start, -axis)]) {
        inspect(point, dir, fallback: fallback);
        if (fallback) {
          final normal = Offset(dir.dy, -dir.dx);
          inspect(point, normal, fallback: true);
          inspect(point, -normal, fallback: true);
        }
      }
    }
  }
  // A photocopy can lose every coloured line while the black machine symbols
  // remain clear. Seed potential circles from opposing edges. Only a small
  // fraction pass the full outline, chevron, perpendicular ports and flanges.
  final known = Uint8List(w * h);
  void cover(PipeTrace pump) {
    final cx = ((pump.x1 + pump.x2) / 2).round(), cy = ((pump.y1 + pump.y2) / 2).round();
    final r = math.max(8, (pump.length * .55).round());
    for (var y = math.max(0,cy-r); y <= math.min(h-1,cy+r); y++) {
      final left=math.max(0,cx-r), right=math.min(w-1,cx+r);
      known.fillRange(y*w+left,y*w+right+1,1);
    }
  }
  for (final p in result.where((p) => p.info.kind == PidKind.pump)) {
    cover(p);
  }
  for (var y = 22; y < h-22; y++) {
    for (var x = 22; x < w-22; x++) {
      final i=y*w+x;
      if (known[i] != 0) continue;
      for (var r = 9; r <= 18; r++) {
        if (pixels[i-r] == 0 || pixels[i+r] == 0 || pixels[i-r*w] == 0 || pixels[i+r*w] == 0) continue;
        // The corners around a circle must show paper. Reject filled
        // backgrounds and rectangular marks before testing the rotor field.
        final vertical = w*r;
        if (pixels[i-vertical-r]+pixels[i-vertical+r]+pixels[i+vertical-r]+pixels[i+vertical+r]>1) continue;
        final diagonal=(r*.7071).round(), dx=diagonal, dy=w*diagonal;
        if (pixels[i-dy-dx]+pixels[i-dy+dx]+pixels[i+dy-dx]+pixels[i+dy+dx] < 3) continue;
        final last=result.lastOrNull;
        inspect(Offset(x.toDouble(),y.toDouble()),Offset.zero,fallback:true,seedRadius:r);
        if (result.isNotEmpty && !identical(result.last,last)) {
          cover(result.last);
          break;
        }
      }
    }
  }
  return result;
}

// Several nearby symbols can claim the same OCR label. Keep the label as a
// selectable drawing mark until the owner of that identifier can be resolved.
List<PipeTrace> clearAmbiguousValveTags(List<PipeTrace> parts) {
  final counts = <String, int>{};
  for (final part in parts) {
    final tag = componentTag(part.info.tag);
    if (tag != null && part.info.kind != PidKind.pipe && part.info.kind != PidKind.drawingMark) {
      counts.update(tag, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  return [
    for (final part in parts)
      if (part.info.source == PidSource.candidate &&
          part.info.kind == PidKind.valve &&
          (counts[componentTag(part.info.tag)] ?? 0) > 1)
        part.withInfo(PidInfo.read({...part.info.toJson(), 'tag': ''}))
      else
        part
  ];
}

// A two-line instrument bubble and a lead terminating at its rim provide
// evidence for an instrument connection. Colour on its own has no such meaning.
List<PipeTrace> withControlLeads(List<PipeTrace> parts, List<PidNote> notes) {
  final rows = <({String code, String id, Rect box})>[];
  for (final top in notes) {
    final code = top.text.trim().toUpperCase();
    if (!RegExp(r'^(?:[TPLF][ITCARS]{1,5}|HS)$').hasMatch(code)) continue;
    final lower = notes
        .where((n) =>
            RegExp(r'^\d{2,5}[.]\d{1,3}(?:[.]\d{1,3})?$').hasMatch(n.text.trim()) &&
            n.box.center.dy > top.box.bottom &&
            n.box.top - top.box.bottom <= top.box.height * 1.7 + 2 &&
            (n.box.center.dx - top.box.center.dx).abs() <= math.max(5, top.box.width * .4))
        .toList();
    if (lower.length != 1) continue;
    rows.add(
        (code: code, id: lower.single.text.trim(), box: top.box.expandToInclude(lower.single.box)));
  }
  if (rows.isEmpty) return parts;
  final leads = parts
      .where((p) =>
          p.info.kind == PidKind.pipe &&
          p.info.tag.isEmpty &&
          p.info.dn.isEmpty &&
          p.info.outerDiameterMm == null &&
          p.info.wallMm == null &&
          !p.info.odConflict &&
          !p.info.wallConflict &&
          p.info.dnOrigin != 'conflict' &&
          p.info.to.isEmpty &&
          p.info.from.isEmpty &&
          p.info.route.isEmpty &&
          [TraceInk.blue, TraceInk.green].contains(p.ink))
      .toList();
  List<Offset> ends(PipeTrace p) => [Offset(p.x1, p.y1), Offset(p.x2, p.y2)];
  final linked = <PipeTrace, String>{};
  final markers = <PipeTrace>[];
  for (final row in rows) {
    final hits = <PipeTrace>{};
    final box = row.box, tag = '${row.code} ${row.id}';
    for (final line in leads) {
      final points = ends(line);
      for (final (near, far) in [(points.first, points.last), (points.last, points.first)]) {
        if (box.contains(near) || !box.inflate(math.max(6, box.height * .6)).contains(near)) {
          continue;
        }
        final inward = (near - far) / line.length;
        if (box.inflate(1).contains(near + inward * (box.height * .6))) hits.add(line);
      }
    }
    if (hits.length != 1) continue;
    final branch = <PipeTrace>{}, pending = [hits.single];
    while (pending.isNotEmpty) {
      final current = pending.removeLast();
      if (!branch.add(current)) continue;
      for (final end in ends(current)) {
        final neighbors = leads
            .where((other) =>
                other != current &&
                other.ink == current.ink &&
                ends(other).any((point) => (point - end).distance <= 4))
            .toList();
        if (neighbors.length == 1) pending.add(neighbors.single);
      }
    }
    for (final line in branch) {
      linked.update(line, (v) => v.split(' / ').contains(tag) ? v : '$v / $tag',
          ifAbsent: () => tag);
    }
    final c = box.center;
    markers.add(PipeTrace(
        c.dx - 3,
        c.dy,
        c.dx + 3,
        c.dy,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.drawingMark,
            tag: tag,
            original: row.code,
            controlMark: true,
            evidence: box)));
  }
  return [
    for (final p in parts)
      if (linked[p] case final tag?)
        p.withInfo(PidInfo(kind: PidKind.instrumentLine, from: tag, source: PidSource.candidate))
      else
        p,
    ...markers
  ];
}

// An unnumbered connection can still end directly at a drawn equipment wall.
// Test the direction at the endpoint to reject pipes running beside the wall.
List<PipeTrace> withEquipmentEnds(List<PipeTrace> parts, List<(String, Rect)> equipment) {
  if (equipment.isEmpty) return parts;
  return parts.map((part) {
    final info = part.info;
    if (info.kind != PidKind.pipe || part.length < 20) return part;
    final a = Offset(part.x1, part.y1), b = Offset(part.x2, part.y2);
    final names = {
      for (final end in [info.from, info.to])
        if (end.isNotEmpty) end
    };
    for (final (near, far) in [(a, b), (b, a)]) {
      final direction = (near - far) / part.length;
      final devices = equipment.where((unit) {
        final rect = unit.$2;
        return rect.inflate(5).contains(near) &&
            !rect.deflate(4).contains(near) &&
            rect.deflate(1).contains(near + direction * 9) &&
            !rect.inflate(5).contains(near - direction * 18);
      }).toList();
      if (devices.length != 1) continue;
      final tag = devices.single.$1;
      if (!names.any((name) => name.split('/').first.trim() == tag)) names.add(tag);
    }
    if (names.isEmpty || names.length > 2) return part;
    final updated = info.toJson();
    for (final name in names.where((n) => n != info.from && n != info.to)) {
      if (updated['to'] == '') {
        updated['to'] = name;
      } else if (updated['from'] == '') {
        updated['from'] = name;
      }
    }
    return part.withInfo(PidInfo.read(updated));
  }).toList();
}

// Read a pump as a circular machine inserted between two pipe ends. The
// symbol and its nearby tag/description must agree before replacing a mark.
List<PipeTrace> withInlinePumps(
    List<PipeTrace> parts, List<PidNote> notes, bool Function(int, int, [int]) dark) {
  final tags = notes
      .where(
          (n) => RegExp(r'^P[M]?[- ]?\d{1,4}[A-Z]?$', caseSensitive: false).hasMatch(n.text.trim()))
      .toList();
  final names = notes
      .where((n) => RegExp(
              r'^(?:(?:centrifugal|hygienic|sanitary) pump|pump|pumpe(?: allg\.?)?|pompa(?: wirowa)?|kreiselpumpe)$',
              caseSensitive: false)
          .hasMatch(n.text.trim()))
      .toList();
  if (tags.isEmpty && names.isEmpty) return parts;
  final result = [...parts];
  final pipes = parts.where((t) => t.info.kind == PidKind.pipe && t.length >= 12).toList();
  final used = <Offset>[];
  for (final a in pipes) {
    final port = Offset(a.x2, a.y2), axis = Offset(a.x2 - a.x1, a.y2 - a.y1) / a.length;
    for (final b in pipes) {
      if (identical(a, b) || a.ink != b.ink) continue;
      final second = Offset(b.x1, b.y1), gap = second - port, len = gap.distance;
      if (len < 16 || len > 94 || gap.dx * axis.dx + gap.dy * axis.dy < len * .98) continue;
      final dir = Offset(b.x2 - b.x1, b.y2 - b.y1) / b.length;
      if (axis.dx * dir.dx + axis.dy * dir.dy < .97) continue;
      final center = (port + second) * .5, r = len * .5;
      if (used.any((p) => (p - center).distance < r)) continue;
      final nearbyTags = tags.where((n) => (n.box.center - center).distance < r + 52).toList();
      final nearbyNames = names.where((n) => (n.box.center - center).distance < r + 46).toList();
      if (nearbyTags.length > 1 ||
          nearbyNames.length > 1 ||
          nearbyTags.isEmpty && nearbyNames.isEmpty) {
        continue;
      }
      bool ink(Offset pos) {
        final x = pos.dx.round(), y = pos.dy.round();
        return dark(x, y, 155) ||
            dark(x - 1, y, 155) ||
            dark(x + 1, y, 155) ||
            dark(x, y - 1, 155) ||
            dark(x, y + 1, 155);
      }

      bool symbolAt(double radius) {
        int circle = 0;
        for (var j = 0; j < 20; j++) {
          final angle = 2 * math.pi * j / 20, unit = Offset(math.cos(angle), math.sin(angle));
          if ([-1.5, 0.0, 1.5].any((d) => ink(center + unit * (radius + d)))) circle++;
        }
        if (circle < 17) return false;
        if (nearbyNames.isNotEmpty) return true;
        // A tagged instrument bubble can also be circular. Check two
        // sloping strokes of the pump sign, independent of its orientation.
        for (final tip in [
          const Offset(0, -1),
          const Offset(0, 1),
          const Offset(1, 0),
          const Offset(-1, 0)
        ]) {
          final side = Offset(-tip.dy, tip.dx);
          final peak = center + tip * (radius * .94);
          for (final back in [.42, .02]) {
            var hits = 0;
            for (final sign in [-1, 1]) {
              final foot =
                  center - tip * (radius * back) + side * (radius * (back > .1 ? .82 : .98) * sign);
              for (final f in [.30, .55, .80]) {
                if (ink(Offset.lerp(peak, foot, f)!)) hits++;
              }
            }
            if (hits == 6) return true;
          }
        }
        return false;
      }

      // Nozzles are sometimes included in the port-to-port gap while the
      // machine body occupies just the middle half.
      final radius =
          [r, r * .85, r * .7, r * .58, r * .50].where((q) => q >= 7).where(symbolAt).firstOrNull;
      if (radius == null) continue;
      // The reciprocating symbol has a piston bar perpendicular to a short
      // rod inside the circle. A diametral process line alone is insufficient.
      final cross = Offset(-axis.dy, axis.dx);
      final piston = radius >= 10 &&
          nearbyNames.isEmpty &&
          nearbyTags.length == 1 &&
          [-1.0, 1.0].any((sign) {
            final along = axis * sign;
            if (ink(center - along * (radius * .68)) || ink(center + along * (radius * .62))) {
              return false;
            }
            final rod = [-.24, -.10, .04, .16].every((f) => ink(center + along * (radius * f)));
            return rod &&
                [.24, .32, .40].any((at) => [-.22, .22]
                    .every((h) => ink(center + along * (radius * at) + cross * (radius * h))));
          });
      var evidence = Rect.fromCircle(center: center, radius: radius + 2);
      for (final n in [...nearbyTags, ...nearbyNames]) {
        evidence = evidence.expandToInclude(n.box);
      }
      final tag = nearbyTags.firstOrNull?.text.toUpperCase().trim() ?? '';
      final pipeIds = [a.info.route, b.info.route];
      used.add(center);
      result.removeWhere((t) =>
          (t.info.kind == PidKind.valve || t.info.kind == PidKind.pipe && t.ink != a.ink) &&
          t.info.tag.isEmpty &&
          t.info.source == PidSource.candidate &&
          (Offset(t.x1, t.y1) - port).distance < 3 &&
          (Offset(t.x2, t.y2) - second).distance < 3);
      result.add(PipeTrace(
          port.dx,
          port.dy,
          second.dx,
          second.dy,
          TraceInk.symbol,
          PidInfo(
              kind: piston ? PidKind.reciprocatingPump : PidKind.pump,
              tag: tag,
              original: nearbyNames.firstOrNull?.text ?? '',
              from: pipeIds.first,
              to: pipeIds.last,
              evidence: evidence)));
    }
  }
  return result;
}

final _valveCode = RegExp(
    r'^(?:XV|HV|FV|LV|TV|PV|FCV|LCV|PCV|TCV|SDV|MOV)[- ]?[\dIOl]{1,5}[A-Z]?$',
    caseSensitive: false);
final _dottedPosition = RegExp(r'^\d{2}[. ]\d{2}[. ]\d{2}$');

/// A dotted position can belong to any device. Only use it alongside the
/// valve body, running parallel to its axis. A caption above an instrument
/// or under a pump must not be borrowed merely because it is nearby.
bool _besideValve(PidNote note, PipeTrace valve) {
  if (valve.length < 2) return false;
  final box = note.box;
  final vertical = box.height > box.width;
  final long = box.longestSide, short = box.shortestSide;
  if (short <= 0 || long < 2.2 * short) return false;
  final axis = Offset(valve.x2-valve.x1, valve.y2-valve.y1)/valve.length;
  if ((vertical ? axis.dy : axis.dx).abs() < .90) return false;
  final centre = Offset((valve.x1+valve.x2)/2, (valve.y1+valve.y2)/2);
  final v = box.center-centre;
  final along = (axis.dx*v.dx + axis.dy*v.dy).abs();
  final side = (axis.dx*v.dy - axis.dy*v.dx).abs();
  return along <= math.min(long*.48, valve.length*.53+2) &&
      side >= short*.5 && side <= math.min(22.0, math.max(7.0, short*1.6+valve.length*.29));
}

List<PipeTrace> withValveTags(List<PipeTrace> parts, List<PidNote> notes) {
  final rows = <int, Map<String,PidNote>>{};
  final reserved = <String>{
    for (final p in parts.where((p)=>p.info.kind != PidKind.valve))
      ..._printedTag.allMatches(p.info.tag).map((m)=>componentTag(m[0]!)!),
  };
  for (final note in notes) {
    final raw = note.text.trim();
    final dotted = _dottedPosition.hasMatch(raw);
    // V can also identify a vessel. Only associate it with an already
    // detected large valve when the tag is centred beside the body.
    // OCR can lose a thin hyphen. Keep the actual reading, including
    // punctuation, and never infer a tag from an isolated V.
    final shortV = RegExp(r'^V-?\d{1,5}$', caseSensitive: false).hasMatch(raw);
    if (!shortV && !dotted && !_valveCode.hasMatch(raw)) continue;
    final key = dotted ? componentTag(raw)! : raw.toUpperCase();
    if (reserved.contains(key)) continue;
    final nearby = <int>[];
    for (var i = 0; i < parts.length; i++) {
      final t = parts[i];
      if (t.info.kind != PidKind.valve) continue;
      final center = Offset((t.x1+t.x2)/2,(t.y1+t.y2)/2);
      if (shortV) {
        final horizontal = (t.x2 - t.x1).abs() > (t.y2 - t.y1).abs();
        final delta = note.box.center - center;
        final along = (horizontal ? delta.dx : delta.dy).abs();
        final side = (horizontal ? delta.dy : delta.dx).abs();
        if (t.ink == TraceInk.symbol && t.length >= 40 &&
            horizontal == (note.box.width > note.box.height) &&
            along < t.length * .25 && side <= t.length * 1.35 &&
            side > note.box.shortestSide * .5) {
          nearby.add(i);
        }
        continue;
      }
      if (dotted ? _besideValve(note,t) :
          (center-note.box.center).distance <= math.max(38.0,t.length*.65+27)) {
        nearby.add(i);
      }
    }
    if (nearby.length == 1) {
      (rows[nearby.single] ??= {})[key] = note;
    }
  }
  return parts.indexed.map((entry) {
    final (index,t) = entry;
    final matches = rows[index];
    if (matches == null || matches.length != 1 ||
        t.info.tag.isNotEmpty || t.info.source != PidSource.candidate) {
      return t;
    }
    final n = matches.values.single, raw = n.text.trim();
    final complete = _dottedPosition.hasMatch(raw) && n.usableValvePosition ||
        RegExp(r'^[A-Za-z]+[- ]?\d+[A-Za-z]?$').hasMatch(raw);
    final area = t.info.evidence?.expandToInclude(n.box) ?? n.box;
    return t.withInfo(PidInfo.read({
      ...t.info.toJson(),
      if (complete) 'tag': matches.keys.single,
      if (t.info.original.isEmpty) 'original': raw,
      'box': [area.left, area.top, area.right, area.bottom]
    }));
  }).toList();
}

List<PipeTrace> withCatalogNumbers(List<PipeTrace> parts, List<PidNote> notes) {
  final options = <int, Set<String>>{};
  for (final note in notes) {
    final tokens = note.text.toUpperCase().split(RegExp(r'[^A-Z0-9]+'));
    final codes = tokens
        .where((token) => Sva15.find(token) != null || VfyLg.find(token) != null || EvrbVersion.find(token) != null)
        .toSet();
    if (codes.length != 1) continue;
    final code = codes.single;
    final eligible = <int>[];
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i], info = part.info;
      if (EvrbVersion.find(code) != null ? info.kind != PidKind.evrb : info.kind != PidKind.valve) {
        continue;
      }
      if (info.evidence?.inflate(5).contains(note.box.center) == true ||
          pointDistance(note.box.center, part) < 25) {
        eligible.add(i);
      }
    }
    if (eligible.length == 1) (options[eligible.single] ??= {}).add(code);
  }
  return [
    for (var i = 0; i < parts.length; i++)
      if (options[i]?.length == 1 && parts[i].info.article.isEmpty)
        parts[i].withInfo(PidInfo.read({...parts[i].info.toJson(), 'article': options[i]!.single}))
      else
        parts[i]
  ];
}

List<PipeTrace> linkPipeRoutes(List<PipeTrace> raw, List<PidNote> notes, {img.Image? raster}) {
  final junctions=raster==null?null:_RasterJunctions(raster);
  final locatedPorts=<PipeTrace,Set<int>>{};
  final result = [...raw];
  final pipes = [
    for (var i = 0; i < raw.length; i++)
      if (raw[i].info.kind == PidKind.pipe) i
  ];
  final links = {for (final i in pipes) i: <int>{}};
  List<Offset> ends(PipeTrace t) => [Offset(t.x1, t.y1), Offset(t.x2, t.y2)];
  for (final i in pipes) {
    for (final end in ends(raw[i])) {
      final matches = pipes
          .where((j) =>
              i != j &&
              (raw[i].ink == raw[j].ink || (junctions!=null &&
                  (raw[i].ink==TraceInk.monochrome || raw[j].ink==TraceInk.monochrome))) &&
              ends(raw[j]).any((p) => (p - end).distance <= 12 &&
                  (junctions==null || junctions.joins(raw[i],end,raw[j],p))))
          .toList();
      if (matches.length == 1) {
        links[i]!.add(matches.single);
      }
    }
  }
  // Two line ends on opposite sides of the same inline symbol form one route.
  for (final valve
      in raw.where((t) => t.info.kind == PidKind.valve && t.info.valveType != ValveType.angle)) {
    final axis = Offset(valve.x2 - valve.x1, valve.y2 - valve.y1) / valve.length;
    final ports = ends(valve);
    final neighbours = <int>[];
    for (var side = 0; side < 2; side++) {
      final candidates = pipes.where((i) {
        final pipe = raw[i], v = Offset(pipe.x2 - pipe.x1, pipe.y2 - pipe.y1) / pipe.length;
        final delta = Offset((pipe.x1 + pipe.x2) / 2, (pipe.y1 + pipe.y2) / 2) - ports[side];
        return (pipe.ink == valve.ink || valve.ink==TraceInk.symbol) &&
            (v.dx * axis.dx + v.dy * axis.dy).abs() > .95 &&
            (delta.dx * axis.dx + delta.dy * axis.dy) * (side == 0 ? -1 : 1) > 0 &&
            ends(pipe).any((p) => (p - ports[side]).distance <= (valve.ink==TraceInk.symbol?4:8));
      }).toList();
      if (candidates.length == 1) neighbours.add(candidates.single);
    }
    if(valve.ink==TraceInk.symbol) locatedPorts[valve]=neighbours.toSet();
    if (neighbours.length == 2 && neighbours.first != neighbours.last &&
        (raw[neighbours.first].ink==raw[neighbours.last].ink ||
         raw[neighbours.first].ink==TraceInk.monochrome || raw[neighbours.last].ink==TraceInk.monochrome)) {
      links[neighbours.first]!.add(neighbours.last);
      links[neighbours.last]!.add(neighbours.first);
    }
  }
  final visited = <int>{};
  for (final seed in pipes) {
    if (visited.contains(seed)) continue;
    final cluster = <int>[], pending = [seed];
    while (pending.isNotEmpty) {
      final i = pending.removeLast();
      if (!visited.add(i)) continue;
      cluster.add(i);
      pending.addAll(links[i]!.where((j) => links[j]!.contains(i)));
    }
    if (cluster.any((i) => raw[i].info.routeConflict)) continue;
    final routes = cluster.map((i) => raw[i].info.route).where((s) => s.isNotEmpty).toSet();
    if (routes.length > 1) continue;
    final route = routes.firstOrNull ?? 'L-${seed + 1}';
    final localRoute = routes.isEmpty || cluster.any((i)=>raw[i].info.route==route && raw[i].info.localRoute);
    final attached = <int>[];
    for (var j = 0; j < raw.length; j++) {
      final t = raw[j];
      if (t.info.kind != PidKind.nozzle && t.info.kind != PidKind.valve) continue;
      if (locatedPorts[t] case final sides?) {
        if(sides.isNotEmpty && sides.every(cluster.contains)) attached.add(j);
        continue;
      }
      final c = Offset((t.x1 + t.x2) / 2, (t.y1 + t.y2) / 2);
      final threshold = t.info.kind == PidKind.nozzle || t.info.valveType == ValveType.angle
          ? 32.0
          : math.max(18.0, t.length * .5 + 4);
      final nearby = pipes.where((i) => pointDistance(c, raw[i]) < threshold);
      if (nearby.isNotEmpty && nearby.every(cluster.contains)) attached.add(j);
    }
    final endpoints = {
      for (final i in cluster) ...[raw[i].info.from, raw[i].info.to].where((s) => s.isNotEmpty),
      for (final i in attached)
        if (raw[i].info.kind == PidKind.nozzle && raw[i].info.tag.isNotEmpty)
          raw[i].info.to.isEmpty ? raw[i].info.tag : '${raw[i].info.to} / ${raw[i].info.tag}',
    }.toList();
    final diameters = {
      for (final i in cluster)
        if (raw[i].info.dn.isNotEmpty) raw[i].info.dn
    };
    for (final i in [...cluster, ...attached]) {
      final m = raw[i].info.toJson();
      m['route'] = route;
      if(localRoute)m['localRoute']=true;
      if (raw[i].info.kind != PidKind.nozzle) {
        if (endpoints.length <= 2 && endpoints.isNotEmpty && m['to'] == '') {
          m['to'] = endpoints.last;
        }
        if (endpoints.length == 2 && m['from'] == '') {
          m['from'] = endpoints.firstWhere((e) => e != m['to'], orElse: () => '');
        }
        if (diameters.length == 1 &&
            !locatedPorts.containsKey(raw[i]) &&
            m['dn'] == '' &&
            m['dnOrigin'] != 'conflict' &&
            !cluster.any((i) => raw[i].info.dnOrigin == 'conflict')) {
          m['dn'] = diameters.single;
          m['dnOrigin'] = 'route';
        }
      }
      if (raw[i].info.kind == PidKind.pipe || raw[i].info.kind == PidKind.valve) {
        final candidates = notes
            .where((n) =>
                translatePid(n.text, true) != null && pointDistance(n.box.center, raw[i]) < 22)
            .toList();
        if (candidates.length == 1 && (m['original'] ?? '') == '') {
          final label = candidates.single;
          final type = switch (translatePid(label.text, true)) {
            'Zawór kulowy' => ValveType.ball,
            'Zawór zwrotny' => ValveType.check,
            'Zawór membranowy' => ValveType.diaphragm,
            _ => null,
          };
          if (type == null) {
            m['original'] = label.text;
          } else if (raw[i].info.kind == PidKind.valve &&
              [ValveType.unknown, type].contains(raw[i].info.valveType) &&
              raw
                      .where((p) =>
                          p.info.kind == PidKind.valve && pointDistance(label.box.center, p) < 22)
                      .length ==
                  1) {
            m['original'] = label.text;
            m['valveType'] = type.name;
          }
        }
      }
      result[i] = raw[i].withInfo(PidInfo.read(m));
    }
  }
  return result;
}

// Retain tag positions even when the raster does not prove a pipe connection.
// A point is a review target and must not create a physical connection or a vendor match.
List<PipeTrace> withDrawingMarks(List<PipeTrace> existing, List<PidNote> notes) {
  final out = [...existing];
  final pattern = RegExp(
      r'^(?:[A-Z]{1,4}[- ]?[0-9]{1,5}(?:[A-Z])?|[0-9]{2}\.[0-9]{2}\.[0-9]{2}|[PTFL][ITCRA]{1,3}(?:[- ]?[0-9]{1,5})?)$');
  for (final note in notes) {
    final code = note.text.trim().toUpperCase();
    if (!pattern.hasMatch(code) ||
        RegExp(r'^(DN|PN|SCH|OD|ISO|EN|DIN|ANSI)\s*[-0-9]').hasMatch(code) ||
        note.box.isEmpty) {
      continue;
    }
    final center = note.box.center;
    bool represented(PipeTrace line) {
      final info = line.info, evidence = info.evidence;
      if (info.kind == PidKind.evrb && evidence != null && evidence.contains(center)) return true;
      final same = [
        info.tag.toUpperCase(),
        info.route.toUpperCase(),
        ...info.tag.toUpperCase().split(' ')
      ].contains(code);
      if (!same) return false;
      return evidence?.inflate(4).contains(center) == true ||
          pointDistance(center, line) < math.max(36.0, note.box.width);
    }

    if (out.any(represented)) continue;
    out.add(PipeTrace(
        center.dx - 3,
        center.dy,
        center.dx + 3,
        center.dy,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.drawingMark,
            tag: code,
            evidence: note.box,
            original: note.text,
            controlMark: RegExp(r'^[PTFL][ITCRA]{1,3}').hasMatch(code))));
  }
  return out;
}
