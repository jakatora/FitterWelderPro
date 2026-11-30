import 'dart:math' as math;
import 'dart:ui';
import 'pid_reader.dart';
import 'pid_info.dart';
import 'pid_project.dart' show newPidPipeSpans;
import 'pid_photo_registration.dart';

bool canLocateOnPhoto(PidKind kind) => !{
  PidKind.pipe,PidKind.instrumentLine,PidKind.flowArrow,PidKind.offPage
}.contains(kind);

List<Offset> _corners(Rect r) => [r.topLeft,r.topRight,r.bottomRight,r.bottomLeft];

Rect? _bounds(Iterable<Offset?> points) {
  Rect? result;
  for(final p in points) {
    if(p == null || !p.dx.isFinite || !p.dy.isFinite) return null;
    final r=Rect.fromLTRB(p.dx,p.dy,p.dx,p.dy);
    result=result==null?r:result.expandToInclude(r);
  }
  return result;
}

Rect photoCropForSymbol(PipeTrace part, int width,int height) {
  final symbol = Rect.fromPoints(Offset(part.x1,part.y1),Offset(part.x2,part.y2));
  final box=(part.info.evidence?.expandToInclude(symbol)??symbol).inflate(5);
  final rect=Rect.fromCenter(center:box.center,width:math.max(76,box.width*1.25),height:math.max(60,box.height*1.25));
  return Rect.fromLTRB(rect.left/width,rect.top/height,rect.right/width,rect.bottom/height)
      .intersect(const Rect.fromLTWH(0,0,1,1));
}

/// Find a readable crop in the close-up for a component already on the sheet.
/// A long tag can reach out of the photo; its hardware centre must be visible.
Rect? locateExistingPhotoPart(PipeTrace p,PidDrawing sheet,Size detail,PidPhotoRegistration map) {
  final flow=p.info.flowMark;
  final flowCrop=p.info.kind==PidKind.pipe && flow?.visible==true && flow?.evidence!=null;
  if(!canLocateOnPhoto(p.info.kind) && !flowCrop)return null;
  final pos=flowCrop?flow!.evidence!.center:Offset((p.x1+p.x2)/2,(p.y1+p.y2)/2);
  final mid=Offset(pos.dx/sheet.width,pos.dy/sheet.height);
  final centre=map.toDetail(mid);
  if(centre==null || !const Rect.fromLTWH(.018,.018,.964,.964).contains(centre))return null;
  Offset? lookup(Offset p)=>map.toDetail(Offset(p.dx/sheet.width,p.dy/sheet.height));
  final symbol=Rect.fromPoints(Offset(p.x1,p.y1),Offset(p.x2,p.y2));
  final box=flowCrop?flow!.evidence!:p.info.evidence?.expandToInclude(symbol)??symbol;
  final detailBox=_bounds(_corners(box.inflate(1.5)).map(lookup));
  if(detailBox==null || detailBox.width>.60 || detailBox.height>.60)return null;
  final frame=Rect.fromCenter(center:detailBox.center,width:math.max((flowCrop?184:84)/detail.width,detailBox.width*1.25),
    height:math.max((flowCrop?112:65)/detail.height,detailBox.height*1.25));
  final inside=frame.intersect(const Rect.fromLTWH(0,0,1,1));
  return inside.width*inside.height>=frame.width*frame.height*.78?inside:null;
}

/// Reproject the symbol, its evidence and its separate connection points.
/// The close-up alone carries no engineering connectivity between sheets.
PipeTrace? locateNewPhotoPart(PipeTrace t,PidDrawing detail,PidDrawing sheet,PidPhotoRegistration transform) {
  if(!canLocateOnPhoto(t.info.kind) || t.info.kind==PidKind.drawingMark || t.length<=0)return null;
  final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2);
  final box=t.info.evidence??Rect.fromPoints(a,b).inflate(2.5);
  final source=Rect.fromLTWH(0,0,detail.width.toDouble(),detail.height.toDouble()).deflate(1);
  if(!source.contains(box.topLeft)||!source.contains(box.bottomRight))return null;
  Offset map(Offset p) {
    final v=transform.toSheet(Offset(p.dx/detail.width,p.dy/detail.height));
    return Offset(v.dx*sheet.width,v.dy*sheet.height);
  }
  final first=map(a),last=map(b),evidence=_bounds(_corners(box).map(map));
  if(evidence==null || evidence.isEmpty || !Rect.fromLTWH(0,0,sheet.width.toDouble(),sheet.height.toDouble()).contains(evidence.center))return null;
  final data=t.info.toJson()..remove('drawingReference')..remove('pipeReference')
    ..remove('vectorKey')..remove('equipmentReference')..['from']=''..['to']=''..['route']=''
    ..['source']=PidSource.candidate.name..['box']=[evidence.left,evidence.top,evidence.right,evidence.bottom];
  final ref=t.info.equipmentReference;
  if(ref!=null && ref.fromPhoto) {
    final ports=<Map<String,dynamic>>[];
    for(final port in ref.ports) {
      if(port.onSymbol case final place?) {
        final v=map(Offset(box.left+place.x*box.width,box.top+place.y*box.height));
        ports.add({...port.json(),'position':[(v.dx-evidence.left)/evidence.width,(v.dy-evidence.top)/evidence.height],'lines':<String>[]});
      }
    }
    if(ports.isNotEmpty)data['equipmentReference']={...ref.json(),'ports':ports};
  }
  return PipeTrace(first.dx,first.dy,last.dx,last.dy,t.ink,PidInfo.read(data));
}

