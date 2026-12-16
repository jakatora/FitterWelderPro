part of 'pid_project.dart';

typedef _Rule = ({int from, int to, int cross});

/// A table has repeated ruled cells. Demand three continuous columns crossed by
/// three continuous rows. A sheet frame, parallel headers or one pipe crossing
/// cannot establish a table. Coordinates are in the oriented preview.
class _RasterTables {
  _RasterTables._(this.w, this.h, this.mask);
  final int w, h;
  final Uint8List mask;
  bool at(double x, double y) {
    final i = x.round(), j = y.round();
    return i >= 0 && i < w && j >= 0 && j < h && mask[j * w + i] != 0;
  }

  static _RasterTables find(img.Image image, List<PidNote> observations) {
    final w = image.width,
        h = image.height,
        gray = Uint8List(w * h),
        neutral = Uint8List(w * h);
    final mask = Uint8List(w * h);
    for (final p in image) {
      final i = p.y * w + p.x;
      gray[i] = ((p.r * 30 + p.g * 59 + p.b * 11) / 100).round();
      final spread =
          math.max(p.r, math.max(p.g, p.b)) - math.min(p.r, math.min(p.g, p.b));
      if (p.a >= 180 && spread < 36) neutral[i] = 1;
    }
    final viewport = _cadViewport(gray, w, h, observations);
    if (viewport != null) {
      for (var y = 0; y < h; y++) {
        final offset = y * w;
        if (y < viewport.top || y >= viewport.bottom) {
          mask.fillRange(offset, offset + w, 1);
        } else {
          mask.fillRange(offset, offset + viewport.left.toInt(), 1);
          mask.fillRange(offset + viewport.right.toInt(), offset + w, 1);
        }
      }
    }
    List<_Rule> read(bool horizontal) {
      final along = horizontal ? w : h,
          across = horizontal ? h : w,
          step = horizontal ? w : 1;
      final rows = <_Rule>[];
      for (var cross = 3; cross < across - 3; cross++) {
        var start = -1, last = -1, hits = 0;
        for (var i = 0; i <= along + 2; i++) {
          if (i < along) {
            final k = horizontal ? cross * w + i : i * w + cross;
            final l = gray[k - 3 * step] - gray[k],
                r = gray[k + 3 * step] - gray[k];
            if (neutral[k] == 1 &&
                ((l >= 13 && r >= 13) || (l <= -20 && r <= -20))) {
              if (start < 0) start = i;
              last = i;
              hits++;
              continue;
            }
          }
          if (start >= 0 && i - last >= 3) {
            if (last - start >= 18 && hits >= (last - start) * .80) {
              rows.add((from: start, to: last, cross: cross));
            }
            start = -1;
            hits = 0;
          }
        }
      }
      return rows;
    }

    final horizontal = read(true), vertical = read(false);
    if (horizontal.length < 3 ||
        vertical.length < 3 ||
        horizontal.length > 5500 ||
        vertical.length > 5500) {
      return _RasterTables._(w, h, mask);
    }
    final stride = w + 1, diff = Int32List(stride * (h + 1));
    void cover(int left, int top, int right, int bottom) {
      left = left.clamp(0, w - 1);
      right = right.clamp(left, w - 1);
      top = top.clamp(0, h - 1);
      bottom = bottom.clamp(top, h - 1);
      diff[top * stride + left]++;
      diff[top * stride + right + 1]--;
      diff[(bottom + 1) * stride + left]--;
      diff[(bottom + 1) * stride + right + 1]++;
    }

    final edgeTables = <(int,int,int),int>{};
    for (var i = 0; i < horizontal.length; i++) {
      final row = horizontal[i];
      if (row.to - row.from < 32) continue;
      final columns = vertical
          .where((c) =>
              c.cross >= row.from - 2 &&
              c.cross <= row.to + 2 &&
              c.from <= row.cross + 2 &&
              c.to >= row.cross + 8)
          .toList();
      if (columns.length < 3) continue;
      for (var j = i + 1; j < horizontal.length; j++) {
        final end = horizontal[j], dy = end.cross - row.cross;
        if (dy > 76) break;
        if (dy < 10) continue;
        int left = -1, right = -1, count = 0;
        for (final c in columns) {
          if (c.to < end.cross - 2 ||
              c.cross < end.from - 2 ||
              c.cross > end.to + 2 ||
              (right >= 0 && c.cross - right <= 3)) {
            continue;
          }
          if (left < 0) left = c.cross;
          right = c.cross;
          count++;
        }
        if (count < 3 || right - left < 32) continue;
        bool middle = false;
        for (var k = i + 1; k < j; k++) {
          final m = horizontal[k];
          if (m.cross - row.cross >= 4 &&
              end.cross - m.cross >= 4 &&
              m.from <= left + 3 &&
              m.to >= right - 3) {
            middle = true;
            break;
          }
        }
        if (middle) {
          cover(left - 3, row.cross - 3, right + 3, end.cross + 3);
          if ((row.cross > h * .56 || row.cross < h * .20) &&
              right-left < w*.58 && (left < w*.12 || right > w*.87)) {
            edgeTables[(left,right,row.cross)] = end.cross;
          }
        }
      }
    }
    // Title blocks often have a large blank description cell between the
    // revision grid and the document number. Follow both continuous side
    // walls to another ruled edge of the same block before masking that cell.
    for (final entry in edgeTables.entries) {
      final (left,right,top) = entry.key;
      final bottom = entry.value;
      (int,int) wall(int x) {
        int lo=top, hi=bottom;
        final pieces=vertical.where((v)=>(v.cross-x).abs()<=2).toList()
            ..sort((a,b)=>a.from.compareTo(b.from));
        for(final v in pieces.reversed) {
          if(v.to>=lo-3 && v.from<=hi+3) lo=math.min(lo,v.from);
        }
        for(final v in pieces) {
          if(v.from<=hi+3 && v.to>=lo-3) hi=math.max(hi,v.to);
        }
        return (lo,hi);
      }
      final a=wall(left), b=wall(right);
      final minY=math.max(math.max(a.$1,b.$1)-2, top-(h*.25).round());
      final maxY=math.min(math.min(a.$2,b.$2)+2, bottom+(h*.25).round());
      int start=top, end=bottom;
      for(final line in horizontal) {
        if(line.cross<minY || line.cross>maxY || line.from>left+3 || line.to<right-3) continue;
        start=math.min(start,line.cross);
        end=math.max(end,line.cross);
      }
      cover(left-3,start-3,right+3,end+3);
    }
    for (var y = 0; y < h; y++) {
      var run = 0;
      for (var x = 0; x < w; x++) {
        final i = y * stride + x;
        run += diff[i];
        diff[i] = run + (y == 0 ? 0 : diff[i - stride]);
        if (diff[i] > 0) mask[y * w + x] = 1;
      }
    }
    return _RasterTables._(w, h, mask);
  }

