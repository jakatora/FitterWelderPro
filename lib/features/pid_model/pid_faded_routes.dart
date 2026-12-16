part of 'pid_project.dart';

/// One continuous weak stroke can extend a clipped colour reading by a few
/// pixels. Do not list that sliver as another pipe. Never bridge two runs.
bool _extendFadedEnd(PipeTrace whole, PipeTrace tail, List<PipeTrace> parts) {
  final a = Offset(whole.x1, whole.y1), b = Offset(whole.x2, whole.y2);
  final left = (Offset(tail.x1, tail.y1) - a).distance < .5;
  if (!left && (Offset(tail.x2, tail.y2) - b).distance >= .5) return false;
  final joint = left ? Offset(tail.x2, tail.y2) : Offset(tail.x1, tail.y1);
  final matches = parts.indexed.where((pair) {
    final t = pair.$2;
    if (t.ink != whole.ink || t.info.kind != PidKind.pipe ||
        t.info.source != PidSource.candidate || t.length < 14) {
      return false;
    }
    final start = Offset(t.x1, t.y1), end = Offset(t.x2, t.y2);
    return ((left ? start : end) - joint).distance <= 2 &&
        pointDistance(left ? b : a, t) <= 2;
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
