import 'dart:math' as math;
import 'dart:ui';

enum PidFlowSource { drawing, suggestion, user, unreadable }

/// One flow direction printed or verified on this exact pipe stroke. The
/// fraction is measured in the stored stroke orientation, independent of camera.
class PidPipeFlowMark {
  const PidPipeFlowMark(this.fraction,this.forward,this.source,{this.evidence});
  final double fraction;
  final bool forward;
  final PidFlowSource source;
  final Rect? evidence;
  bool get visible=>source==PidFlowSource.drawing || source==PidFlowSource.user;

  Offset position(Offset a,Offset b)=>Offset.lerp(a,b,fraction)!;
  Offset axis(Offset a,Offset b) {
    final v=forward?b-a:a-b;
    return v.distance==0?Offset.zero:v/v.distance;
  }
  String direction(Offset a,Offset b,bool pl, {int turns = 0}) {
    var v = axis(a,b);
    for (var n = 0; n < turns % 4; n++) {
      v = Offset(-v.dy, v.dx);
    }
    if(v.distance==0)return '';
    if(v.dx.abs()>v.dy.abs()*2.4)return v.dx>0?(pl?'w prawo':'right'):(pl?'w lewo':'left');
    if(v.dy.abs()>v.dx.abs()*2.4)return v.dy>0?(pl?'w dół':'down'):(pl?'w górę':'up');
    return switch((v.dx>0,v.dy>0)){
      (true,true)=>pl?'w prawo i w dół':'down and right',
      (true,false)=>pl?'w prawo i w górę':'up and right',
      (false,true)=>pl?'w lewo i w dół':'down and left',
      (false,false)=>pl?'w lewo i w górę':'up and left',
    };
  }
  /// The evidence can extend beyond the photo. Never change the stored
  /// location or fraction to fit the visible part of a cropped tip.
  Rect reviewBox(Offset a, Offset b) =>
      evidence ?? Rect.fromCircle(center: position(a, b), radius: 7);

  bool touchesEdge(Offset a, Offset b, int width, int height) {
    final box = reviewBox(a, b);
    return box.left <= 0 || box.top <= 0 ||
        box.right >= width || box.bottom >= height;
  }

  Rect sourceArea(Offset a,Offset b) {
    final mark=evidence??Rect.fromCircle(center:position(a,b),radius:6);
    return mark.inflate(math.max(8,mark.longestSide*.50));
  }
  Map<String,dynamic> json()=>{'at':fraction,'forward':forward,'source':source.name,
    if(evidence case final r?) 'box':[r.left,r.top,r.right,r.bottom]};
  static PidPipeFlowMark? read(Object? value) {
    if(value is! Map)return null;
    final at=value['at'],forward=value['forward'];
    final source=PidFlowSource.values.where((s)=>s.name==value['source']).firstOrNull;
    if(at is! num || !at.isFinite || at<0 || at>1 || forward is! bool || source==null)return null;
    final box=switch(value['box']){
      [num l,num t,num r,num b] when l.isFinite && t.isFinite && r.isFinite && b.isFinite && r>l && b>t =>
        Rect.fromLTRB(l.toDouble(),t.toDouble(),r.toDouble(),b.toDouble()),_=>null
    };
    return PidPipeFlowMark(at.toDouble(),forward,source,evidence:box);
  }
}
