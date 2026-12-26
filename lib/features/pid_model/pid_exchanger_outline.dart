import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:image/image.dart' as img;
import 'pid_printed_rule.dart';

typedef PidGraphicPort = ({Offset point, Offset outward});
typedef PidGraphicExchanger = ({Rect frame, Offset a, Offset b, List<PidGraphicPort> ports});

/// The legend used on refrigeration drawings shows two crossed channels
/// between four side connections. A rectangle, a single X, or equipment
/// lettering alone is insufficient evidence for this family.
List<PidGraphicExchanger> printedPlateExchangers(img.Image page) {
  final w=page.width,h=page.height;
  final gray=Uint8List(w*h),sums=Uint32List((w+1)*(h+1)),ink=Uint8List(w*h);
  var dark=0;
  for(final p in page){if(p.luminance<110)dark++;}
  final inverted=dark> w*h/2;
  for(var y=0;y<h;y++){
    var row=0;
    for(var x=0;x<w;x++){
      final value=page.getPixel(x,y).luminance.round();
      final g=inverted?255-value:value;gray[y*w+x]=g;
      row+=g;sums[(y+1)*(w+1)+x+1]=sums[y*(w+1)+x+1]+row;
    }
  }
  for(var y=0;y<h;y++){
    for(var x=0;x<w;x++){
      final l=math.max(0,x-5),r=math.min(w,x+6),t=math.max(0,y-5),b=math.min(h,y+6);
      final sum=sums[b*(w+1)+r]-sums[t*(w+1)+r]-sums[b*(w+1)+l]+sums[t*(w+1)+l];
      if((gray[y*w+x]+16)*(r-l)*(b-t)<sum)ink[y*w+x]=1;
    }
  }
  final result=<PidGraphicExchanger>[];
  final occupied=<Rect>[];
  for(final vertical in [true,false]){
    final along=vertical?h:w;
    final rails=printedRules(gray,w,h,vertical,minimumLength:22,limit:240);
    for(final left in rails){
      for(final right in rails){
        if((right.slope-left.slope).abs()>.095)continue;
        final overlapStart=math.max(left.from,right.from);
        final overlapEnd=math.min(left.to,right.to);
        if(overlapEnd-overlapStart<19)continue;
        final mid=(overlapStart+overlapEnd)*.5;
        final width=right.at(mid)-left.at(mid);
        if(width<11 || width>94 || overlapEnd-overlapStart<width*.82)continue;
        final extension=math.min(23,(width*.8).round());
        final start=math.max(1,overlapStart-extension);
        final end=math.min(along-2,overlapEnd+extension);
        Offset at(double u,double v){
          final cross=left.at(u)+(right.at(u)-left.at(u))*v;
          return vertical?Offset(cross,u):Offset(u,cross);
        }
        bool mark(double u,double v,{int tol=0}){
          final p=at(u,v),i=p.dx.round(),j=p.dy.round();
          for(var y=j-tol;y<=j+tol;y++) {
            for(var x=i-tol;x<=i+tol;x++){
              if(x>=0 && x<w && y>=0 && y<h && ink[y*w+x]!=0)return true;
            }
          }
          return false;
        }
        final bars=<double>[];
        int previous=-10,peak=0;
        for(var u=start;u<=end;u++) {
          var hits=0;
          for(final slope in [-.065,0.0,.065]){
            var score=0;
            for(var j=1;j<=10;j++){
              final pos=u+(j/11-.5)*width*slope, v=j/11;
              if(mark(pos,v)) {
                score+=2;
              } else if(mark(pos-1,v) || mark(pos+1,v)){score++;}
            }
            hits=math.max(hits,score);
          }
          if(hits<13)continue;
          if(u-previous>1 || bars.isEmpty){bars.add(u.toDouble());peak=hits;}
          else if(hits>peak){bars[bars.length-1]=u.toDouble();peak=hits;}
          previous=u;
        }
        if(bars.length<4)continue;
        for(var i=0;i<bars.length-3;i++) {
          for(var j=i+3;j<bars.length;j++){
            final first=bars[i],last=bars[j],length=last-first,ratio=length/width;
            if(ratio<1.45 || ratio>3.7)continue;
            bool crossNear(double f)=>bars.skip(i+1).take(j-i-1).any((v)=>((v-first)/length-f).abs()<.085);
            if(!crossNear(.5) || !crossNear(.32) || !crossNear(.68))continue;
            final sides=[0.0,1.0].every((v){
              var hits=0;
              for(var n=1;n<16;n++){
                if(mark(first+length*n/16,v,tol:1))hits++;
              }
              return hits>=13;
            });
            if(!sides)continue;
            // The three channel separators end at the shell. A ruled table
            // continues several of these bars directly into neighbouring cells.
            int extensions=0;
            for(final f in [.32,.50,.68]){
              final mid=first+f*length;
              final bar=bars.skip(i+1).take(j-i-1).reduce((a,b)=>(a-mid).abs()<(b-mid).abs()?a:b);
              for(final side in [0.0,1.0]){
                final sign=side==0?-1.0:1.0,extent=math.max(7,math.min(16,(width*.45).round()));
                var present=0;
                for(var step=2;step<=extent;step++){
                  final v=side+sign*step/width;
                  if(mark(bar,v) || mark(bar-1,v) || mark(bar+1,v))present++;
                }
                if(present>=(extent-1)*.82)extensions++;
              }
            }
            if(extensions>=3)continue;

            bool railContinues(double u,double sign,double v){
              var hits=0;
              for(var n=3;n<=11;n++){
                if(mark(u+n*sign,v,tol:1))hits++;
              }
              return hits>=8;
            }
            if([(first,-1.0),(last,1.0)].any((end)=>
                railContinues(end.$1,end.$2,0) && railContinues(end.$1,end.$2,1))) {
              continue;
            }
            var best=0;
            for(final inset in [.10,.14,.18]) {
              for(final spread in [.64,.7,.76]) {
                var hits=0;
                for(final flip in [false,true]){
                  for(final inv in [false,true]){
                    for(final f in [.11,.24,.39,.62,.78,.90]){
                      final u=inset+(.5-inset)*f;
                      final v=.06+(spread-.06)*f;
                      if(mark(first+(flip?1-u:u)*length,inv?1-v:v,tol:1))hits++;
                    }
                  }
                }
                best=math.max(best,hits);
              }
            }
            if(best<22)continue;
            // A dense table grid could cover arbitrary diagonals. Verify open
            // interior paper between the printed channels as well.
            var blank=0;
            for(final f in [.20,.405,.59,.80]){
              for(final v in [.2,.48,.8]){
                if(!mark(first+f*length,v))blank++;
              }
            }
            if(blank<6)continue;
            final corners=[at(first,0),at(first,1),at(last,0),at(last,1)];
            final frame=Rect.fromLTRB(corners.map((p)=>p.dx).reduce(math.min),
                corners.map((p)=>p.dy).reduce(math.min),corners.map((p)=>p.dx).reduce(math.max),
                corners.map((p)=>p.dy).reduce(math.max));
            if(occupied.any((v)=>v.contains(frame.center) || frame.contains(v.center)))continue;
            final ports=<PidGraphicPort>[];
            for(final topEnd in [true,false]){
              for(final side in [0.0,1.0]){
                final sign=side==0?-1.0:1.0;
                final samples=(width*.54).round().clamp(7,15);
                int bestStrength=0;
                Offset? bestPoint;
                for(var du=(length*.07).ceil();du<=length*.24;du++){
                  final u=topEnd?first+du:last-du;
                  var strength=0,hits=0;
                  for(var distance=2;distance<=samples;distance++){
                    final fraction=side+sign*distance/width;
                    final p=at(u,fraction),x=p.dx.round(),y=p.dy.round();
                    if(x<4 || x>=w-4 || y<4 || y>=h-4)continue;
                    final k=y*w+x,step=vertical?w:1;
                    var bestContrast=0;
                    for(var shift=-1;shift<=1;shift++){
                      final c=k+shift*step;
                      bestContrast=math.max(bestContrast,math.min(gray[c-step*2],gray[c+step*2])-gray[c]);
                    }
                    if(bestContrast>=13){hits++;strength+=bestContrast.clamp(0,90);}
                  }
                  // The printed stub crosses the shell outline and joins
                  // an internal channel. Nearby nozzle lettering can look
                  // like an external horizontal stroke without that joint.
                  var inner=0;
                  for(final distance in [1.8,2.8,3.8]){
                    final v=side-sign*distance/width;
                    if(mark(u,v) || mark(u+(topEnd?1:-1),v))inner++;
                  }
                  strength+=inner*70;
                  if(inner>=2 && hits>=(samples-1)*.76 && strength>bestStrength){
                    bestStrength=strength;bestPoint=at(u,side);
                  }
                }
                if(bestPoint!=null) ports.add((point:bestPoint,outward:vertical?Offset(sign,0):Offset(0,sign)));
              }
            }
            if(ports.length<2)continue;
            occupied.add(frame);
            result.add((frame:frame,a:at(first,.5),b:at(last,.5),ports:ports));
          }
        }
      }
    }
  }
  return result;
}
