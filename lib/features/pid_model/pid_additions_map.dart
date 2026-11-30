import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_focus_scan.dart';
import 'pid_info.dart';
import 'pid_reader.dart';

/// Inspect each proposed addition at its original position before committing it.
class PidAdditionsMap extends StatefulWidget {
  const PidAdditionsMap({super.key,required this.drawing,required this.parts,required this.selected});
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final Set<PipeTrace> selected;
  @override
  State<PidAdditionsMap> createState()=>_PidAdditionsMapState();
}

class _PidAdditionsMapState extends State<PidAdditionsMap> {
  late final selected={...widget.selected};
  final transform=TransformationController();
  PipeTrace? active;
  Size viewport=Size.zero;
  bool ink=true;
  String tr(String pl,String en)=>context.tr(pl:pl,en:en);
  @override
  void dispose(){transform.dispose();super.dispose();}

  String describe(PipeTrace t){
    final pl=context.language==AppLanguage.pl;
    return '${t.info.label(pl)} · #${widget.parts.indexOf(t)+1}';
  }

  void zoom(Offset at) {
    final scale = transform.value.getMaxScaleOnAxis();
    final next = math.min(12.0,scale*1.8);
    if(viewport.isEmpty || next <= scale) return;
    var inside=transform.toScene(at);
    if(active case final t?){
      final fit=applyBoxFit(BoxFit.contain,Size(widget.drawing.width.toDouble(),widget.drawing.height.toDouble()),viewport).destination;
      inside=Offset((viewport.width-fit.width)/2+(t.x1+t.x2)*.5*fit.width/widget.drawing.width,
          (viewport.height-fit.height)/2+(t.y1+t.y2)*.5*fit.height/widget.drawing.height);
      at=viewport.center(Offset.zero);
    }
    transform.value=Matrix4.identity()
        ..translateByDouble((at.dx-inside.dx*next).clamp(viewport.width*(1-next),0.0),
            (at.dy-inside.dy*next).clamp(viewport.height*(1-next),0.0),0,1)
        ..scaleByDouble(next,next,next,1);
  }
  Future<void> pick(Offset point,Size size) async {
    final sx=size.width/widget.drawing.width,sy=size.height/widget.drawing.height;
    final tolerance=14/transform.value.getMaxScaleOnAxis();
    final hits=<({PipeTrace part,double distance})>[];
    for (final t in widget.parts) {
      final a=Offset(t.x1*sx,t.y1*sy),b=Offset(t.x2*sx,t.y2*sy),v=b-a;
      final d=point-a;
      final f=v.distanceSquared==0?0.0:((d.dx*v.dx+d.dy*v.dy)/v.distanceSquared).clamp(0.0,1.0);
      var distance=(point-(a+v*f)).distance;
      if(t.info.kind!=PidKind.pipe){
        final box=pidFocusBounds(t);
        if(Rect.fromLTRB(box.left*sx,box.top*sy,box.right*sx,box.bottom*sy).contains(point)){
          distance=math.min(distance,tolerance*.45);
        }
      }
      if(distance<=tolerance)hits.add((part:t,distance:distance));
    }
    if(hits.isEmpty){setState(()=>active=null);return;}
    hits.sort((a,b)=>a.distance.compareTo(b.distance));
    final nearby=hits.where((h)=>h.distance<=hits.first.distance+4/transform.value.getMaxScaleOnAxis()).toList();
    PipeTrace? part;
    if(nearby.length==1)part=nearby.single.part;
    if(nearby.length>1){
      part=await showModalBottomSheet<PipeTrace>(context:context,showDragHandle:true,builder:(ctx)=>
        SafeArea(child:ListView(shrinkWrap:true,children:[
          Padding(padding:const EdgeInsets.fromLTRB(16,0,16,8),child:Text(tr('Wybierz element w tym miejscu','Choose the item at this location'),
              style:Theme.of(ctx).textTheme.titleMedium)),
          for(final h in nearby) ListTile(title:Text(describe(h.part)),trailing:Icon(selected.contains(h.part)?Icons.check_box:Icons.check_box_outline_blank),
              onTap:()=>Navigator.pop(ctx,h.part)),
        ])));
      if(!mounted || part==null)return;
    }
    setState(()=>active=part);
  }

