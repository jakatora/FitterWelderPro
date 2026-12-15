import '../../widgets/workshop_app_bar.dart';
import '../../widgets/account_session_popup.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_connection_view.dart' show PidConnectionMap, PidPathModel;
import 'pid_info.dart';
import 'pid_location.dart';
import 'pid_mesh.dart';
import 'pid_photo_path.dart';
import 'pid_reader.dart';

class PidPhotoPathView extends StatefulWidget {
  const PidPhotoPathView({super.key,required this.initial,required this.drawing,required this.parts,
    required this.industry,required this.radius,required this.bores,required this.turns, this.allowModel = true});
  final bool allowModel;
  final PipeTrace initial;
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final PidIndustry industry;
  final double radius;
  final PidBoreScale bores;
  final int turns;
  @override
  State<PidPhotoPathView> createState()=>_PidPhotoPathViewState();
}

class _PidPhotoPathViewState extends State<PidPhotoPathView> {
  late final path=PidPhotoPath.trace(widget.initial,widget.parts);
  late final pins=[for(final e in path.ends)
    e.component ?? PipeTrace(e.position.dx,e.position.dy,e.position.dx,e.position.dy,TraceInk.symbol,
        PidInfo(kind:PidKind.drawingMark,evidence:Rect.fromCircle(center:e.position,radius:2)))];
  late final owners = <PipeTrace>{
    for(final end in path.ends)
      if(end.component case final port? when port.info.kind==PidKind.nozzle && !port.info.needsReview && port.info.to.isNotEmpty)
        ..._owner(port),
  };
  Iterable<PipeTrace> _owner(PipeTrace port) {
    final found=widget.parts.where((p)=>p.info.tag==port.info.to && !p.info.needsReview &&
        industrialFamilies.containsKey(p.info.kind) && p.info.evidence!=null).toList();
    return found.length==1?found:const [];
  }
  late final frame = PidPhotoPath.bounds([...path.strokes,...pins,...owners],Size(widget.drawing.width.toDouble(),widget.drawing.height.toDouble()));
  late final mesh=PipeMesh({...path.strokes,...path.ends.map((e)=>e.component).nonNulls,...owners}.toList(),
      industry:widget.industry,referenceRadius:widget.radius,boreScale:widget.bores);
  bool model=false;
  int? selected;
  String tr(String pl,String en)=>context.tr(pl:pl,en:en);
  bool get pl=>context.language==AppLanguage.pl;
  String endName(PidPhotoEnd e) {
    final part=e.component;
    if (part == null) {
      return e.junction ? tr('Połączenie do sprawdzenia','Junction to verify') :
          tr('Koniec odczytanego odcinka','End of traced pipe');
    }
    final info=part.info;
    if(info.kind==PidKind.nozzle)return '${info.noun(pl)} ${[info.to,info.tag].where((s)=>s.isNotEmpty).join(' / ')}';
    return [
      info.noun(pl),
      if (info.tag.isNotEmpty) info.tag
      else if (!info.routeConflict && info.route.isNotEmpty) info.routeLabel(pl),
    ].join(' ');
  }
  String breakDescription(PidPathBreak reason) => switch (reason) {
    PidPathBreak.fluid => tr('Różne kody medium', 'Different fluid codes'),
    PidPathBreak.diameter => tr('Zmiana DN bez potwierdzonej redukcji', 'DN changes without a confirmed reducer'),
    PidPathBreak.route => tr('Inny numer linii', 'Different line number'),
    PidPathBreak.missing => tr('Brakuje danych na jednym z odcinków', 'Line data missing on one section'),
    PidPathBreak.conflict => tr('Sprzeczne oznaczenia', 'Conflicting labels'),
    PidPathBreak.review => tr('Niepotwierdzony odcinek', 'Unverified section'),
    PidPathBreak.colour => tr('Zmiana koloru bez potwierdzenia linii', 'Colour changes without line confirmation'),
  };

  String describe(PipeTrace p){
    final i=pins.indexOf(p);
    return i>=0?endName(path.ends[i]):p.info.label(pl);
  }
  void pick(PipeTrace p){
    final i=pins.indexOf(p);
    if(i>=0)setState(()=>selected=i);
  }

