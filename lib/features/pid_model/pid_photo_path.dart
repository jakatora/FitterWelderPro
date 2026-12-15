import 'dart:math' as math;
import 'dart:ui';
import 'pid_info.dart';
import 'pid_reader.dart';

enum PidPathBreak { conflict, diameter, route, fluid, missing, review, colour, crossing, arrows }

typedef PidPhotoEnd=({Offset position,PipeTrace last,PipeTrace? component,bool junction,PidPathBreak? reason,List<PipeTrace> nearby});
typedef _Tip=({int index,bool first,Offset p});

/// Follows the geometry already drawn on a photographed sheet. Separate runs
/// with identical line labels remain separate until their ends actually meet.
class PidPhotoPath {
  PidPhotoPath._(this.strokes,this.ends,this.parent);
  final List<PipeTrace> strokes;
  final List<PidPhotoEnd> ends;
  final Map<PipeTrace,PipeTrace?> parent;

  List<PipeTrace> to(PidPhotoEnd end) {
    final route=<PipeTrace>[];
    for(PipeTrace? t=end.last;t!=null;t=parent[t]) {route.add(t);}
    return route.reversed.toList();
  }

  static PidPhotoPath trace(PipeTrace start,List<PipeTrace> parts) {
    if(start.info.kind!=PidKind.pipe || start.length<=0 || !parts.contains(start)){
      return PidPhotoPath._([],[],{});
    }
    final centres=< (int,int),List<_Tip>>{},devices=< (int,int),List<(PipeTrace,Offset)>>{};
    (int,int) cell(Offset p)=>((p.dx/3).floor(),(p.dy/3).floor());
    Offset at(PipeTrace t,bool first)=>first?Offset(t.x1,t.y1):Offset(t.x2,t.y2);
    Iterable<(int,int)> near(Offset p)sync*{
      final (x,y)=cell(p);
      for(var i=x-1;i<=x+1;i++){for(var j=y-1;j<=y+1;j++){yield(i,j);}}
    }
    final knownEnds={PidKind.nozzle,PidKind.valve,PidKind.evrb,PidKind.flange,PidKind.reducer,PidKind.tee,PidKind.plug,PidKind.blindFlange,PidKind.screwCompressor,PidKind.pump};
    for(final (i,t) in parts.indexed){
      if(t.length<=0)continue;
      for(final first in [true,false]){
        final p=at(t,first);
        if(t.info.kind==PidKind.pipe){
          (centres[cell(p)]??=[]).add((index:i,first:first,p:p));
        }else if(knownEnds.contains(t.info.kind)){
          (devices[cell(p)]??=[]).add((t,p));
        }
      }
    }
    PidPathBreak? barrier(PipeTrace a, PipeTrace b) {
      final x = a.info, y = b.info;
      if (x.routeConflict || y.routeConflict ||
          x.dnOrigin == 'conflict' || y.dnOrigin == 'conflict') {
        return PidPathBreak.conflict;
      }
      // Never use an unlabelled intermediate stroke as a bridge from one
      // identified line to another. The result must also hold when starting
      // on that intermediate stroke, or when walking in reverse.
      final fields = [
        (x.pipeFluidCode, y.pipeFluidCode, PidPathBreak.fluid),
        (x.dn.trim(), y.dn.trim(), PidPathBreak.diameter),
        (x.route.trim(), y.route.trim(), PidPathBreak.route),
      ];
      if (x.localRoute != y.localRoute) return PidPathBreak.missing;
      var missing = false;
      for (final (left, right, reason) in fields) {
        if (left == right) continue;
        if (left.isNotEmpty && right.isNotEmpty) return reason;
        missing = true;
      }
      if (missing) return PidPathBreak.missing;
      if (x.needsReview != y.needsReview) return PidPathBreak.review;
      if (a.ink != b.ink && (x.route.isEmpty || x.localRoute || y.localRoute ||
          x.needsReview || RegExp(r'^L-\d+$').hasMatch(x.route))) {
        return PidPathBreak.colour;
      }
      return null;
    }
    bool checkedLine(PidInfo info) => !info.needsReview && !info.localRoute &&
        info.route.trim().isNotEmpty && !RegExp(r'^L-\d+$').hasMatch(info.route);
    final queue=[start],parents=<PipeTrace,PipeTrace?>{start:null},ends=<PidPhotoEnd>[];
    void stop(Offset p,PipeTrace t,PipeTrace? device,bool junction,[PidPathBreak? reason, Iterable<PipeTrace> nearby=const []]){
      if(ends.any((e)=>(e.position-p).distance<.6 && e.component==device))return;
      ends.add((position:p,last:t,component:device,junction:junction,reason:reason,nearby:List<PipeTrace>.unmodifiable(nearby)));
    }
    for(var index=0;index<queue.length;index++){
      final t=queue[index];
      for(final first in [true,false]){
        final p=at(t,first),inward=(at(t,!first)-p)/t.length;
        final matching=<PipeTrace>{};
        PidPathBreak? deviceBarrier;
        final expected={t.info.from,t.info.to}..remove('');
        for(final bin in near(p)){
          for(final (part,port) in devices[bin]??const <(PipeTrace,Offset)>[]){
            final block=part.info.kind==PidKind.evrb && part.info.evrbTags.isNotEmpty && !part.info.needsReview;
            if((p-port).distance>(block?1.35:1.1))continue;
            final i=part.info;
            final id=i.kind==PidKind.nozzle && i.to.isNotEmpty?'${i.to} / ${i.tag}':i.tag;
            final named=id.isNotEmpty && expected.contains(id) || i.kind==PidKind.evrb && expected.contains('EVRB');
            // The centreline can touch the end of a nearby symbol by chance.
            // Announce its identity only when the record agrees at that point.
            final v=Offset(part.x2-part.x1,part.y2-part.y1)/part.length;
            final checkedAxis=(block || {PidKind.screwCompressor,PidKind.pump}.contains(i.kind)) &&
                ((!t.info.needsReview && !i.needsReview) || i.equipmentReference?.opposedPortsOnSymbol==true) &&
                (p-port).distance<(block?1.35:.6) &&
                (v.dx*inward.dx+v.dy*inward.dy).abs()>.96;
            final sameRoute = i.route.isNotEmpty && i.route == t.info.route &&
                !i.localRoute && !t.info.localRoute &&
                !RegExp(r'^L-\d+$').hasMatch(i.route);
            if (!checkedAxis && !named && !sameRoute) continue;
            if (i.routeConflict || i.dnOrigin == 'conflict' || t.info.routeConflict ||
                t.info.dnOrigin == 'conflict') {
              deviceBarrier = PidPathBreak.conflict;
            } else if (const {PidKind.nozzle, PidKind.valve, PidKind.flange,
                  PidKind.blindFlange, PidKind.plug}.contains(i.kind) &&
                t.info.dn.isNotEmpty && i.dn.isNotEmpty && t.info.dn != i.dn) {
              deviceBarrier ??= PidPathBreak.diameter;
            } else {
              matching.add(part);
            }
          }
        }
        if (deviceBarrier != null) {
          stop(p, t, null, true, deviceBarrier);
          continue;
        }
        if(matching.isNotEmpty){
          stop(p,t,matching.length==1?matching.single:null,matching.length>1);
          continue;
        }
        final options=<PipeTrace>{};
        final neighbours = <PipeTrace>{};
        final straight = <PipeTrace>{};
        PidPathBreak? reason;
        for(final bin in near(p)){
          for(final tip in centres[bin]??const <_Tip>[]){
            final other=parts[tip.index];
            if(other==t || (tip.p-p).distance>1.05)continue;
            final v=(at(other,!tip.first)-tip.p)/other.length;
            final dot=inward.dx*v.dx+inward.dy*v.dy;
            // Duplicate strokes going in the same direction cannot continue each other.
            if(dot>.93)continue;
            neighbours.add(other);
            final blocked = barrier(t, other);
            if (blocked != null) {
              reason = blocked;
              continue;
            }
            final d=tip.p-p;
            if(dot<-.93 && (d.dx*v.dy-d.dy*v.dx).abs()>.5)continue;
            // At a shared tip, two visible arrows both entering or both
            // leaving cannot establish a single through-flow. Do not infer
            // flow for any intervening stroke without its own marking.
            final a = t.info.flowMark, b = other.info.flowMark;
            if (a != null && a.visible && b != null && b.visible &&
                (a.forward == first) == (b.forward == tip.first)) {
              reason = PidPathBreak.arrows;
              continue;
            }
            if (dot < -.93) straight.add(other);
            options.add(other);
          }
        }
        if (neighbours.length > 1) {
          // A repeated line number is not evidence of a tee. Pass only
          // straight across a separately identified line. Never turn onto
          // a branch, or let an app-generated label resolve a crossing.
          final clear = checkedLine(t.info) && options.length == 1 &&
              straight.contains(options.single) &&
              neighbours.every((p) => checkedLine(p.info) &&
                  (p == options.single || p.info.route.trim() != t.info.route.trim()));
          if (!clear) {
            stop(p, t, null, true, PidPathBreak.crossing, neighbours);
            continue;
          }
        }
        if(options.isEmpty){
          stop(p,t,null,neighbours.isNotEmpty,reason,neighbours);
          continue;
        }
        for(final next in options){
          if(parents.containsKey(next))continue;
          parents[next]=t;queue.add(next);
        }
      }
    }
    ends.sort((a,b){
      if((a.component==null)!=(b.component==null))return a.component!=null?-1:1;
      final aNozzle=a.component?.info.kind==PidKind.nozzle,bNozzle=b.component?.info.kind==PidKind.nozzle;
      if(aNozzle!=bNozzle)return aNozzle?-1:1;
      final x=a.position.dx.compareTo(b.position.dx);
      return x!=0?x:a.position.dy.compareTo(b.position.dy);
    });
    return PidPhotoPath._(queue,ends,parents);
  }

  static Rect bounds(Iterable<PipeTrace> traces, Size page) {
    Rect? box;
    for(final t in traces){
      final line=Rect.fromPoints(Offset(t.x1,t.y1),Offset(t.x2,t.y2));
      box=box==null?line:box.expandToInclude(line);
    }
    final r=box??(Offset.zero&page);
    return r.inflate(math.max(16,r.longestSide*.12)).intersect(Offset.zero&page);
  }
}
