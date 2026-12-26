part of 'pid_project.dart';

/// Some industrial legends draw inline armatures as a diagonally divided body.
/// Require both enclosed pockets, four outer walls and narrow pipe stubs on
/// opposite ends. The tag, exact type and size still come from the drawing.
List<PipeTrace> _rectangularValveSymbols(List<_Pocket> pockets, Uint8List ink,
    Uint8List luminance,int w,int h, Offset Function(double,double) toSheet) {
  final grid=<(int,int),List<_Pocket>>{};
  final found=<PipeTrace>[];
  for(final b in pockets) {
    final fill=b.area/(b.w*b.h);
    if(b.w<4 || b.h<4 || b.area<12 || b.area>1000 || fill<.29 || fill>.84) continue;
    final gx=b.center.dx~/36,gy=b.center.dy~/36;
    for(var row=gy-1;row<=gy+1;row++) {
      for(var col=gx-1;col<=gx+1;col++) {
        for(final a in grid[(col,row)]??const <_Pocket>[]) {
          if ((a.center-b.center).distanceSquared>1225 ||
              math.min(a.area,b.area)<.47*math.max(a.area,b.area) ||
              math.min(a.w,b.w)<.65*math.max(a.w,b.w) ||
              math.min(a.h,b.h)<.65*math.max(a.h,b.h)) {
            continue;
          }
          final box=a.bounds.expandToInclude(b.bounds),W=box.width,H=box.height;
          final dd=a.center-b.center,dx=dd.dx.abs()/W,dy=dd.dy.abs()/H;
          final length=box.longestSide,width=box.shortestSide;
          if(width<7 || length<12 || length/width<1.35 || length/width>3.2 ||
              dx<.23 || dx>.63 || dy<.22 || dy>.62) {
            continue;
          }
          final occupied=(a.area+b.area)/(W*H);
          final overlap=a.bounds.intersect(b.bounds);
          if(occupied<.48 || occupied>.87 || overlap.width<math.min(a.w,b.w)*.27 ||
              overlap.height<math.min(a.h,b.h)*.27) {
            continue;
          }
          // Bounds use half-open pixel cells; the last pixel centre is at right-1.
          final center=box.center-const Offset(.5,.5);
          final offset=(a.center+b.center)*.5-center;
          if(offset.dx.abs()>W*.12 || offset.dy.abs()>H*.12 ||
              center.dx<length*.9 || center.dy<length*.9 ||
              center.dx>w-length*.9 || center.dy>h-length*.9) {
            continue;
          }
          final vertical=H>W;
          double best=0, bestSlope=0;
          for(final slope in [0.0,-.05,.05,-.10,.10,-.15,.15,-.20,.20]) {
            final half=(width-slope.abs()*length)*.5+.5;
            if(half<2) continue;
            int index(double u,double v) {
              final cross=v+slope*u;
              return (center.dy+(vertical?u:cross)).round()*w +
                  (center.dx+(vertical?cross:u)).round();
            }
            bool mark(double u,double v) {
              final pos=index(u,v);
              for(var y=-1;y<=1;y++) {
                for(var x=-1;x<=1;x++) {
                  if(ink[pos+y*w+x]==1) return true;
                }
              }
              return false;
            }
            var score=0.0, stubTotal=0;
            bool shape=true;
            for(final sign in [-1,1]) {
              int walls=0, ends=0, clear=0,stub=0;
              for(var i=0;i<9;i++) {
                if(mark(length*(i/8-.5)*.84,sign*half)) walls++;
              }
              if(walls<7) {shape=false;break;}
              for(var i=0;i<7;i++) {
                if(ink[index(length*(i/6-.5)*.64,sign*(half+2.6))]!=1) clear++;
                if(mark(sign*(length/2+.5),half*(i/6-.5)*1.48)) ends++;
              }
              if(clear<4 || ends<6) {shape=false;break;}
              for(var step=2;step<=6;step++) {
                final along=sign*(length/2+step);
                for(final shift in [0.0,-1.0,1.0]) {
                  final light=luminance[index(along,shift)];
                  if(luminance[index(along,shift-3)]-light>=10 &&
                      luminance[index(along,shift+3)]-light>=10) {stub++;break;}
                }
              }
              if(stub<2) {shape=false;break;}
              stubTotal+=stub;
              score+=walls/9+clear/7+ends/7+stub*.04;
            }
            if(shape && stubTotal>=6 && score>best) {best=score;bestSlope=slope;}
          }
          if(best==0) continue;
          final u=length/2+1, skew=bestSlope*u;
          final start=toSheet(center.dx-(vertical?skew:u),center.dy-(vertical?u:skew));
          final end=toSheet(center.dx+(vertical?skew:u),center.dy+(vertical?u:skew));
          final evidence=Rect.fromPoints(toSheet(box.left-1,box.top-1),toSheet(box.right,box.bottom));
          found.add(PipeTrace(start.dx,start.dy,end.dx,end.dy,TraceInk.symbol,
              PidInfo(kind:PidKind.valve,evidence:evidence,source:PidSource.candidate)));
          if(found.length>=500)return found;
        }
      }
    }
    (grid[(gx,gy)]??=[]).add(b);
  }
  return found;
}
