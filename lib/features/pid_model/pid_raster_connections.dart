part of 'pid_project.dart';

/// Before joining two nearby raster endpoints, look for ink along the missing
/// span itself. Parallel pipes can be closer than the symbol recognition error.
class _RasterJunctions {
  _RasterJunctions(this.image);
  final img.Image image;
  double _dot(Offset a,Offset b)=> a.dx*b.dx+a.dy*b.dy;
  double _cross(Offset a,Offset b)=> a.dx*b.dy-a.dy*b.dx;
  bool _stroke(Offset at,Offset tangent) {
    final side=Offset(-tangent.dy,tangent.dx);
    if(at.dx<5 || at.dy<5 || at.dx>=image.width-5 || at.dy>=image.height-5) return false;
    double tone(Offset p)=>image.getPixel(p.dx.round(),p.dy.round()).luminance.toDouble();
    for(final shift in [0.0, -1.0,1.0]) {
      final p=at+side*shift, center=tone(p);
      final a=tone(p+side*3)-center, b=tone(p-side*3)-center;
      if(a*b>0 && math.min(a.abs(),b.abs())>=13)return true;
    }
    return false;
  }
  bool _continuous(Offset a,Offset b) {
    final delta=b-a, length=delta.distance;
    if(length<=2)return true;
    final u=delta/length;
    int missing=0, count=0, hits=0;
    for(var i=1;i<length;i++) {
      count++;
      if(_stroke(a+u*i.toDouble(),u)) {hits++;missing=0;}
      else if(++missing>=3) { return false; }
    }
    return hits>=count*.70;
  }
  bool joins(PipeTrace left,Offset a,PipeTrace right,Offset b) {
    final d=b-a, distance=d.distance;
    if(distance>12 || left.length<2 || right.length<2) return false;
    final centerA=Offset((left.x1+left.x2)/2,(left.y1+left.y2)/2),
        centerB=Offset((right.x1+right.x2)/2,(right.y1+right.y2)/2);
    final u=(a-centerA)/(left.length*.5), v=(b-centerB)/(right.length*.5);
    final parallel=_dot(u,v);
    if(parallel.abs()>.93) {
      return parallel<0 && _cross(d,u).abs()<=2.0 && _dot(d,u)>=-2 &&
          (distance<=2 || _continuous(a,b));
    }
    final denom=_cross(u,v);
    if(denom.abs()<.38) return false;
    final t=_cross(d,v)/denom, q=_cross(d,u)/denom;
    if(t < -2.5 || q < -2.5 || t>12 || q>12) return false;
    final joint=a+u*t;
    if(joint.dx<6 || joint.dy<6 || joint.dx>=image.width-6 || joint.dy>=image.height-6) return false;
    // At the elbow, the other leg occupies one of the flanks used by the
    // straight-line probe. Verify the corner on paper and sample each leg
    // up to two pixels before that intersection.
    double light(Offset p)=>image.getPixel(p.dx.round(),p.dy.round()).luminance.toDouble();
    final surround=[for(final dx in [-4.0,4.0]) for(final dy in [-4.0,4.0])
      light(joint+Offset(dx,dy))]..sort();
    final bg=(surround[1]+surround[2])/2;
    bool cornerInk=false;
    for(var x=-2;x<=2;x++) {
      for(var y=-2;y<=2;y++) {
        if((light(joint+Offset(x.toDouble(),y.toDouble()))-bg).abs()>=17)cornerInk=true;
      }
    }
    bool meets(Offset end,Offset dir,double dist) =>
        dist<=4 || _continuous(end,joint-dir*2);
    if(!cornerInk || !meets(a,u,t) || !meets(b,v,q)) return false;
    // Continuing ink on the far side indicates a crossing or a branch.
    bool beyond(Offset dir)=>[4.0,6.0,8.0,10.0].where((x)=>_stroke(joint+dir*x,dir)).length>=3;
    return !beyond(u) && !beyond(v);
  }
}
