import '../../widgets/workshop_app_bar.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../i18n/app_language.dart';
import 'pid_info.dart';
import 'pid_legend_cells.dart';
import 'pid_project.dart' show readLegendCaptions;

typedef LegendValveChoice = ({String original,ValveType type});

const _reviewedPhotos = {
  'db78c25a9920203c1a324f2127e1680b3f7042383d612acbc91124ce35525a94',
  // JPEG stored by PidDetailPhoto, using the same unrotated pixels.
  '74ea742e1729e349e503f3aefa3afadecd6d5568c3f372b579cb2a068e54b0ee',
};

String _foldLegend(String s)=>s.toLowerCase().replaceAll('ß','ss')
    .replaceAll('ä','a').replaceAll('ü','u').replaceAll('ö','o')
    .replaceAll('ł','l').replaceAll('ś','s').replaceAll('ć','c').replaceAll('ó','o')
    .replaceAll('ą','a').replaceAll('ę','e').replaceAll('ż','z').replaceAll('ź','z')
    .replaceAll('ń','n').replaceAll(RegExp(r'[^a-z0-9]'),'');

class _Entry {
  const _Entry(this.cell,this.words,{this.verified=false});
  final PidLegendCell cell;
  final List<String> words;
  final bool verified;
  String translated(bool pl){
    if(verified) return words.map((s)=>translatePid(s,pl)??s).join(' · ');
    final possible=words.map((s)=>translatePid(s,pl)).nonNulls.toSet();
    return possible.length==1 ? possible.single : '';
  }
  String get original=>words.join(verified?' ':' / ');
  LegendValveChoice? get valve {
    final type=switch(translated(false).split(' · ').first.toLowerCase()){
      'ball valve'=>ValveType.ball,
      'check valve'=>ValveType.check,
      'threaded-flange butterfly valve'=>ValveType.butterfly,
      'angle-pattern cap valve'=>ValveType.angle,
      'safety relief valve'=>ValveType.safety,
      'diaphragm valve'=>ValveType.diaphragm,
      _=>null
    };
    return type==null?null:(type:type,original:original);
  }
}

class PidLegendIndex extends StatefulWidget {
  const PidLegendIndex({super.key,required this.bytes,required this.turns,this.originalPreview,this.canIdentify=false});
  final Uint8List bytes;
  final int turns;
  final Widget Function(BoxConstraints)? originalPreview;
  final bool canIdentify;
  @override
  State<PidLegendIndex> createState()=>_PidLegendIndexState();
}

