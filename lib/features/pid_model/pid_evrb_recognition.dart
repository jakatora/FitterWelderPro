part of 'pid_project.dart';

// Pixel landmarks of the five owner-confirmed symbols, relative to the solenoid.
// Both ink and paper must match in each symbol; numbers and text are excluded.
const _evrbMarks = [
  (
    // check
    [
      (-127, 10),
      (-152, 23),
      (-103, 1),
      (-110, 23),
      (-149, 3),
      (-135, -3),
      (-139, 17),
      (-122, -3),
      (-114, 6),
      (-120, 18),
      (-139, 7),
      (-111, -2),
      (-130, 18)
    ],
    [(-125, 7), (-152, -3), (-103, 23), (-147, 23), (-103, -3), (-130, 23), (-141, 9), (-110, 10)],
  ),
  (
    // sight glass
    [
      (-60, 21),
      (-87, 3),
      (-44, 2),
      (-82, 24),
      (-67, 2),
      (-45, 23),
      (-56, 3),
      (-71, 22),
      (-44, 13),
      (-77, 2),
      (-53, 24),
      (-50, 2),
      (-72, 5)
    ],
    [(-65, 13), (-86, 22), (-45, 4), (-82, 4), (-49, 22), (-75, 21), (-53, 12), (-68, 4)],
  ),
  (
    // solenoid
    [
      (0, 0),
      (-22, 24),
      (21, 24),
      (5, -25),
      (-21, 3),
      (22, 3),
      (-3, 18),
      (-5, -14),
      (10, 8),
      (-10, 8),
      (6, -10),
      (11, 19),
      (-22, 13)
    ],
    [(2, 0), (-23, -25), (23, -25), (-20, 24), (23, 24), (-23, 0), (0, -23), (23, -3)],
  ),
  (
    // strainer
    [
      (65, 13),
      (87, 2),
      (43, 24),
      (45, 2),
      (85, 24),
      (73, 2),
      (57, 24),
      (58, 2),
      (72, 24),
      (87, 15),
      (43, 15),
      (58, 10),
      (72, 16)
    ],
    [(66, 12), (44, 22), (85, 5), (50, 4), (79, 22), (57, 22), (74, 4), (68, 22)],
  ),
  (
    // regulator
    [
      (130, 13),
      (107, 22),
      (152, 3),
      (150, 24),
      (110, 3),
      (136, -3),
      (129, 29),
      (122, -3),
      (119, 19),
      (141, 8),
      (120, 8),
      (140, 19),
      (152, 14)
    ],
    [(127, 19), (152, -3), (107, -3), (152, 29), (107, 29), (131, -1), (144, 13), (111, 13)],
  ),
];

