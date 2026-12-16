import '../../widgets/workshop_app_bar.dart';
import '../../widgets/account_session_popup.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'pid_detail_photo.dart' show PidSavedCloseUp;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_reader.dart';
import 'pid_location.dart';
import 'pid_viewport.dart' show drawPidFlowArrow;

/// Inspect a piece of the original page before recording a local direction.
class PidPipeDirectionView extends StatefulWidget {
  const PidPipeDirectionView({super.key,required this.pipe,required this.drawing,required this.crop,this.detail,this.suggest});
  final (Uint8List,int,Rect?)? detail;
  final PipeTrace pipe;
  final PidDrawing drawing;
  final Widget Function(Rect,double,double) crop;
  final Future<PidPipeFlowMark?> Function()? suggest;
  @override
  State<PidPipeDirectionView> createState()=>_PidPipeDirectionViewState();
}
class _PidPipeDirectionViewState extends State<PidPipeDirectionView> {
  late final pipe=widget.pipe;
  late final a=Offset(pipe.x1,pipe.y1),b=Offset(pipe.x2,pipe.y2);
  late var mark=pipe.info.flowMark;
  late bool? forward=mark?.visible==true?mark!.forward:null;
  late bool showDetail=widget.detail!=null;
  bool overlay=true,busy=false,looked=false,changed=false;
  String tr(String pl,String en)=>context.tr(pl:pl,en:en);
  Rect get frame {
    final page=Rect.fromLTWH(0,0,widget.drawing.width.toDouble(),widget.drawing.height.toDouble());
    final symbol=mark?.evidence;
    if(symbol!=null && !symbol.isEmpty)return symbol.inflate(math.max(12,symbol.longestSide*.95)).intersect(page);
    return Rect.fromPoints(a,b).inflate(math.max(8,math.min(30,pipe.length*.2))).intersect(page);
  }
  String name(bool dir) {
    final s=PidPipeFlowMark(.5,dir,PidFlowSource.user).direction(a,b,context.language==AppLanguage.pl);
    return s.isEmpty?s:s[0].toUpperCase()+s.substring(1);
  }
  Future<void> find() async {
    setState(()=>busy=true);
    PidPipeFlowMark? found;
    try {found=await widget.suggest!();} catch (_) {}
    if(mounted)setState((){busy=false;looked=true;if(found!=null){mark=found;overlay=false;}});
  }
  @override
  Widget build(BuildContext context) {
    final pl=context.language==AppLanguage.pl;
    final area=frame, colors=Theme.of(context).colorScheme;
    final observed=mark;
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
        title:Text(tr('Kierunek na odcinku','Direction on pipe'))),
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:700),
        child:ListView(padding:const EdgeInsets.fromLTRB(18,14,18,24),children:[
          Text(pipe.info.label(pl),style:Theme.of(context).textTheme.titleLarge),
          if([pipe.info.from,pipe.info.to].any((s)=>s.isNotEmpty))Text(
            [pipe.info.from,pipe.info.to].where((s)=>s.isNotEmpty).toSet().join(' · '),
            style:Theme.of(context).textTheme.bodyMedium),
          if(widget.detail!=null) Padding(padding:const EdgeInsets.symmetric(vertical:6),
            child:Wrap(spacing:8,children:[
              ChoiceChip(label:Text(tr('Wycinek arkusza','Sheet detail')),selected:!showDetail,onSelected:(_)=>setState(()=>showDetail=false)),
              ChoiceChip(label:Text(tr('Zdjęcie zbliżeniowe','Close-up photo')),selected:showDetail,onSelected:(_)=>setState(()=>showDetail=true)),
            ])),
          const SizedBox(height:10),
          Center(child:ConstrainedBox(constraints:BoxConstraints(maxWidth:math.min(640,MediaQuery.sizeOf(context).height*.64)),
            child:AspectRatio(aspectRatio:4/3,child:ClipRRect(borderRadius:BorderRadius.circular(10),
              child:ColoredBox(color:colors.surfaceContainerHighest,child:showDetail && widget.detail!=null ?
                PidSavedCloseUp(bytes:widget.detail!.$1,turns:widget.detail!.$2,focus:widget.detail!.$3) : LayoutBuilder(builder:(ctx,box){
                final dest=Alignment.center.inscribe(applyBoxFit(BoxFit.contain,area.size,box.biggest).destination,Offset.zero&box.biggest);
                return Stack(children:[
                  Positioned.fromRect(rect:dest,child:widget.crop(area,dest.width,dest.height)),
                  if(overlay && forward!=null) Positioned.fill(child:IgnorePointer(child:CustomPaint(
                    painter:_DirectionPreview(area,dest,observed?.position(a,b)??(a+b)/2,(forward! ? b-a : a-b)/pipe.length))))
                ]);
              })))))),
          if(showDetail) Padding(padding:const EdgeInsets.only(top:8),
            child:Text(tr('Kierunek poniżej odnosi się do ułożenia rury na arkuszu.','The direction below follows the pipe as drawn on the sheet.'))),
          if(!showDetail && forward!=null) Align(alignment:Alignment.centerLeft,child:TextButton.icon(
            icon:Icon(overlay?Icons.visibility_off_outlined:Icons.visibility_outlined),
            label:Text(overlay?tr('Pokaż sam oryginał','Show original only'):tr('Pokaż wybrany kierunek','Show selected direction')),
            onPressed:()=>setState(()=>overlay=!overlay))),
          Align(alignment:Alignment.centerLeft,child:TextButton.icon(icon:const Icon(Icons.my_location),
            label:Text(tr('Miejsce na całym arkuszu','Locate on full sheet')),onPressed:()=>showOwnerBoundDialog<void>(context:context,
                builder:(_)=>PidPartLocation(drawing:widget.drawing,region:observed?.evidence??Rect.fromPoints(a,b).inflate(2),title:pipe.info.label(pl))))),
          if(observed?.source==PidFlowSource.drawing) Text(tr('Kierunek sprawdzono na oznaczeniu z rysunku.','Direction verified from the drawing mark.')),
          if(observed?.source==PidFlowSource.suggestion) Text(tr('Odczyt ze zdjęcia sugeruje kierunek ${observed!.direction(a,b,true)}. Sprawdź grot i wybierz kierunek.', 'The photo suggests flow ${observed.direction(a,b,false)}. Check the arrowhead and choose a direction.')),
          if(widget.suggest!=null && observed?.visible!=true && !looked)
            Align(alignment:Alignment.centerLeft,child:TextButton.icon(
              onPressed:busy?null:find,icon:const Icon(Icons.document_scanner_outlined),
              label:Text(busy?tr('Sprawdzanie zdjęcia…','Checking photo…'):tr('Znajdź strzałkę na rurze','Find an arrow on the pipe')))),
          if(looked && mark?.source!=PidFlowSource.suggestion)Text(tr('Nie znaleziono wyraźnego grotu na tym odcinku.','No clear arrowhead was found on this pipe.')),
          const SizedBox(height:12),
          Text(tr('Kierunek widoczny na schemacie','Direction visible on the drawing'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:6),
          Wrap(spacing:8,runSpacing:6,children:[for(final dir in [false,true]) ChoiceChip(
            label:Text(name(dir)),selected:forward==dir,onSelected:busy?null:(_)=>setState((){forward=dir;overlay=true;changed=true;})),
            ChoiceChip(label:Text(tr('Nieustalony','Unknown')),selected:changed && forward==null || !changed && observed?.source==PidFlowSource.unreadable,
              onSelected:busy?null:(_)=>setState((){forward=null;changed=true;}))]),
          const SizedBox(height:12),
          Align(alignment:Alignment.centerLeft,child:FilledButton(onPressed:!changed||busy?null:(){
            Navigator.pop(context,PidPipeFlowMark(observed?.fraction??.5,forward??true,forward==null?PidFlowSource.unreadable:PidFlowSource.user,
              evidence:observed?.evidence));
          },child:Text(tr('Zapisz na odcinku','Save on this pipe'))))
        ]))))));
  }
}

class _DirectionPreview extends CustomPainter {
  const _DirectionPreview(this.frame,this.fitted,this.position,this.axis);
  final Rect frame,fitted;
  final Offset position,axis;
  @override
  void paint(Canvas canvas,Size size) {
    final p=Offset(fitted.left+(position.dx-frame.left)*fitted.width/frame.width,
        fitted.top+(position.dy-frame.top)*fitted.height/frame.height);
    final normal=Offset(-axis.dy,axis.dx);
    // Keep the annotation off the actual printed arrowhead.
    final offsetPoint=p+normal*12;
    drawPidFlowArrow(canvas,offsetPoint-axis*8,offsetPoint+axis*8,const Color(0xffffad42),const Color(0xff242121),sourceMark:true);
  }
  @override
  bool shouldRepaint(_DirectionPreview old)=>frame!=old.frame || fitted!=old.fitted || position!=old.position || axis!=old.axis;
}