  // A screenshot of a CAD program can include tool icons, menus and the model
  // tree. Exclude chrome only when both the editor labels and a single dominant
  // rectangular dark canvas are present. A photograph on a desk has no toolbar.
  static Rect? _cadViewport(Uint8List gray, int w, int h, List<PidNote> notes) {
    final vendor = RegExp(
        r'\b(?:AUTOCAD|AVEVA|PLANT\s*3D|BRICSCAD|DRAFTSIGHT)\b',
        caseSensitive: false);
    final tool = RegExp(
        r'\b(?:FILE|DRAW|HOME|PROPERTIES|WINDOW|INSERT|EXPLORER|FORMAT|UTILITIES|RIBBON|PARAMETRIC|LAYERS?)\b',
        caseSensitive: false);
    if (!notes.any((n) => vendor.hasMatch(n.text)) ||
        notes.where((n) => tool.hasMatch(n.text)).length < 2) {
      return null;
    }
    const tile = 8;
    final cols = w ~/ tile, rows = h ~/ tile;
    if (cols < 8 || rows < 8) return null;
    final cells = Uint8List(cols * rows);
    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < cols; x++) {
        var ink = 0;
        for (var dy = 0; dy < tile; dy += 2) {
          for (var dx = 0; dx < tile; dx += 2) {
            if (gray[(y * tile + dy) * w + x * tile + dx] < 76) ink++;
          }
        }
        if (ink >= 12) cells[y * cols + x] = 1;
      }
    }
    final regions = <Rect>[];
    for (var i = 0; i < cells.length; i++) {
      if (cells[i] != 1) continue;
      cells[i] = 2;
      final queue = <int>[i];
      int left = cols, top = rows, right = 0, bottom = 0;
      for (var pos = 0; pos < queue.length; pos++) {
        final p = queue[pos], x = p % cols, y = p ~/ cols;
        left = math.min(left, x);
        right = math.max(right, x);
        top = math.min(top, y);
        bottom = math.max(bottom, y);
        void visit(int q) {
          if (cells[q] == 1) {
            cells[q] = 2;
            queue.add(q);
          }
        }

        if (x > 0) visit(p - 1);
        if (x + 1 < cols) visit(p + 1);
        if (y > 0) visit(p - cols);
        if (y + 1 < rows) visit(p + cols);
      }
      final width = right - left + 1, height = bottom - top + 1;
      if (queue.length > cols * rows * .20 &&
          width >= cols * .40 &&
          height >= rows * .35 &&
          queue.length > width * height * .86) {
        regions.add(Rect.fromLTRB(left * tile + 1, top * tile + 1,
            (right + 1) * tile - 1, (bottom + 1) * tile - 1));
      }
    }
    final canvas = regions.singleOrNull;
    if (canvas == null || canvas.width * canvas.height > .95 * w * h) {
      return null;
    }
    return notes
                .where((n) =>
                    !canvas.contains(n.box.center) && tool.hasMatch(n.text))
                .length >=
            2
        ? canvas
        : null;
  }

  List<PipeTrace> outside(PipeTrace line) {
    final len = line.length;
    if (len < 3) return [line];
    final dx = (line.x2 - line.x1) / len, dy = (line.y2 - line.y1) / len;
    final spans = <(double, double)>[];
    var start = 0.0, blocked = 0;
    final steps = (len / 2).ceil();
    for (var j = 0; j <= steps; j++) {
      final d = j / steps * len;
      if (at(line.x1 + dx * d, line.y1 + dy * d)) {
        if (j > 0 && start >= 0) spans.add((start, (j - 1) / steps * len));
        blocked++;
        start = -1;
      } else if (start < 0) {
        start = d;
      }
    }
    if (start >= 0) spans.add((start, len));
    if (blocked < 3) return [line];
    return [
      for (final (a, b) in spans)
        if (b - a >= 12)
          PipeTrace(line.x1 + dx * a, line.y1 + dy * a, line.x1 + dx * b,
              line.y1 + dy * b, line.ink, line.info)
    ];
  }
}

