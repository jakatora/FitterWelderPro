import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_engineering_data.dart';
import 'pid_location.dart';
import 'pid_reader.dart';
import 'pid_info.dart';

List<PidPortReference> photographedPorts(PipeTrace t) {
  final known=t.info.equipmentReference?.ports.where((p)=>p.onSymbol!=null).toList();
  if(known!=null && known.isNotEmpty)return known;
  final box=t.info.evidence;
  if(t.info.kind!=PidKind.evrb || t.info.evrbTags.isEmpty || box==null || box.isEmpty || t.length<4)return [];
  final positions=[Offset(t.x1,t.y1),Offset(t.x2,t.y2)];
  if(positions.any((p)=>!box.inflate(1).contains(p)))return [];
  return [for(final (i,p) in positions.indexed)
    PidPortReference(i==0?'blockStart':'blockEnd','','',const [],
        onSymbol:(x:((p.dx-box.left)/box.width).clamp(0,1),y:((p.dy-box.top)/box.height).clamp(0,1)))];
}

PipeTrace? pipeAtPhotographedPort(PipeTrace part, PidPortReference port, List<PipeTrace> parts) {
  final box=part.info.evidence, at=port.onSymbol;
  final opposed=part.info.kind==PidKind.pump && part.info.equipmentReference?.opposedPortsOnSymbol==true ||
      part.info.kind==PidKind.evrb && part.info.evrbTags.isNotEmpty;
  if (!opposed || box==null || at==null || part.length<1) return null;
  final point=Offset(box.left+at.x*box.width,box.top+at.y*box.height);
  final middle=Offset((part.x1+part.x2)/2,(part.y1+part.y2)/2);
  final delta=point-middle;
  if (delta.distance < .5) return null;
  final axis=delta/delta.distance, matches=<PipeTrace>[];
  for(final t in parts){
    if(t.info.kind!=PidKind.pipe || t.length<2)continue;
    final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2);
    final first=(a-point).distance<(b-point).distance;
    if(((first?a:b)-point).distance>1.35)continue;
    final outward=(first?b-a:a-b)/t.length;
    if(outward.dx*axis.dx+outward.dy*axis.dy>.93)matches.add(t);
  }
  return matches.length==1?matches.single:null;
}

class PidPhotoPorts extends StatefulWidget {
  const PidPhotoPorts({super.key,required this.part,required this.drawing, this.parts=const [],required this.crop});
  final PipeTrace part;
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final Widget Function(Rect region,double width,double height) crop;
  @override
  State<PidPhotoPorts> createState()=>_PidPhotoPortsState();
}

class _PidPhotoPortsState extends State<PidPhotoPorts> {
  int selected=0;
  String tr(String p,String e)=>context.tr(pl:p,en:e);
  late final box=widget.part.info.evidence!;
  late final ports=photographedPorts(widget.part)
    ..sort((a,b){
      final x=a.onSymbol!,y=b.onSymbol!;
      if((x.y<.5)!=(y.y<.5))return x.y<y.y?-1:1;
      return x.x.compareTo(y.x);
    });
  Offset sourcePoint(PidPortReference port){
    final xy=port.onSymbol!;
    return Offset(box.left+xy.x*box.width,box.top+xy.y*box.height);
  }
  Future<void> onSheet() async{
    final port=ports[selected],p=sourcePoint(port);
    await showDialog<void>(context:context,builder:(_)=>PidPartLocation(drawing:widget.drawing,
        region:Rect.fromCenter(center:p,width:10,height:10),title:port.location(context.language==AppLanguage.pl), zoomOnOpen:true));
  }
  @override
  Widget build(BuildContext context){
    final pl=context.language==AppLanguage.pl;
    final bounds=Rect.fromLTWH(0,0,widget.drawing.width.toDouble(),widget.drawing.height.toDouble());
    final area=box.inflate(math.max(14,box.shortestSide*.9)).intersect(bounds);
    final colors=Theme.of(context).colorScheme;
    final pipe=pipeAtPhotographedPort(widget.part,ports[selected],widget.parts);
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
        title:Text(tr('Przyłącza na schemacie','Connections on drawing'))),
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:780),
        child:ListView(padding:const EdgeInsets.all(16),children:[
          Text(widget.part.info.label(pl),style:Theme.of(context).textTheme.titleLarge),
          const SizedBox(height:12),
          Center(child:ConstrainedBox(constraints:BoxConstraints(maxWidth:math.min(680,MediaQuery.sizeOf(context).height*.69)),
            child:AspectRatio(aspectRatio:4/3,child:ClipRRect(borderRadius:BorderRadius.circular(10),
              child:ColoredBox(color:colors.surfaceContainerHighest,child:LayoutBuilder(builder:(_,constraints){
                final fit=applyBoxFit(BoxFit.contain,area.size,constraints.biggest).destination;
                final left=(constraints.maxWidth-fit.width)/2, top=(constraints.maxHeight-fit.height)/2;
                return Stack(children:[
                  Positioned(left:left,top:top,width:fit.width,height:fit.height,child:widget.crop(area,fit.width,fit.height)),
                  for(final (i,port) in ports.indexed)Builder(builder:(_){
                    final p=sourcePoint(port);
                    final x=left+(p.dx-area.left)*fit.width/area.width, y=top+(p.dy-area.top)*fit.height/area.height;
                    final side=i==selected?20.0:12.0;
                    final ring=Container(width:side,height:side,padding:const EdgeInsets.all(.8),
                        decoration:BoxDecoration(shape:BoxShape.circle,border:Border.all(color:Colors.black87,width:1.2)),
                        child:DecoratedBox(decoration:BoxDecoration(shape:BoxShape.circle,
                            border:Border.all(width:i==selected?3:2,color:i==selected?const Color(0xffffac4a):Colors.white))));
                    return Positioned(left:x-18,top:y-18,width:36,height:36,child:Semantics(button:true,
                        label:port.location(pl),selected:i==selected,child:GestureDetector(
                        behavior:HitTestBehavior.opaque,onTap:()=>setState(()=>selected=i),child:Center(child:ring))));
                  })
                ]);
              })))))),
          const SizedBox(height:12),
          Wrap(spacing:8,runSpacing:5,children:[for(final (i,p) in ports.indexed)ChoiceChip(
              label:Text(p.location(pl)),selected:i==selected,onSelected:(_)=>setState(()=>selected=i))]),
          const SizedBox(height:12),
          if(pipe!=null) ...[
            Text([tr('Rura przy wybranym przyłączu','Pipe at selected connection'),
              if(pipe.info.route.isNotEmpty)pipe.info.routeLabel(pl),
              pipe.info.dn.isNotEmpty?'DN ${pipe.info.dn}':tr('średnica do odczytania','size to verify')].join(' · ')),
            Align(alignment:Alignment.centerLeft,child:FilledButton.tonalIcon(
                key:const ValueKey('pump-port-follow-pipe'),icon:const Icon(Icons.route_outlined),
                onPressed:()=>Navigator.pop(context,pipe),label:Text(tr('Prześledź tę rurę','Follow this pipe'))))
          ] else Text(tr('Położenie przyłącza na zdjęciu. Oznaczenie i kierunek przepływu wymagają odczytu z rysunku.',
              'Connection location on the photo. Check the drawing for its tag and flow direction.')),
          const SizedBox(height:8),Align(alignment:Alignment.centerLeft,child:OutlinedButton.icon(
              onPressed:onSheet,icon:const Icon(Icons.my_location),label:Text(tr('Pokaż na całym arkuszu','Locate on full sheet')))),
        ]))))));
  }
}
