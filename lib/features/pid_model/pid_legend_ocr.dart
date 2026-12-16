part of 'pid_project.dart';

const _legendBand=108;

Uint8List _legendTextAtlas(List<(Uint8List,double?)> cells) {
  final atlas=img.Image(width:560,height:_legendBand*cells.length);
  img.fill(atlas,color:img.ColorRgb8(255,255,255));
  for(final (i,(bytes,divider)) in cells.indexed) {
    final cell=img.decodePng(bytes)!;
    final w=cell.width,h=cell.height;
    final tone=Uint8List(w*h),sums=Uint32List((w+1)*(h+1));
    for(var y=0;y<h;y++) {
      var row=0;
      for(var x=0;x<w;x++) {
        final g=cell.getPixel(x,y).luminance.round();
        tone[y*w+x]=g;row+=g;
        sums[(y+1)*(w+1)+x+1]=sums[y*(w+1)+x+1]+row;
      }
    }
    final cols=List<int>.filled(w,0);
    for(var y=2;y<h-2;y++) {
      for(var x=2;x<w-2;x++) {
        final l=math.max(0,x-9),r=math.min(w,x+10),t=math.max(0,y-9),b=math.min(h,y+10);
        final sum=sums[b*(w+1)+r]-sums[t*(w+1)+r]-sums[b*(w+1)+l]+sums[t*(w+1)+l];
        final g=(245+(tone[y*w+x]-sum/((r-l)*(b-t)))*3.5).round().clamp(0,255);
        tone[y*w+x]=g;
        if(g<148)cols[x]++;
      }
    }
    // Look for the printed gutter between the symbol and its caption.
    var cut=(w*.32).round(),gap=0,start=-1,leftInk=0;
    final all=cols.fold<int>(0,(a,b)=>a+b);
    for(var x=2;x<w-2;x++) {
      if(cols[x]==0) {
        if(start<0)start=x;
      } else {
        if(start>=0 && x-start>gap && (start+x)*.5>w*.12 && (start+x)*.5<w*.70 &&
            leftInk>12 && all-leftInk>25){gap=x-start;cut=x;}
        start=-1;leftInk+=cols[x];
      }
    }
    // A real column rule outranks white gaps inside multi-word captions.
    if (divider != null) cut = (w * divider).round() + 4;
    var l=w,r=-1,t=h,b=-1;
    for(var y=3;y<h-3;y++) {
      for(var x=cut;x<w-3;x++) {
        if(tone[y*w+x]>=150)continue;
        l=math.min(l,x);r=math.max(r,x);t=math.min(t,y);b=math.max(b,y);
      }
    }
    if(l>=r || t>=b)continue;
    l=math.max(2,l-2);r=math.min(w-3,r+2);t=math.max(2,t-2);b=math.min(h-3,b+2);
    final roi=img.Image(width:r-l+1,height:b-t+1);
    for(final p in roi){final g=tone[(t+p.y)*w+l+p.x];p.setRgb(g,g,g);}
    final scale=math.min(4.0,math.min(535/roi.width,90/roi.height));
    final text=img.copyResize(roi,width:math.max(1,(roi.width*scale).round()),
        height:math.max(1,(roi.height*scale).round()),interpolation:img.Interpolation.cubic);
    img.compositeImage(atlas,text,dstX:12,dstY:i*_legendBand+(_legendBand-text.height)~/2);
  }
  return img.encodePng(atlas);
}

/// Two independent local readers are optional. Each suggestion keeps the
/// original printed cell alongside it for the fitter to check.
Future<List<List<String>>> readLegendCaptions(List<Uint8List> cells,
    {List<double?>? dividers}) async {
  if (dividers != null && dividers.length != cells.length) {
    throw ArgumentError('Expected one divider per legend row.');
  }
  final result=[for(var i=0;i<cells.length;i++)<String>[]];
  final tess=await _localTesseract();
  for(var start=0;start<cells.length;start+=14){
    final batch=cells.sublist(start,math.min(cells.length,start+14));
    final atlas=await compute(_legendTextAtlas,[
      for(final (i,bytes) in batch.indexed) (bytes,dividers?[start+i]),
    ]);
    final recognized=await Future.wait<Object?>([
      localWords(atlas,uprightOnly:true),
      if(tess!=null)_tesseractWords(tess,atlas,['--psm','6'])
    ]);
    final groups=<int,List<String>>{};
    void collect(String text,Rect box) {
      final row=box.center.dy~/_legendBand;
      if(row<0 || row>=batch.length || box.top<row*_legendBand || box.bottom>(row+1)*_legendBand)return;
      (groups[row]??=[]).add(text);
    }
    void merge() {
      for(final e in groups.entries) {
        final caption=e.value.join(' ').trim();
        if(caption.length>=3 && caption.length<=170 && !result[start+e.key].contains(caption))result[start+e.key].add(caption);
      }
      groups.clear();
    }
    for(final r in ((recognized.first as Map?)?['notes'] as List? ?? const []).cast<Map>()){
      final n=PidNote.read(r);collect(n.text,n.box);
    }
    merge();
    if(tess!=null){
      for(final word in recognized.last as List<_TsvWord>){collect(word.text,word.box);}
      merge();
    }
  }
  return result;
}
