part of 'pid_project.dart';

// The detector may fit the two halves on adjacent pixel rows. Compare
// the darkest part of the actual stroke on either side of the tip rather
// than treating its fitted row or colour class as a medium identifier.
bool _sameFadedShaft(img.Image page, Offset tip, Offset root,
    Offset axis, Offset side) {
  img.Pixel? darkest(Offset p) {
    img.Pixel? best;
    for (final shift in [-1.0, 0.0, 1.0]) {
      final at = p + side * shift;
      final x = at.dx.round(), y = at.dy.round();
      if (!page.isBoundsSafe(x, y)) return null;
      final sample = page.getPixel(x, y);
      if (sample.aNormalized < .7) return null;
      if (best == null || sample.g < best.g) best = sample;
    }
    return best;
  }

  // Stay outside the two JPEG blocks touched by the wings.
  for (final distance in [16.0, 19.0, 22.0]) {
    final a = darkest(tip - axis * distance);
    final b = darkest(root + axis * distance);
    if (a == null || b == null ||
        (a.g - b.g).abs() > 8 ||
        (a.r - a.g - (b.r - b.g)).abs() > 3 ||
        (a.g - a.b - (b.g - b.b)).abs() > 3 ||
        math.min(a.r - a.b, b.r - b.b) < 6) {
      return false;
    }
  }
  return true;
}

/// JPEG can lose a few levels of chroma under a black arrow. Reconstruct
/// only a single printed stroke, before applying labels or linking routes.
/// Never carry flow, metadata or user edits across a pair of line ends.
void _recoverPrintedShaft(img.Image page, _RasterTables tables,
    List<PipeTrace> lines, List<Rect> blocked, {int? firstFaded}) {
  final candidates = firstFaded == null ? lines : lines.sublist(firstFaded);
  bool raw(PipeTrace p) =>
      (p.ink == TraceInk.ochre || p.ink == TraceInk.red) &&
      identical(p.info, const PidInfo()) && p.length >= 24;

  final starts = <PipeTrace, PipeTrace>{};
  final ends = <PipeTrace>{};
  for (final a in candidates.where(raw)) {
    final vertical = (a.y2 - a.y1).abs() > (a.x2 - a.x1).abs();
    final tip = Offset(a.x2, a.y2);
    final axis = (tip - Offset(a.x1, a.y1)) / a.length;
    final side = Offset(-axis.dy, axis.dx);
    double dot(Offset u, Offset v) => u.dx * v.dx + u.dy * v.dy;
    for (final b in candidates) {
      if (a == b || (firstFaded == null && a.ink != b.ink) || !raw(b)) continue;
      final root = Offset(b.x1, b.y1);
      final gap = root - tip;
      final along = dot(gap, axis);
      if (along < 5 || along > 36 || dot(gap, side).abs() > 1.4) continue;
      final second = (Offset(b.x2, b.y2) - root) / b.length;
      if (dot(axis, second) < .999) continue;
      final area = Rect.fromPoints(tip, root).inflate(8);
      if (blocked.any(area.overlaps) ||
          lines.any((p) => p != a && p != b &&
              Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2))
                  .inflate(1).overlaps(area))) {
        continue;
      }

      // Check every cross section including the tip. Require a darker
      // centre and clean paper on BOTH sides, even if the colour vanishes.
      bool continuous() {
        final steps = (vertical ? gap.dy : gap.dx).abs().round();
        for (var i = 0; i <= steps; i++) {
          final p = Offset.lerp(tip, root, i / steps)!;
          final x = p.dx.round(), y = p.dy.round();
          if (tables.at(p.dx, p.dy) || x < 14 || x >= page.width - 14 ||
              y < 14 || y >= page.height - 14) {
            return false;
          }
          img.Pixel pixel(int offset) =>
              page.getPixel(vertical ? x + offset : x, vertical ? y : y + offset);
          final centre = pixel(0), left = pixel(-13), right = pixel(13);
          if (centre.aNormalized < .7 || left.aNormalized < .7 ||
              right.aNormalized < .7 ||
              math.min(left.g, right.g) - centre.g < 9 ||
              (left.g - right.g).abs() > 25) {
            return false;
          }
        }
        return true;
      }

      if (!continuous()) continue;
      if (firstFaded != null && !_sameFadedShaft(page, tip, root, axis, side)) {
        continue;
      }
      final probe = PipeTrace(tip.dx, tip.dy, root.dx, root.dy, a.ink);
      final arrow = printedPipeArrowOnRaster(page, probe, const []);
      if (arrow == null || !area.contains(arrow.evidence!.center)) continue;
      starts[a] = b;
      ends.add(b);
    }
  }
  if (starts.isEmpty) return;
  for (final MapEntry(key: a, value: b) in starts.entries) {
    if (ends.contains(a) || starts.containsKey(b)) continue;
    lines[lines.indexOf(a)] = PipeTrace(a.x1, a.y1, b.x2, b.y2, a.ink);
    lines.remove(b);
  }
}

