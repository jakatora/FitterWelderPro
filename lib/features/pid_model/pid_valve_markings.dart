part of 'pid_project.dart';

typedef PidValveMarkings=({String? tag,String? number});
typedef PidMarkReading=({int side,int exposure,int engine,String text});
const _valveRowHeight=100;

/// The two sides of a valve can carry different kinds of information. Keep
/// votes separate by side and require different source crops before suggesting
/// a reading. A nearby bare number is never stored as DN by this function.
PidValveMarkings resolveValveMarkings(List<PidMarkReading> readings) {
  final tags=<String>{},numbers=<String>{};
  for(final side in [0,1]) {
    final items=readings.where((r)=>r.side==side);
    final pos=<String,Set<int>>{}, punctuated=<String>{}, size=<String,Set<int>>{};
    final windowsNumbers=<String>{};
    final engines=<String,Set<int>>{};
    var otherQuantity=false;
    for(final r in items) {
      final text=r.text.trim().toUpperCase();
      if(RegExp(r'\b(?:PN|PS|PT|BAR|MPA|PSI|RPM|KG|MM)\b').hasMatch(text))otherQuantity=true;
      final tag=componentTag(text);
      if(tag!=null && r.exposure<=2) {
        (pos[tag]??={}).add(r.exposure);
        (engines[tag]??={}).add(r.engine);
        if(text==tag)punctuated.add(tag);
      }
      if(r.exposure>=3) {
        final n=RegExp(r'^(?:DN\s*)?([1-9]\d{1,3})$').firstMatch(text);
        if(n!=null) {
          (size[n[1]!]??={}).add(r.exposure);
          if(r.engine==0)windowsNumbers.add(n[1]!);
        }
      }
    }
    if(pos.isNotEmpty) {
      if(pos.length==1 && punctuated.contains(pos.keys.single) && pos.values.single.length>=2 && engines[pos.keys.single]!.length>=2) {
        tags.add(pos.keys.single);
      }
    } else if(!otherQuantity && windowsNumbers.length==1) {
      final n=windowsNumbers.single;
      final agreeing=size[n]!.length;
      if(agreeing>=2 && !size.entries.any((e)=>e.key!=n && e.value.length>=agreeing)) numbers.add(n);
    }
  }
  return (tag:tags.singleOrNull,number:numbers.singleOrNull);
}

/// Keep complete character components for a short size label, dropping the
/// long line of the pipe and cropped letters belonging to neighbouring tags.
img.Image? _digitsOnPaper(Uint8List tone,int w,int h) {
  final seen=Uint8List(w*h),keep=Uint8List(w*h),q=Uint32List(w*h);
  int left=w,right=0,top=h,bottom=0;
  for(var i=0;i<tone.length;i++) {
    if(tone[i]>=125 || seen[i]!=0)continue;
    var head=0,tail=1,l=w,r=0,t=h,b=0;
    q[0]=i;seen[i]=1;
    while(head<tail) {
      final j=q[head++],x=j%w,y=j~/w;l=math.min(l,x);r=math.max(r,x);t=math.min(t,y);b=math.max(b,y);
      void visit(int k){if(seen[k]==0 && tone[k]<125){q[tail++]=k;seen[k]=1;}}
      if(x>0)visit(j-1);if(x+1<w)visit(j+1);if(y>0)visit(j-w);if(y+1<h)visit(j+w);
    }
    final dx=r-l+1,dy=b-t+1;
    if(dy<12 || dy>h*.75 || dx<3 || dx>w*.55 ||
        ((t+b)/2-h/2).abs()>h*.35 || ((l+r)/2-w/2).abs()>w*.44) {
      continue;
    }
    left=math.min(left,l);right=math.max(right,r);top=math.min(top,t);bottom=math.max(bottom,b);
    for(var j=0;j<tail;j++){keep[q[j]]=1;}
  }
  if(left>right || right-left>(bottom-top+1)*3.5)return null;
  left=math.max(0,left-4);right=math.min(w-1,right+4);top=math.max(0,top-4);bottom=math.min(h-1,bottom+4);
  final band=img.Image(width:right-left+1,height:bottom-top+1);
  for(final p in band) {
    final x=left+p.x,y=top+p.y;
    bool used=false;
    for(var dy=-3;dy<=3 && !used;dy++) {
      for(var dx=-3;dx<=3;dx++) {
        if(x+dx>=0 && x+dx<w && y+dy>=0 && y+dy<h && keep[(y+dy)*w+x+dx]!=0) {used=true;break;}
      }
    }
    final g=used?tone[y*w+x]:255;p.setRgb(g,g,g);
  }
  return band;
}

