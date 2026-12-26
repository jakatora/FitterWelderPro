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

part 'pid_pipe_ends.dart';

/// Inspect a piece of the original page before recording a local direction.
class PidPipeDirectionView extends StatefulWidget {
  const PidPipeDirectionView({super.key,required this.pipe,required this.drawing,required this.crop,this.detail,this.suggest,this.turns=0,this.compareEnds=false});
  final bool compareEnds;
  final int turns;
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
  late bool compare=widget.compareEnds;
  late bool showDetail=widget.detail!=null && !widget.compareEnds;
  bool busy=false,looked=false,changed=false;
  String tr(String pl,String en)=>context.tr(pl:pl,en:en);
  Rect get frame {
    final page=Rect.fromLTWH(0,0,widget.drawing.width.toDouble(),widget.drawing.height.toDouble());
    final symbol=mark?.evidence;
    if(symbol!=null && !symbol.isEmpty)return symbol.inflate(math.max(12,symbol.longestSide*.95)).intersect(page);
    // A printed arrowhead can split a faint stroke into shorter detections.
    // Include the ends for visual review without extending the stored line.
    final axis = pipe.length > 0 ? (b - a) / pipe.length : Offset.zero;
    return Rect.fromPoints(a - axis * 24, b + axis * 24).inflate(14).intersect(page);
  }
  String name(bool dir) {
    final s=PidPipeFlowMark(.5,dir,PidFlowSource.user).direction(a,b,context.language==AppLanguage.pl,turns:widget.turns);
    return s.isEmpty?s:s[0].toUpperCase()+s.substring(1);
  }
  Future<void> find() async {
    setState(()=>busy=true);
    PidPipeFlowMark? found;
    try {found=await widget.suggest!();} catch (_) {}
    if(mounted)setState((){busy=false;looked=true;if(found!=null){mark=found;showDetail=false;compare=false;}});
  }
  @override
  Widget build(BuildContext context) {
    final pl=context.language==AppLanguage.pl;
    final area=frame, colors=Theme.of(context).colorScheme;
    final observed=mark;
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
        title:Text(tr('Kierunek na odcinku','Direction on pipe'))),
      bottomNavigationBar: SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 8),
        child: Center(heightFactor: 1, child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 664),
          child: SizedBox(width: double.infinity, child: FilledButton(
            onPressed: !changed || busy ? null : () {
              Navigator.pop(context, PidPipeFlowMark(
                  observed?.fraction ?? .5, forward ?? true,
                  forward == null ? PidFlowSource.unreadable : PidFlowSource.user,
                  evidence: observed?.evidence));
            },
            child: Text(tr('Zapisz na odcinku', 'Save on this pipe'),
                textAlign: TextAlign.center),
          )),
        )),
      )),
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:700),
        child:ListView(padding:const EdgeInsets.fromLTRB(18,14,18,24),children:[
          Text(pipe.info.label(pl),style:Theme.of(context).textTheme.titleLarge),
          if([pipe.info.from,pipe.info.to].any((s)=>s.isNotEmpty))Text(
            [pipe.info.from,pipe.info.to].where((s)=>s.isNotEmpty).toSet().join(' · '),
            style:Theme.of(context).textTheme.bodyMedium),
          if(widget.detail!=null || widget.compareEnds) Padding(padding:const EdgeInsets.symmetric(vertical:6),
            child:Wrap(spacing:8,children:[
              if (widget.compareEnds) ChoiceChip(label:Text(tr('Oba końce','Both ends')),selected:compare,
                onSelected:(_) => setState((){compare=true;showDetail=false;})),
              ChoiceChip(label:Text(tr('Wycinek arkusza','Sheet detail')),selected:!showDetail && !compare,
                onSelected:(_) => setState((){compare=false;showDetail=false;})),
              if (widget.detail!=null) ChoiceChip(label:Text(tr('Zdjęcie zbliżeniowe','Close-up photo')),selected:showDetail,
                onSelected:(_) => setState((){compare=false;showDetail=true;})),
            ])),
          const SizedBox(height:10),
          if (compare) _endsPreview()
          else Center(child:ConstrainedBox(constraints:BoxConstraints(maxWidth:math.min(600,MediaQuery.sizeOf(context).height*.40)),
            child:AspectRatio(aspectRatio:4/3,child:ClipRRect(borderRadius:BorderRadius.circular(10),
              child:ColoredBox(color:colors.surfaceContainerHighest,child:showDetail && widget.detail!=null ?
                PidSavedCloseUp(bytes:widget.detail!.$1,turns:widget.detail!.$2,focus:widget.detail!.$3) : RotatedBox(quarterTurns:widget.turns,child:LayoutBuilder(builder:(ctx,box){
                final dest=Alignment.center.inscribe(applyBoxFit(BoxFit.contain,area.size,box.biggest).destination,Offset.zero&box.biggest);
                return Center(child:widget.crop(area,dest.width,dest.height));
              }))))))),
          if(showDetail) Padding(padding:const EdgeInsets.only(top:8),
            child:Text(tr('Kierunek poniżej odnosi się do ułożenia rury na arkuszu.','The direction below follows the pipe as drawn on the sheet.'))),
          const SizedBox(height:12),
          if (!changed && observed?.source == PidFlowSource.suggestion)
            Text(
              tr('Sprawdź, czy grot wskazuje ${observed!.direction(a,b,true,turns:widget.turns)}.',
                  'Check if the arrow points ${observed.direction(a,b,false,turns:widget.turns)}.'),
              style: Theme.of(context).textTheme.titleMedium,
            )
          else if (!changed && looked)
            Text(tr('Nie znaleziono wyraźnego grotu na tym odcinku.', 'No clear arrowhead was found on this pipe.'))
          else if (!changed && widget.suggest != null && observed?.visible != true)
            Align(alignment: Alignment.centerLeft, child: TextButton.icon(
              onPressed: busy ? null : find,
              icon: const Icon(Icons.document_scanner_outlined),
              label: Text(busy ? tr('Sprawdzanie zdjęcia…', 'Checking photo…')
                  : tr('Znajdź strzałkę na rurze', 'Find an arrow on the pipe')),
            ))
          else
            Text(tr('Kierunek na schemacie','Direction on the drawing'),style:Theme.of(context).textTheme.titleMedium),
          const SizedBox(height:6),
          Wrap(spacing:8,runSpacing:6,children:[for(final dir in [false,true]) ChoiceChip(
            label:Text(name(dir)),selected:forward==dir,onSelected:busy?null:(_)=>setState((){forward=dir;changed=true;})),
            ChoiceChip(label:Text(tr('Nieustalony','Unknown')),selected:changed && forward==null || !changed && observed?.source==PidFlowSource.unreadable,
              onSelected:busy?null:(_)=>setState((){forward=null;changed=true;}))]),
          // Keep the fitted arrowhead on the source photo completely clear.
          if(forward case final bool selected)
            Padding(padding:const EdgeInsets.only(top:10),child:Row(children:[
              Container(
                width:36,height:36,
                decoration: BoxDecoration(color:colors.primary,shape:BoxShape.circle),
                child:Transform.rotate(
                  key:const Key('pid-view-flow-direction'),
                  angle:(selected ? b-a : a-b).direction + widget.turns * math.pi / 2,
                  child:Icon(Icons.arrow_forward_rounded,color:colors.onPrimary,size:26))),
              const SizedBox(width:10),
              Expanded(child:Text([
                changed ? tr('Twój wybór','Your choice') : tr('Zapisany kierunek','Saved direction'),
                name(selected),
              ].join(' · '),style:Theme.of(context).textTheme.titleMedium)),
            ])),
          Align(alignment:Alignment.centerLeft,child:TextButton.icon(icon:const Icon(Icons.my_location),
            label:Text(tr('Miejsce na całym arkuszu','Locate on full sheet')),onPressed:()=>showOwnerBoundDialog<void>(context:context,
                builder:(_)=>PidPartLocation(drawing:widget.drawing,turns:widget.turns,region:observed?.evidence??Rect.fromPoints(a,b).inflate(2),title:pipe.info.label(pl))))),
          if(!changed && observed?.source==PidFlowSource.drawing) Text(tr('Kierunek sprawdzono na oznaczeniu z rysunku.','Direction verified from the drawing mark.')),

        ]))))));
  }
}