List<PipeTrace> withEvrbAssemblies(PidDrawing d, img.Image raster,{List<PidNote> notes=const []}) {
  final parts = [...d.traces];
  final w = raster.width, h = raster.height;
  final ink = Uint8List(w * h), seen = Uint8List(w * h), stack = Uint32List(w * h);
  for (final p in raster) {
    if (p.r + p.g + p.b < 345) ink[p.y * w + p.x] = 1;
  }
  bool black(int x, int y) => x >= 0 && y >= 0 && x < w && y < h && ink[y * w + x] == 1;
  for (var first = 0; first < ink.length; first++) {
    if (ink[first] == 0 || seen[first] != 0) continue;
    var used = 1, count = 0, left = w, right = 0, top = h, bottom = 0;
    stack[0] = first;
    seen[first] = 1;
    while (used > 0) {
      final pos = stack[--used], x = pos % w, y = pos ~/ w;
      count++;
      left = math.min(x, left);
      right = math.max(x, right);
      top = math.min(y, top);
      bottom = math.max(y, bottom);
      for (int yy = math.max(0, y - 1); yy <= math.min(h - 1, y + 1); yy++) {
        for (int xx = math.max(0, x - 1); xx <= math.min(w - 1, x + 1); xx++) {
          final next = yy * w + xx;
          if (ink[next] == 0 || seen[next] != 0) continue;
          seen[next] = 1;
          stack[used++] = next;
        }
      }
    }
    final width = right - left + 1, height = bottom - top + 1;
    if (width < 13 ||
        height < 13 ||
        width > 100 ||
        height > 100 ||
        width / height < .77 ||
        width / height > 1.21 ||
        count / width / height > .65) {
      continue;
    }
    final centre = Offset((left + right) / 2, (top + bottom) / 2);
    bool matched = false;
    for (final rotate in [false, true]) {
      for (final along in [1, -1]) {
        for (final across in [1, -1]) {
          if (matched) continue;
          for (final factor in [1.0, .97, 1.03]) {
            final sx = (rotate ? height : width) / 48 * factor, sy = (rotate ? width : height) / 50;
            Offset project(int u, int v) =>
                centre +
                (rotate
                    ? Offset(v * across * sy, u * along * sx)
                    : Offset(u * along * sx, v * across * sy));
            final start = project(-177, 13), end = project(176, 13);
            if (!(Offset.zero & Size(w.toDouble(), h.toDouble())).contains(start) ||
                !(Offset.zero & Size(w.toDouble(), h.toDouble())).contains(end)) {
              continue;
            }
            bool darkAt((int, int) p, bool tolerate) {
              final pos = project(p.$1, p.$2), x = pos.dx.round(), y = pos.dy.round();
              if (black(x, y)) return true;
              final radius = math.max(1, (1.45 * sx).round());
              return tolerate &&
                  (black(x + radius, y) ||
                      black(x - radius, y) ||
                      black(x, y + radius) ||
                      black(x, y - radius));
            }

            // Require five separate matches, including clear paper inside each symbol.
            if (!_evrbMarks.every((mark) =>
                mark.$1.where((p) => darkAt(p, true)).length >= 10 &&
                mark.$2.where((p) => !darkAt(p, false)).length >= 6)) {
              continue;
            }
            // One enclosure around the whole train distinguishes a packaged unit
            // from the same sequence of independent fittings on a line.
            bool border(int u, int v) {
              final at = project(u, v);
              for (var y = at.dy.round() - 2; y <= at.dy.round() + 2; y++) {
                for (var x = at.dx.round() - 2; x <= at.dx.round() + 2; x++) {
                  if (x < 0 || y < 0 || x >= w || y >= h) continue;
                  final pixel = raster.getPixel(x, y);
                  if (pixel.r + pixel.g + pixel.b < 445) return true;
                }
              }
              return false;
            }

            final framed = [
              for (var u = 166; u <= 182; u++)
                if ([-44, -35, -24, -13, 24, 29].where((v) => border(u, v)).length >= 5) u
            ];
            if (framed.isEmpty) continue;
            final box = Rect.fromPoints(project(-183, -74), project(182, 74));
            final inner = Rect.fromPoints(project(-160, -30), project(158, 32)).inflate(2);
            if (!parts.any((t) =>
                (t.info.kind == PidKind.evrb ||
                    t.info.source != PidSource.candidate ||
                    t.ink == TraceInk.manual) &&
                inner.contains(Offset((t.x1 + t.x2) / 2, (t.y1 + t.y2) / 2)))) {
              // The two connection planes enclose all five symbols. Short
              // strokes between the cartridges belong to this single block.
              final enclosure=Rect.fromPoints(project(-177,-35),project(176,44)).inflate(1);
              parts.removeWhere((t) =>
                  t.info.source==PidSource.candidate && t.ink!=TraceInk.manual &&
                  (t.info.kind == PidKind.valve || t.info.kind == PidKind.pipe) &&
                  enclosure.contains(Offset(t.x1, t.y1)) &&
                  enclosure.contains(Offset(t.x2, t.y2)));
              parts.add(PipeTrace(start.dx, start.dy, end.dx, end.dy, TraceInk.symbol,
                  PidInfo(kind: PidKind.evrb, evidence: box,evrbTags:readEvrbSymbolTags(start,end,box,notes))));
            }
            matched = true;
            break;
          }
        }
      }
    }
  }
  return parts;
}


List<EvrbTag> readEvrbSymbolTags(Offset start,Offset end,Rect frame,List<PidNote> notes) {
  final delta=end-start,length=delta.distance;
  if(length<8)return [];
  final axis=delta/length,normal=Offset(-axis.dy,axis.dx);
  final occupied=<String,Set<EvrbSlot>>{};
  for(final note in notes){
    if(!note.usableValvePosition)continue;
    final tag=componentTag(note.text);
    if(tag==null || !RegExp(r'^\d{2}\.\d{2}\.\d{2}$').hasMatch(note.text.trim()) || !frame.inflate(length*.065).contains(note.box.center))continue;
    final d=note.box.center-start;
    final u=(d.dx*axis.dx+d.dy*axis.dy)/length, v=(d.dx*normal.dx+d.dy*normal.dy).abs()/length;
    if(v<.025 || v>.29)continue;
    final near=EvrbSlot.values.where((s)=>(s.fraction-u).abs()<.083).toList();
    if(near.length==1)(occupied[tag]??={}).add(near.single);
  }
  return [for(final e in occupied.entries)if(e.value.length==1)EvrbTag(e.value.single,e.key)]
      ..sort((a,b)=>a.slot.index==b.slot.index?a.tag.compareTo(b.tag):a.slot.index.compareTo(b.slot.index));
}