Uint8List _valveTextAtlas((Uint8List,int,int,PipeTrace,int) job) {
  final (bytes,drawingWidth,drawingHeight,line,reverse)=job;
  final page=decodePidImage(bytes);
  final sx=page.width/drawingWidth,sy=page.height/drawingHeight;
  final length=line.length;
  final center=Offset((line.x1+line.x2)/2,(line.y1+line.y2)/2);
  var u=Offset((line.x2-line.x1)/length,(line.y2-line.y1)/length);
  if((u.dx.abs()>=u.dy.abs() && u.dx<0) || (u.dy.abs()>u.dx.abs() && u.dy>0)) u=-u;
  final v=Offset(-u.dy,u.dx);
  final atlas=img.Image(width:320,height:_valveRowHeight*12);
  img.fill(atlas,color:img.ColorRgb8(255,255,255));
  for(var row=0;row<12;row++) {
    final exposure=row%6, s=exposure%3;
    final number=exposure>=3;
    final width=number?(length*1.27).clamp(20,38):(length*(1.9+s*.16)).clamp(32,55);
    final height=number?(length*(.90+s*.025)).clamp(14,22):(length*(.68+s*.07)).clamp(12,21);
    final sign=row<6?1:-1;
    final dist=length*.34+6+(s-1)*.65;
    final mid=center+v*(sign*dist);
    final w=width.round()*5,h=height.round()*5;
    final values=Uint8List(w*h),hist=List<int>.filled(256,0);
    for(var y=0;y<h;y++) {
      for(var x=0;x<w;x++) {
        final sample=mid+(u*(x/5-width/2)+v*(y/5-height/2))*(reverse==0?1:-1).toDouble();
        final px=(sample.dx*sx).clamp(0.0,page.width-1.0),py=(sample.dy*sy).clamp(0.0,page.height-1.0);
        final rgb=page.getPixelCubic(px.toDouble(),py.toDouble());
        final gray=(number || s==1 ? rgb.luminance : .75*rgb.r+.25*rgb.g).round().clamp(0,255);
        values[y*w+x]=gray;hist[gray]++;
      }
    }
    int quantile(double percentile) {
      int count=0;
      for(var i=0;i<hist.length;i++){count+=hist[i];if(count>=values.length*percentile)return i;}
      return 255;
    }
    final low=quantile(s==2 ? .14 : .07),hi=quantile(.68);
    if(hi-low<9)continue;
    for(var i=0;i<values.length;i++){
      values[i]=((values[i]-low)*235/(hi-low)+14).round().clamp(0,255);
    }
    img.Image? band;
    if(number) {
      band=_digitsOnPaper(values,w,h);
    } else {
      band=img.Image(width:w,height:h);
      for(final px in band){final g=values[px.y*w+px.x];px.setRgb(g,g,g);}
    }
    if(band==null)continue;
    final scale=math.min(1.0,math.min(300/band.width,84/band.height));
    final tile=scale==1?band:img.copyResize(band,width:(band.width*scale).round(),height:(band.height*scale).round());
    img.compositeImage(atlas,tile,dstX:10,dstY:row*_valveRowHeight+(_valveRowHeight-tile.height)~/2);
  }
  return img.encodePng(atlas);
}

Future<List<PidMarkReading>> readValveMarkObservations(PidDrawing drawing,PipeTrace valve) async {
  if(valve.length<4 || valve.length>100) return [];
  final readings=<PidMarkReading>[];
  // Reverse the lettering independently of the valve's flow or port numbering.
  for(final reverse in [0,1]) {
    final atlas=await compute(_valveTextAtlas,(drawing.displayImage,drawing.width,drawing.height,valve,reverse));
    final result=await Future.wait([
      localWords(atlas,uprightOnly:true).then((p)=>(p?['notes'] as List? ?? const []).cast<Map>()),
      _captionTesseract(atlas),
    ]);
    for(final (engine,rows) in result.indexed) {
      for(final row in rows) {
        final n=PidNote.read(row),slot=n.box.center.dy~/_valveRowHeight;
        if(slot<0 || slot>=12 || n.box.top<slot*_valveRowHeight || n.box.bottom>(slot+1)*_valveRowHeight)continue;
        readings.add((side:slot~/6,exposure:slot%6,engine:engine,text:n.text));
      }
    }
  }
  return readings;
}

Future<PidValveMarkings> readValveMarkings(PidDrawing drawing,PipeTrace valve) async =>
    resolveValveMarkings(await readValveMarkObservations(drawing,valve));