typedef _InkRun = ({Offset end,int length,int polarity,bool closed});

/// Follow a narrow continuous stroke out of a located valve port. The profile
/// is measured against both flanks so faint printed lines and CAD light-on-dark
/// lines can be used. The geometry alone supplies neither direction nor DN.
List<PipeTrace> _valvePortRuns(
    img.Image raster, List<PipeTrace> valves, _RasterTables table,{List<PidGraphicExchanger> exchangers=const []}) {
  if (valves.isEmpty && exchangers.isEmpty) return [];
  final w = raster.width, h = raster.height, luma = Uint8List(w * h);
  for (final px in raster) {
    luma[px.y * w + px.x] = ((px.r * 30 + px.g * 59 + px.b * 11) / 100).round();
  }
  int light(Offset p) => luma[p.dy.round() * w + p.dx.round()];
  bool inside(Offset p) =>
      p.dx >= 5 && p.dy >= 5 && p.dx < w - 5 && p.dy < h - 5;
  final found = <PipeTrace>[];
  final bodies = [...valves.map((v)=>v.info.evidence).nonNulls,for(final e in exchangers)e.frame];
  _InkRun? follow(Offset port, Offset forward, Rect? ownBody, {int expectedPolarity=0}) {
    final side = Offset(-forward.dy,forward.dx);
    final stops = bodies.where((r) {
      if (r==ownBody) return false;
      final delta=r.center-port, along=delta.dx*forward.dx+delta.dy*forward.dy;
      return along > 0 && (delta.dx*side.dx+delta.dy*side.dy).abs() <
          r.longestSide+along*.055+2;
    }).toList();
    _InkRun? best;
    double score=0;
    for (final slope in [0.0,-.025,.025,-.05,.05]) {
      final vector=forward+side*slope;
      var missed=0, hits=0, last=0, polarity=expectedPolarity;
      bool obstructed=false;
      for(var step=1;step<math.max(w,h);step++) {
        final p=port+vector*step.toDouble();
        if(!inside(p) || table.at(p.dx,p.dy) || stops.any((r)=>r.contains(p))) {
          obstructed=true;
          break;
        }
        int strongest=0;
        for(final shift in [0.0,-1.0,1.0]) {
          final sample=p+side*shift;
          final a=light(sample+side*3)-light(sample), b=light(sample-side*3)-light(sample);
          final delta=a*b>0 ? (a.abs()<b.abs()?a:b) : 0;
          if(delta.abs()>strongest.abs() && (polarity==0 || delta.sign==polarity)) strongest=delta;
        }
        if(strongest.abs()>=17) {
          hits++;last=step;missed=0;polarity=strongest.sign;
        } else if(++missed>2) {
          break;
        }
      }
      if(last<9 || hits<last*.84) continue;
      final quality=last*(1-slope.abs());
      if(quality>score) {
        score=quality;
        best=(end:port+vector*last.toDouble(),length:last,polarity:polarity,closed:obstructed);
      }
    }
    return best;
  }
  void add(Offset p, Offset q) {
    final ordered=p.dx<q.dx || p.dx==q.dx && p.dy<q.dy;
    final a=ordered?p:q, b=ordered?q:p;
    found.add(PipeTrace(a.dx,a.dy,b.dx,b.dy,TraceInk.monochrome));
  }
  final seeds=<({Offset port,Offset forward,Rect? body})>[
    for(final e in exchangers)for(final p in e.ports)(port:p.point,forward:p.outward,body:e.frame),
  ];
  for(final valve in valves) {
    final a=Offset(valve.x1,valve.y1),b=Offset(valve.x2,valve.y2),len=(b-a).distance;
    if(len<3 || !inside(a) || !inside(b) || table.at(a.dx,a.dy)) continue;
    final axis=(b-a)/len;
    seeds.addAll([(port:a,forward:-axis,body:valve.info.evidence),(port:b,forward:axis,body:valve.info.evidence)]);
  }
  for(final seed in seeds){
      final port=seed.port,forward=seed.forward;
      var start=port;
      var segment=follow(port,forward,seed.body);
      for(var bend=0;segment!=null && bend<=4;bend++) {
        final end=segment.end, dir=(end-start)/(end-start).distance;
        add(start,end);
        if(bend==4 || segment.closed || !inside(end+dir*5) ||
           bodies.any((r)=>r.inflate(4).contains(end))) {
          break;
        }
        final normal=Offset(-dir.dy,dir.dx);
        final options=<({Offset corner,_InkRun run})>[];
        for(final side in [normal,-normal]) {
          _InkRun? best;
          var corner=end;
          for(final delta in [0.0,1.0,-1.0,2.0]) {
            final at=end+dir*delta;
            final next=follow(at,side,null,expectedPolarity:segment.polarity);
            if(next!=null && next.length>=14 && (best==null || next.length>best.length)) {
              best=next;
              corner=at;
            }
          }
          if(best!=null) options.add((corner:corner,run:best));
        }
        // An elbow has exactly one continuing stroke. A crossing, T-junction
        // or gap provides no evidence for choosing one of the possible paths.
        if(options.length!=1) break;
        start=options.single.corner;
        segment=options.single.run;
      }
  }
  return found;
}

