import 'dart:math' as math;
import 'dart:ui';
import 'dart:typed_data' show Int16List;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'pid_info.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_reader.dart';

typedef _Arrow = ({double score, Offset tip, double wing, bool forward});
typedef _Reading = ({Uint8List bytes,int width,int height,PipeTrace pipe,List<Rect> bodies});

Future<PidPipeFlowMark?> readLocalPipeArrow(PidDrawing drawing,PipeTrace pipe,List<PipeTrace> parts) {
  final bodies=<Rect>[];
  for(final t in parts){
    if(!{PidKind.valve,PidKind.evrb,PidKind.plateExchanger,PidKind.pump,PidKind.reducer}.contains(t.info.kind))continue;
    final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2);
    if(t.info.kind==PidKind.evrb) {
      bodies.add(Rect.fromPoints(a,b).inflate(math.min(12,t.length*.08)));
    } else if(t.info.evidence case final box?) {
      if(box.longestSide<=math.max(20,t.length*2.8))bodies.add(box);
    }
  }
  return compute(_read,(bytes:drawing.displayImage,width:drawing.width,height:drawing.height,pipe:pipe,bodies:bodies));
}

PidPipeFlowMark? _read(_Reading job) {
  final t=job.pipe;
  if(t.info.kind!=PidKind.pipe || t.length<5)return null;
  var page=decodePidImage(job.bytes);
  if(math.max(page.width,page.height)>1600) {
    final s=1600/math.max(page.width,page.height);
    page=img.copyResize(page,width:(page.width*s).round(),height:(page.height*s).round(),interpolation:img.Interpolation.average);
  }
  return printedPipeArrowOnRaster(page, t, job.bodies,
      scaleX: page.width/job.width, scaleY: page.height/job.height);
}

/// Also used to check a short stretch of ink in an already decoded preview.
/// A reading is always a suggestion, never a saved direction.
PidPipeFlowMark? printedPipeArrowOnRaster(
    img.Image page, PipeTrace t, List<Rect> bodies,
    {double scaleX = 1, double scaleY = 1}) {
  final sx=scaleX,sy=scaleY;
  final a=Offset(t.x1*sx,t.y1*sy),b=Offset(t.x2*sx,t.y2*sy),len=(b-a).distance;
  if(len<5)return null;
  final axis=(b-a)/len, normal=Offset(-axis.dy,axis.dx);
  final sampleArea=Rect.fromPoints(a,b).inflate(42).intersect(Rect.fromLTWH(0,0,page.width.toDouble(),page.height.toDouble()));
  final x0=sampleArea.left.floor(),y0=sampleArea.top.floor(),w=sampleArea.right.ceil()-x0,h=sampleArea.bottom.ceil()-y0;
  if(w<12 || h<12)return null;
  final luma=Uint8List(w*h),warm=Int16List(w*h);
  for(var y=0;y<h;y++){
    for(var x=0;x<w;x++){
      final p=page.getPixel(x+x0,y+y0),i=y*w+x;
      luma[i]=((p.r*77+p.g*150+p.b*29)/256).round().clamp(0,255);
      warm[i]=(p.r-p.b).toInt();
    }
  }
  int index(Offset p)=>(p.dy.round()-y0).clamp(0,h-1)*w+(p.dx.round()-x0).clamp(0,w-1);
  int light(Offset p)=>luma[index(p)];
  double contrast(Offset p,Offset n){
    return math.min(light(p+n*2.7),light(p-n*2.7))-math.min(light(p),math.min(light(p+n*.65),light(p-n*.65))).toDouble();
  }
  final suggestions=<_Arrow>[];
  for(final forward in [false,true]){
    final u=forward?axis:-axis,n=normal;
    for(var along=-5;along<=len+5;along++) {
      for(final shift in [-2.0,-1.0,0.0,1.0,2.0]){
        final tip=a+axis*along.toDouble()+n*shift;
        if(tip.dx<15 || tip.dy<15 || tip.dx>=page.width-15 || tip.dy>=page.height-15)continue;
        if(bodies.any((box)=>box.inflate(.6).contains(Offset(tip.dx/sx,tip.dy/sy))))continue;
        final shoulder=(light(tip+n*4)+light(tip-n*4))/2;
        if(shoulder-light(tip)<13)continue;
        for(final r in [5.0,7.0,9.0,12.0,15.0]){
          double shaft=0;
          for(final f in [.8,1.2,1.7,2.1]) {
            final p=tip-u*(r*f);
            shaft+=warm[index(p)]-(warm[index(p+n*4)]+warm[index(p-n*4)])*.5;
          }
          if(shaft<14)continue;
          for(final slope in [.76,1.0,1.24]) {
            var weaker=double.infinity,extension=0.0,opposite=0.0,closed=0.0;
            var supported=true;
            for(final side in [-1.0,1.0]) {
              final direction=-u+n*(slope*side);
              final perpendicular=Offset(-direction.dy,direction.dx)/direction.distance;
              var wing=0.0;
              for(final f in [.30,.50,.70,.9]){
                final v=contrast(tip+direction*(r*f),perpendicular);
                if(v<12){supported=false;break;}
                wing+=v;
              }
              if(!supported)break;
              weaker=math.min(weaker,wing/4);
              for(final f in [1.32,1.6]) {
                extension+=math.max(0,contrast(tip+direction*(r*f),perpendicular));
              }
              for(final f in [.5,.75]){
                opposite+=math.max(0,contrast(tip-direction*(r*f),perpendicular));
                closed+=math.max(0,contrast(tip-u*r+n*(side*r*slope*f),u));
              }
            }
            if(!supported || weaker<46 || extension>weaker*1.8 || opposite>weaker*1.6 || closed>weaker*1.8)continue;
            suggestions.add((score:weaker,tip:tip,wing:r,forward:forward));
          }
        }
      }
    }
  }
  if(suggestions.isEmpty)return null;
  suggestions.sort((a,b)=>b.score.compareTo(a.score));
  final best=suggestions.first;
  if(suggestions.any((s)=>s.forward!=best.forward && s.score>best.score*.72))return null;
  final delta=best.tip-a, fraction=((delta.dx*axis.dx+delta.dy*axis.dy)/len).clamp(0.0,1.0);
  return PidPipeFlowMark(fraction,best.forward,PidFlowSource.suggestion,evidence:
    Rect.fromCenter(center:Offset(best.tip.dx/sx,best.tip.dy/sy),width:best.wing*2.8/sx,height:best.wing*2.8/sy));
}