  String? arrowAt(PidPhotoEnd end) {
    final t=end.last, mark=t.info.flowMark;
    if(mark==null || !mark.visible)return null;
    final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2);
    final first=(end.position-a).distance<(end.position-b).distance;
    return mark.forward!=first ? tr('Strzałka w stronę tego punktu','Arrow toward this point') :
        tr('Strzałka od tego punktu','Arrow away from this point');
  }

  @override
  Widget build(BuildContext context) {
    final i=selected,end=i==null?null:path.ends[i],current=i==null?widget.initial:pins[i];
    final marks=path.strokes.where((p)=>p.info.flowMark?.visible==true).length;
    final info = widget.initial.info;
    final verified = path.strokes.every((p) => !p.info.needsReview &&
        p.info.route.isNotEmpty && !p.info.localRoute &&
        !RegExp(r'^L-\d+$').hasMatch(p.info.route));
    final title = [
      info.noun(pl),
      if (!info.routeConflict)
        info.tag.isNotEmpty ? info.tag : info.routeLabel(pl),
      if (info.dn.isNotEmpty && info.dnOrigin != 'conflict') 'DN ${info.dn}',
    ].where((s) => s.isNotEmpty).join(' ');
    final map=model?PidPathModel(startInPerspective:true,mesh:mesh,pins:pins,current:current,frame:frame,turns:widget.turns,pl:pl,select:pick):
        PidConnectionMap(drawing:widget.drawing,turns:widget.turns,current:current,parts:pins,strokes:path.strokes,
            arrows:const [],emphasized:end==null?const []:path.to(end),frame:frame,go:pick,name:describe);
    final list=ListView(padding:const EdgeInsets.fromLTRB(16,16,16,20),children:[
      Text(title,style:Theme.of(context).textTheme.titleLarge),
      if (info.pipeFluidCode.isNotEmpty)
        Text('${tr('Kod medium', 'Fluid code')} · ${info.pipeFluidCode} (DEXPI)'),
      if (marks == 0)
        Text(tr('Kierunek do sprawdzenia na rysunku.', 'Check the direction on the drawing.')),
      const SizedBox(height:4),
      Text(tr('Odcinki rur · ${path.strokes.length}    Strzałki · $marks','Pipe sections · ${path.strokes.length}    Arrows · $marks')),
      if(!verified)Padding(padding:const EdgeInsets.only(top:6),child:Text(
          tr('Przebieg odczytany ze zdjęcia. Porównaj zaznaczenie z linią na papierze.',
             'Path read from the photo. Check the highlight against the printed line.'))),
      const SizedBox(height:14),
      if(path.ends.isEmpty)Text(tr('W obrębie tego przebiegu nie wskazano osobnego zakończenia.','No separate end was identified on this path.')),
      for(final (n,e) in path.ends.indexed) ...[
        ListTile(
        key:ValueKey('photo-path-end-$n'),selected:i==n,
        contentPadding:const EdgeInsets.symmetric(horizontal:6),
        leading:CircleAvatar(radius:14,child:Text('${n+1}')),title:Text(endName(e)),
        subtitle:Text([
          if(e.component?.info.dn.isNotEmpty==true && e.component!.info.dnOrigin!='conflict')'DN ${e.component!.info.dn}',
          if(arrowAt(e) case final text?)text,
          if(e.component==null && !e.junction)tr('Dalszy przebieg do ustalenia','Further route unknown'),
          if(e.reason case final reason?) breakDescription(reason)
          else if(e.junction)tr('Porównaj odgałęzienia na rysunku','Check the branches on the drawing')
        ].join(' · ')),trailing:Icon(i==n?Icons.my_location:Icons.chevron_right),
        onTap:()=>setState(()=>selected=n)),
      if(i == n && end!=null)...[
        const Divider(),
        if(end.component!=null) FilledButton.tonalIcon(key:const ValueKey('photo-path-open-part'),
          onPressed:()=>Navigator.pop(context,end.component),icon:const Icon(Icons.info_outline),
          label:Text(tr('Otwórz kartę elementu','Open component card'))),
        TextButton.icon(onPressed:()=>showOwnerBoundDialog<void>(context:context,builder:(_)=>PidPartLocation(drawing:widget.drawing,
            region:end.component?.info.evidence??Rect.fromCircle(center:end.position,radius:4),title:endName(end))),
          icon:const Icon(Icons.my_location),label:Text(tr('Miejsce na całym arkuszu','Locate on full sheet')))
      ],
      ]
    ]);
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
      title:Text(tr('Przebieg rury','Pipe path')),actions:[
        if (widget.allowModel) TextButton.icon(key:const ValueKey('photo-path-mode'),onPressed:()=>setState(()=>model=!model),
            icon:Icon(model?Icons.map_outlined:Icons.view_in_ar_outlined),label:Text(model?tr('Rysunek','Drawing'):'3D'))]),
      body:SafeArea(child:LayoutBuilder(builder:(ctx,box){
        if(box.maxWidth >= 720 && box.maxWidth > box.maxHeight || box.maxWidth>=550 && box.maxHeight<430){
          return Row(children:[Expanded(child:map),SizedBox(width:math.min(356,box.maxWidth*.42),child:list)]);
        }
        return Column(children:[SizedBox(height:math.min(box.maxWidth*.75,box.maxHeight*.48),child:map),Expanded(child:list)]);
      }))));
  }
}