typedef PidLocatedPipe = ({PipeTrace part,Rect detailCrop});

/// Project only pipework supported by a readable line name, local connection
/// record or physical contact with a recognised valve, nozzle or assembly.
/// Manual edits on the main sheet stay outside this additive operation.
List<PidLocatedPipe> locatePhotoPipes(PidDrawing detail,PidDrawing sheet,PidPhotoRegistration map,List<PipeTrace> present) {
  Offset toSheet(Offset p){
    final q=map.toSheet(Offset(p.dx/detail.width,p.dy/detail.height));
    return Offset(q.dx*sheet.width,q.dy*sheet.height);
  }
  Offset? toDetail(Offset p)=>map.toDetail(Offset(p.dx/sheet.width,p.dy/sheet.height));
  final bounds=Rect.fromLTWH(0,0,sheet.width.toDouble(),sheet.height.toDouble());
  final ports=<Offset>[], shells=<Rect>[];
  for(final t in detail.traces){
    if({PidKind.valve,PidKind.evrb,PidKind.nozzle,PidKind.reducer}.contains(t.info.kind)){
      ports.addAll([Offset(t.x1,t.y1),Offset(t.x2,t.y2)]);
    }else if(t.info.evidence case final box? when t.info.equipmentReference?.fromPhoto==true){
      for(final port in t.info.equipmentReference!.ports){
        if(port.onSymbol case final at?)ports.add(Offset(box.left+at.x*box.width,box.top+at.y*box.height));
      }
    }
    if(t.info.kind==PidKind.evrb || t.info.kind==PidKind.plateExchanger){
      if(t.info.evidence case final r?)shells.add(r.deflate(2));
    }
  }
  final kept=[...present], result=<PidLocatedPipe>[];
  for(final t in detail.traces){
    if(t.info.kind!=PidKind.pipe || t.length<8)continue;
    final a=Offset(t.x1,t.y1), b=Offset(t.x2,t.y2);
    if(shells.any((r)=>r.contains((a+b)/2)))continue;
    final near=ports.any((port)=>math.min((port-a).distance,(port-b).distance)<6);
    if(!near && t.info.tag.isEmpty && t.info.from.isEmpty && t.info.to.isEmpty)continue;
    final aa=toSheet(a),bb=toSheet(b);
    if(!bounds.contains(aa)||!bounds.contains(bb)||(aa-bb).distance<3)continue;
    // Local OCR route numbers are scoped to the detail. They must not collide
    // with a line carrying the same generated number on the parent sheet.
    final info=t.info;
    final evidence=info.evidence==null?null:_bounds(_corners(info.evidence!).map(toSheet));
    final mapped=PipeTrace(aa.dx,aa.dy,bb.dx,bb.dy,t.ink,PidInfo(
        tag:info.tag,route:info.tag.isEmpty?'':info.route,dn:info.dn,dnOrigin:info.dnOrigin,
        outerDiameterMm:info.outerDiameterMm,wallMm:info.wallMm,odOrigin:info.odOrigin,wallOrigin:info.wallOrigin,
        routeConflict:info.routeConflict,odConflict:info.odConflict,wallConflict:info.wallConflict,evidence:evidence));
    for(final span in newPidPipeSpans(mapped,kept)){
      final c=toDetail(Offset(span.x1,span.y1)),d=toDetail(Offset(span.x2,span.y2));
      if(c==null || d==null)continue;
      final paper=Rect.fromPoints(Offset(c.dx*detail.width,c.dy*detail.height),Offset(d.dx*detail.width,d.dy*detail.height));
      final ref=identical(span,mapped)&&info.evidence!=null?paper.expandToInclude(info.evidence!):paper;
      final rect=Rect.fromCenter(center:ref.center,width:math.max(96,ref.width+30),height:math.max(70,ref.height+30));
      final region=Rect.fromLTRB(rect.left/detail.width,rect.top/detail.height,rect.right/detail.width,rect.bottom/detail.height)
          .intersect(const Rect.fromLTWH(0,0,1,1));
      if(region.isEmpty)continue;
      kept.add(span);
      result.add((part:span,detailCrop:region));
    }
  }
  return result;
}