/// Do not draw the same stroke twice when the colour pass saw all or part of it.
List<PipeTrace> newPidPipeSpans(PipeTrace candidate, List<PipeTrace> existing,
    {img.Image? fadedRaster}) {
  final a = Offset(candidate.x1, candidate.y1),
      b = Offset(candidate.x2, candidate.y2);
  final v = b - a,
      len = v.distance,
      axis = v / len,
      side = Offset(-axis.dy, axis.dx);
  final covered = <(double, double)>[];
  double dot(Offset p, Offset q) => p.dx * q.dx + p.dy * q.dy;
  for (final line in existing) {
    final c = Offset(line.x1, line.y1), d = Offset(line.x2, line.y2);
    if (line.info.kind != PidKind.pipe ||
        line.length < 2 ||
        dot(d - c, axis).abs() / line.length < .985) {
      continue;
    }
    final t = dot(c - a, axis), u = dot(d - a, axis);
    final start = math.max(0.0, math.min(t, u)),
        end = math.min(len, math.max(t, u));
    if (start > end) continue;
    double separation(double along) =>
        dot(c + (d - c) * ((along - t) / (u - t)) - a, side).abs();
    final first = separation(start), last = separation(end);
    if (first > 3 || last > 3) {
      // Sloped fits can follow opposite edges of one wide stroke. Only
      // suppress them if the paper between them is inked as well.
      if (fadedRaster == null || line.ink == TraceInk.manual ||
          math.max(first, last) > 5 || end - start < 12) {
        continue;
      }
      bool sameBand(double along) {
        final near = a + axis * along;
        final far = c + (d - c) * ((along - t) / (u - t));
        final across = dot(far - near, side);
        final mid = (near + far) * .5;
        int? light(Offset p) {
          final x = p.dx.round(), y = p.dy.round();
          if (!fadedRaster.isBoundsSafe(x, y)) return null;
          return fadedRaster.getPixel(x, y).g.toInt();
        }
        final left = light(mid - side * 6), right = light(mid + side * 6);
        if (left == null || right == null) return false;
        final paper = math.min(left, right);
        final extent = (across.abs() / 2).floor();
        for (var i = -extent; i <= extent; i++) {
          if ((light(mid + side * i.toDouble()) ?? 255) > paper - 7) return false;
        }
        return true;
      }
      // At a port the printed arrowhead may darken both flanks of
      // one sample. Check a longer stretch before discarding the match.
      if (candidate.ink == TraceInk.monochrome && end - start >= 60) {
        final hits = [.12, .31, .50, .69, .88]
            .where((f) => sameBand(start + (end - start) * f));
        if (hits.length < 4) continue;
      } else if (![.2, .5, .8].every((f) => sameBand(start + (end - start) * f))) {
        continue;
      }
    }
    covered.add((start, end));
  }
  if (covered.isEmpty) return [candidate];
  covered.sort((a, b) => a.$1.compareTo(b.$1));
  final result = <PipeTrace>[];
  void add(double x, double y) {
    if (y - x < 7) return;
    final p = a + axis * x, q = a + axis * y;
    result.add(PipeTrace(p.dx, p.dy, q.dx, q.dy, candidate.ink));
  }

  var pos = 0.0;
  for (final span in covered) {
    add(pos, span.$1);
    pos = math.max(pos, span.$2);
  }
  add(pos, len);
  return result;
}