  @override
  Widget build(BuildContext context){
    final t=active;
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
      title:Text(tr('Propozycje na arkuszu','Suggestions on sheet'),maxLines:1,overflow:TextOverflow.ellipsis),
      actions:[IconButton(tooltip:ink?tr('Pokaż sam oryginał','Show original only'):tr('Pokaż propozycje','Show suggestions'),
        icon:Icon(ink?Icons.layers:Icons.layers_outlined),onPressed:()=>setState(()=>ink=!ink)),
        IconButton(tooltip:tr('Powiększ arkusz','Zoom in'),icon:const Icon(Icons.zoom_in),onPressed:()=>zoom(viewport.center(Offset.zero))),
        IconButton(tooltip:tr('Cały arkusz','Fit sheet'),icon:const Icon(Icons.fit_screen),onPressed:()=>transform.value=Matrix4.identity())]),
      body:SafeArea(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Expanded(child:ColoredBox(color:const Color(0xff111b26),child:LayoutBuilder(builder:(ctx,box){
          viewport=box.biggest;
          final source=Size(widget.drawing.width.toDouble(),widget.drawing.height.toDouble());
          final fit=applyBoxFit(BoxFit.contain,source,box.biggest).destination;
          return ClipRect(child:InteractiveViewer(transformationController:transform,maxScale:12,
            child:Center(child:SizedBox.fromSize(size:fit,child:GestureDetector(key: const ValueKey('addition-map-paper'),behavior:HitTestBehavior.opaque,
              onTapUp:(e)=>pick(e.localPosition,fit),
              child:Stack(fit:StackFit.expand,children:[
                Image.memory(widget.drawing.displayImage,fit:BoxFit.fill,filterQuality:FilterQuality.high),
                if(ink) IgnorePointer(child:CustomPaint(painter:_Proposals(widget.parts,Set.of(selected),active,source)))
              ]))))));
        }))),
        Padding(padding:const EdgeInsets.fromLTRB(16,10,16,4),child:Text(t==null?
            tr('Dotknij rury lub części, aby sprawdzić propozycję.','Tap a pipe or part to inspect the suggestion.') :describe(t),
            style:Theme.of(context).textTheme.titleSmall)),
        Padding(padding:const EdgeInsets.fromLTRB(12,0,12,10),child:Wrap(spacing:12,runSpacing:2,
          crossAxisAlignment:WrapCrossAlignment.center,children:[
            if(t!=null) FilterChip(label:Text(tr('Do dodania','Include')),selected:selected.contains(t),
                onSelected:(v)=>setState((){if(v){selected.add(t);}else{selected.remove(t);}})),
            Text(tr('Wybrano ${selected.length} z ${widget.parts.length}', 'Selected ${selected.length} of ${widget.parts.length}')),
            FilledButton(onPressed:()=>Navigator.pop(context,selected),child:Text(tr('Zastosuj wybór','Apply selection')))
          ]))
      ]))));
  }
}

class _Proposals extends CustomPainter {
  const _Proposals(this.parts,this.selected,this.active,this.original);
  final List<PipeTrace> parts;
  final Set<PipeTrace> selected;
  final PipeTrace? active;
  final Size original;
  @override
  void paint(Canvas canvas,Size size){
    final sx=size.width/original.width,sy=size.height/original.height;
    for(final t in [...parts.where((p)=>p!=active),if(active!=null)active!]){
      final a=Offset(t.x1*sx,t.y1*sy),b=Offset(t.x2*sx,t.y2*sy);
      final chosen=selected.contains(t),focus=t==active;
      final color=chosen?const Color(0xff13e0bf):const Color(0xffffba4e);
      final box=pidFocusBounds(t);
      final rect=Rect.fromLTRB(box.left*sx,box.top*sy,box.right*sx,box.bottom*sy);
      final pen=Paint()..style=PaintingStyle.stroke..strokeCap=StrokeCap.round;
      for(final (width,shade) in [(focus?6.0:3.6,const Color(0xff182b32)),(focus?3.8:1.8,color)]){
        pen..strokeWidth=width..color=shade;
        if(t.info.kind==PidKind.pipe){canvas.drawLine(a,b,pen);}else{canvas.drawRect(rect,pen);}
      }
      if(focus)canvas.drawCircle((a+b)/2,7,pen..color=Colors.white..strokeWidth=2);
    }
  }
  @override
  bool shouldRepaint(_Proposals old)=>parts!=old.parts || active!=old.active || selected!=old.selected || original!=old.original;
}