/// One continuous weak stroke can extend a clipped colour reading by a few
/// pixels. Do not list that sliver as another pipe. Never bridge two runs.
bool _extendFadedEnd(PipeTrace whole, PipeTrace tail, List<PipeTrace> parts, img.Image page) {
  final a = Offset(whole.x1, whole.y1), b = Offset(whole.x2, whole.y2);
  final left = (Offset(tail.x1, tail.y1) - a).distance < .5;
  if (!left && (Offset(tail.x2, tail.y2) - b).distance >= .5) return false;
  final joint = left ? Offset(tail.x2, tail.y2) : Offset(tail.x1, tail.y1);
  final matches = parts.indexed.where((pair) {
    final t = pair.$2;
    if (t.info.kind != PidKind.pipe ||
        t.info.source != PidSource.candidate || t.length < 14) {
      return false;
    }
    final start = Offset(t.x1, t.y1), end = Offset(t.x2, t.y2);
    if (t.ink == whole.ink) {
      return ((left ? start : end) - joint).distance <= 2 &&
          pointDistance(left ? b : a, t) <= 2;
    }
    // The two detectors use different red/ochre thresholds. Accept a
    // short extension only on a long shared centreline, never across a
    // colour transition between two end-to-end runs.
    if (!const {TraceInk.red, TraceInk.ochre}.contains(t.ink) ||
        whole.length - tail.length < 30 ||
        ((left ? start : end) - joint).distance > 2.1 ||
        pointDistance(left ? b : a, t) > 2.1) {
      return false;
    }
    // Never swallow a parallel trace across white paper. Sample the full
    // width of the shared stroke, not just its edges.
    final corner = left ? start : end;
    final inward = ((left ? end : start) - corner) / t.length;
    final normal = Offset(-inward.dy, inward.dx);
    for (final distance in [0.0, 4.0, 9.0, 15.0]) {
      final near = corner + inward * distance;
      final far = joint + (left ? b - a : a - b) * (distance / whole.length);
      final mid = (near + far) * .5;
      int? green(Offset p) {
        final x = p.dx.round(), y = p.dy.round();
        return page.isBoundsSafe(x, y) ? page.getPixel(x, y).g.toInt() : null;
      }
      final paper = math.min(green(mid - normal * 5) ?? 0, green(mid + normal * 5) ?? 0);
      for (final p in [near, mid, far]) {
        if ((green(p) ?? 255) > paper - 7) return false;
      }
    }
    return true;
  });
  final match = matches.singleOrNull;
  if (match == null) return false;
  final (index, t) = match;
  parts[index] = left
      ? PipeTrace(a.dx, a.dy, t.x2, t.y2, t.ink, t.info)
      : PipeTrace(t.x1, t.y1, b.dx, b.dy, t.ink, t.info);
  return true;
}