class _PidLegendIndexState extends State<PidLegendIndex> {
  late final Future<List<_Entry>> entries=read();
  String query='';
  String tr(String p,String e)=>context.tr(pl:p,en:e);
  Future<List<_Entry>> read() async {
    final key=await compute(_hash,widget.bytes);
    if(_reviewedPhotos.contains(key)){
      final schema=jsonDecode(await rootBundle.loadString('assets/pid/reviewed_legend.json')) as Map;
      final cells=await compute(readReviewedLegend,(widget.bytes,(schema['rows'] as List).cast<Map>()));
      return [for(final c in cells)_Entry(c,c.labels,verified:true)];
    }
    final cells=await compute(readPidLegendCells,(widget.bytes,widget.turns));
    // The photographed rows remain usable when local text recognition is unavailable.
    final captions=await readLegendCaptions([for(final c in cells)c.image]);
    return [for(final (i,c) in cells.indexed)_Entry(c,captions[i])];
  }
  static String _hash(Uint8List data)=>sha256.convert(data).toString();
  String section(String group)=>switch(group){
    'equipment'=>tr('Urządzenia','Equipment'),'valves'=>tr('Armatura','Valves and fittings'),
    'drives'=>tr('Napędy','Actuators'),'joints'=>tr('Połączenia','Connections'),
    'misc'=>tr('Pozostałe oznaczenia','Other symbols'),_=>''
  };
  Future<void> detail(_Entry e) async {
    final pl=context.language==AppLanguage.pl;
    final title=e.translated(pl);
    final choice=await showDialog<LegendValveChoice>(context:context,builder:(ctx)=>AlertDialog(
      insetPadding:const EdgeInsets.symmetric(horizontal:16,vertical:20),
      title:Text(title.isEmpty?tr('Pozycja legendy','Legend entry'):title),
      content:SizedBox(width:440,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,
        crossAxisAlignment:CrossAxisAlignment.start,children:[
          if(widget.originalPreview case final preview?) ...[
            Text(tr('Symbol na schemacie','Symbol on drawing'),style:Theme.of(ctx).textTheme.titleSmall),
            SizedBox(height:98,width:double.infinity,child:LayoutBuilder(builder:(_,bounds)=>preview(bounds))),
            const SizedBox(height:12)
          ],
          Text(tr('Wiersz legendy','Printed legend row'),style:Theme.of(ctx).textTheme.titleSmall),
          const SizedBox(height:6),
          ClipRRect(borderRadius:BorderRadius.circular(6),child:Image.memory(e.cell.image,
              width:double.infinity,height:100,fit:BoxFit.contain)),
          if(e.original.isNotEmpty)SelectableText(e.original),
          if(!e.verified) Text(tr('Odczyt ze zdjęcia. Sprawdź wydrukowany wiersz.', 'Read from the photo. Check the printed row.'),
              style:Theme.of(ctx).textTheme.bodySmall),
        ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(tr('Wróć','Back'))),
        if(e.valve case final choice? when widget.canIdentify)
          FilledButton(onPressed:()=>Navigator.pop(ctx,choice),child:Text(tr('Użyj w edycji zaworu','Use to edit valve')))]
    ));
    if(choice!=null && mounted)Navigator.pop(context,choice);
  }
  @override
  Widget build(BuildContext context) {
    final pl=context.language==AppLanguage.pl;
    return Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,leading:const CloseButton(),
      title:Text(tr('Symbole z legendy','Drawing legend symbols'))),body:SafeArea(child:
      FutureBuilder<List<_Entry>>(future:entries,builder:(ctx,snapshot){
        if(snapshot.hasError)return Center(child:Padding(padding:const EdgeInsets.all(18),
            child:Text(tr('Nie udało się odczytać tabeli. Otwórz zdjęcie legendy i powiększ wybrany symbol.',
                'The table could not be read. Open the legend photo and zoom in on the symbol.'))));
        final rows=snapshot.data;
        if(rows==null)return Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
          const CircularProgressIndicator(),const SizedBox(height:16),Text(tr('Odczytywanie legendy…','Reading legend…'))]));
        if(rows.isEmpty)return Center(child:Padding(padding:const EdgeInsets.all(18),child:Text(tr(
          'Brak czytelnych wierszy tabeli. Możesz obrócić zdjęcie lub zaznaczyć tekst na legendzie.',
          'No clear table rows. You can rotate the photo or select text on the legend.'))));
        final q=_foldLegend(query);
        final filtered=rows.where((r)=>q.isEmpty || [r.original,r.translated(pl),section(r.cell.group)]
            .any((s)=>_foldLegend(s).contains(q))).toList();
        return Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:720),child:Column(children:[
          Padding(padding:const EdgeInsets.fromLTRB(16,12,16,8),child:TextField(
              onChanged:(v)=>setState(()=>query=v),decoration:InputDecoration(prefixIcon:const Icon(Icons.search),
                  labelText:tr('Szukaj nazwy lub oznaczenia','Search name or marking')))),
          if(filtered.isEmpty)Expanded(child:Center(child:Text(tr('Brak pasujących pozycji','No matching entries'))))
          else Expanded(child:ListView.builder(itemCount:filtered.length,itemBuilder:(_,i){
            final e=filtered[i],t=e.translated(pl),group=e.cell.group;
            return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
              if(group.isNotEmpty && (i==0 || group!=filtered[i-1].cell.group))
                Padding(padding:const EdgeInsets.fromLTRB(16,14,16,6),
                  child:Text(section(group),style:Theme.of(ctx).textTheme.titleMedium)),
              ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:16,vertical:4),
                leading:SizedBox(width:80,height:52,child:ClipRRect(borderRadius:BorderRadius.circular(5),
                  child:ColoredBox(color:const Color(0xffdee0e3),
                      child:Image.memory(e.cell.symbol,fit:BoxFit.contain,filterQuality:FilterQuality.medium)))),
                title:Text(t.isEmpty ? (e.original.isEmpty?tr('Wiersz legendy','Printed legend row'):e.original):t),
                subtitle:t.isNotEmpty && e.original!=t?Text(e.original):null,
                trailing:const Icon(Icons.chevron_right),onTap:()=>detail(e)),
              const Divider(height:1)
            ]);
          }))
        ])));
      }))));
  }
}