/// A photographed red or ochre pipe can be only a few colour levels warmer
/// than the paper. Sample both sides of the stroke: lamp tint, a shadow or
/// a JPEG block boundary on its own does not form a narrow printed line.
List<PipeTrace> _fadedProcessRuns(img.Image image,_RasterTables table,List<Rect> components) {
  final w=image.width,h=image.height;
  if(w<44 || h<44) return [];
  final count=w*h, gray=Uint8List(count), red=Int16List(count), ochre=Int16List(count);
  var coloured=0;
  for(final pixel in image) {
    final i=pixel.y*w+pixel.x;
    if(pixel.aNormalized<.7) {gray[i]=255;continue;}
    final r=pixel.r.toInt(), g=pixel.g.toInt(), b=pixel.b.toInt();
    gray[i]=(r*77+g*150+b*29)>>8;
    final rg=r-g, yb=((r+g)>>1)-b;
    red[i]=rg*4+yb;ochre[i]=yb*4+rg;
    if(rg.abs()+yb.abs()>3)coloured++;
  }
  if(coloured<count*.006)return [];
  final candidates=<({PipeTrace line,double score})>[];
  for(final vertical in [false,true]) {
    final stride=vertical?1:w, along=vertical?h:w, across=vertical?w:h;
    final mask=Uint8List(count);
    int ridge(Int16List color,int k) {
      final v=color[k], l=k-stride*4, r=k+stride*4;
      // A neutral black stroke loses the cool tint of the surrounding paper.
      // Compensate for its brightness to avoid classifying it as warm ink.
      final a=color[l]*(gray[k]+12)~/(gray[l]+12), b=color[r]*(gray[k]+12)~/(gray[r]+12);
      return math.min(v-((a+b)>>1),v-math.max<int>(a,b)+6);
    }
    var active=0;
    for(var y=5;y<h-5;y++) {
      for(var x=5;x<w-5;x++) {
        final i=y*w+x, a=gray[i-3*stride],b=gray[i+3*stride],c=gray[i];
        if(a+b<195 || a+b-2*c<12 || math.min(a,b)<c-1 ||table.mask[i]!=0)continue;
        final r=ridge(red,i),o=ridge(ochre,i);
        if(math.max(r,o)<16)continue;
        mask[i]=r>o?1:2;
        active++;
      }
    }
    if(active<20 || active>count*.16)continue;
    // Follow a thin band along the observed slope. Fit its centre from the
    // measured pixels, so two nearby parallel runs keep separate locations.
    for(final slope in [-.14,-.105,-.075,-.05,-.025,0.0,.025,.05,.075,.105,.14]) {
      final shift=Int16List.fromList(List.generate(along,(i)=>(i*slope).round()));
      for(var base=5-math.max<int>(0,shift.last);base<across-5-math.min<int>(0,shift.last);base++) {
        var start=-1,last=-1,hits=0,centred=0,warmRed=0;
        double sx=0,sy=0,sxx=0,sxy=0;
        void finish() {
          if(start<0)return;
          final span=last-start+1;
          if(span>=19 && hits>=span*.77 && centred>=span*.45 && hits>1) {
            final denom=sxx-sx*sx/hits;
            if(denom>1) {
              final m=(sxy-sx*sy/hits)/denom, c=(sy-m*sx)/hits;
              final y1=c,y2=c+m*(last-start);
              final ink=warmRed>hits*.66?TraceInk.red:TraceInk.ochre;
              final line=vertical?PipeTrace(y1,start.toDouble(),y2,last.toDouble(),ink)
                :PipeTrace(start.toDouble(),y1,last.toDouble(),y2,ink);
              candidates.add((line:line,score:line.length*(.55+.45*centred/span)));
            }
          }
          start=-1;hits=0;centred=0;warmRed=0;sx=0;sy=0;sxx=0;sxy=0;
        }
        for(var i=5;i<along-5;i++) {
          final j=base+shift[i];
          var nearest=0,color=0;
          if(j>=5 && j<across-5) {
            final k=vertical?i*w+j:j*w+i;
            color=mask[k];
            if(color==0) {
              if(mask[k-stride]!=0){nearest=-1;color=mask[k-stride];}
              else if(mask[k+stride]!=0){nearest=1;color=mask[k+stride];}
            }
          }
          if(color==0){if(start>=0 && i-last>2)finish();continue;}
          if(start<0)start=i;
          final x=(i-start).toDouble(), y=(j+nearest).toDouble();
          sx+=x;sy+=y;sxx+=x*x;sxy+=x*y;
          hits++;last=i;
          if(nearest==0)centred++;
          if(color==1)warmRed++;
        }
        finish();
      }
    }
  }
  candidates.sort((a,b)=>b.score.compareTo(a.score));
  final kept=<PipeTrace>[];
  for(final c in candidates) {
    for(final line in newPidPipeSpans(c.line, kept, fadedRaster: image)) {
      if(line.length<14)continue;
      final a=Offset(line.x1,line.y1), b=Offset(line.x2,line.y2);
      // A plate pack or a valve housing is a component, not a through-pipe.
      // Divide the printed run at its boundary and retain only exterior ink.
      var start=-1;
      final steps=line.length.ceil();
      for(var i=0;i<=steps+1;i++){
        final p=Offset.lerp(a,b,math.min(1,i/steps))!;
        final outside=i<=steps && !components.any((box)=>box.deflate(.5).contains(p));
        if(outside){if(start<0)start=i;continue;}
        if(start>=0 && i-1-start>=12){
          final first=Offset.lerp(a,b,start/steps)!, last=Offset.lerp(a,b,(i-1)/steps)!;
          kept.add(PipeTrace(first.dx,first.dy,last.dx,last.dy,line.ink));
        }
        start=-1;
      }
    }
    if(kept.length>=320)break;
  }
  return kept;
}
