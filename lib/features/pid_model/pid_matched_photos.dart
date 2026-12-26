import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../../i18n/app_language.dart';
import '../../database/local_record_owner.dart';
import 'pid_detail_photo.dart' show readPickedPid;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'pid_info.dart';
import 'pid_reader.dart';
import 'pid_project.dart';
import 'pid_focus_scan.dart' show existingForFocusedPart;
import 'pid_photo_registration.dart';
import 'pid_photo_projection.dart';
import 'pid_registered_photo_view.dart';
import 'pid_additions_map.dart';

typedef PidPhotoMatch = ({int index, Rect region});
typedef PidMatchedPhoto = ({int index, Uint8List image});

(String, String)? _partKey(PidInfo info) {
  final tag = info.tag.trim().toUpperCase();
  if (tag.isEmpty || info.kind == PidKind.pipe || info.kind == PidKind.instrumentLine) return null;
  if (info.kind == PidKind.nozzle) {
    return info.to.isEmpty ? null : ('nozzle:${info.to.toUpperCase()}', tag);
  }
  final numbered = RegExp(r'(?:^| )(\d{2}\.\d{2}\.\d{2})$').firstMatch(tag);
  if (numbered != null) return ('tag', numbered[1]!);
  if (info.kind == PidKind.drawingMark || !RegExp(r'^[A-Z]{1,6}[- ]?\d+[A-Z]?$').hasMatch(tag)) {
    return null;
  }
  return ('equipmentTag', tag);
}

List<PidPhotoMatch> matchPidPhoto(List<PipeTrace> original, PidDrawing detail) {
  Map<(String, String), List<int>> index(List<PipeTrace> parts) {
    final result = <(String, String), List<int>>{};
    for (final (i, p) in parts.indexed) {
      final key = _partKey(p.info);
      if (key != null) (result[key] ??= []).add(i);
    }
    return result;
  }

  final target = index(original), source = index(detail.traces);
  final area = Rect.fromLTWH(0, 0, detail.width.toDouble(), detail.height.toDouble());
  final matches = <PidPhotoMatch>[];
  for (final entry in target.entries) {
    final available = source[entry.key];
    if (entry.value.length != 1 || available == null || available.length != 1) continue;
    final i = entry.value.single, observed = detail.traces[available.single], info = observed.info;
    final other = original[i].info;
    if (info.dn.isNotEmpty && other.dn.isNotEmpty && info.dn != other.dn) continue;
    final kinds = {other.kind, info.kind};
    if (kinds.length > 1 &&
        !kinds.contains(PidKind.drawingMark) &&
        !(kinds.contains(PidKind.equipment) && kinds.any(industrialFamilies.containsKey))) {
      continue;
    }
    final symbol =
        Rect.fromPoints(Offset(observed.x1, observed.y1), Offset(observed.x2, observed.y2));
    final box = (info.evidence?.expandToInclude(symbol) ?? symbol).inflate(8);
    final detailBox = Rect.fromCenter(
            center: box.center,
            width: math.max(100, box.width * 1.18),
            height: math.max(76, box.height * 1.18))
        .intersect(area);
    if (detailBox.isEmpty) continue;
    matches.add((
      index: i,
      region: Rect.fromLTRB(detailBox.left / area.width, detailBox.top / area.height,
          detailBox.right / area.width, detailBox.bottom / area.height)
    ));
  }
  return matches;
}

List<PidMatchedPhoto> _cutMatches((Uint8List, int, List<PidPhotoMatch>) request) {
  final source = decodePidImage(request.$1);
  final page = request.$2 == 0 ? source : img.copyRotate(source, angle: 90 * request.$2);
  final result = <PidMatchedPhoto>[];
  for (final m in request.$3) {
    final rect = m.region;
    final x = (rect.left * page.width).floor(), y = (rect.top * page.height).floor();
    final w = (rect.right * page.width).ceil() - x, h = (rect.bottom * page.height).ceil() - y;
    var crop = img.copyCrop(page, x: x, y: y, width: w, height: h);
    if (math.max(w, h) > 1200) {
      crop = img.copyResize(crop,
          width: w >= h ? 1200 : null,
          height: h > w ? 1200 : null,
          interpolation: img.Interpolation.average);
    }
    result.add((index: m.index, image: img.encodeJpg(crop, quality: 95)));
  }
  return result;
}

typedef PidPhotoReview = ({
  PidPhotoRegistration? registration, PidDrawing detail,
  List<PipeTrace> parts, List<PidMatchedPhoto> crops,
});

Future<PidPhotoReview> readPidPhotoReview(Uint8List data,PidDrawing sheet,List<PipeTrace> original) async {
  final raw=await compute(readPidDrawing,data);
  final reading=await readPidWords(data,raw);
  final q=reading?['turns'] as int? ?? 0;
  final upright=await compute(orientDrawing,(raw,q));
  final notes=((reading?['notes'] as List?)??[]).cast<Map>().map(PidNote.read).toList();
  // Start geometry in parallel with the independent symbol and text reading.
  final results=await Future.wait<Object?>([
    locatePidDetail(data,q,sheet.displayImage),
    readPidPhotographicParts(upright, notes, data, q),
  ]);
  final registration=results[0] as PidPhotoRegistration?;
  final detail=PidDrawing(upright.width,upright.height,upright.preview,results[1] as List<PipeTrace>);
  final rows=[...original], crops=<int,Rect>{};
  for(final match in matchPidPhoto(original,detail)) {
    crops[match.index]=match.region;
  }
  if(registration!=null) {
    // When a printed tag disagrees with its observed physical position, the
    // geometry identifies which detail is actually present at that location.
    crops.clear();
    for(final (i,t) in original.indexed) {
      final region=locateExistingPhotoPart(t,sheet,Size(detail.width.toDouble(),detail.height.toDouble()),registration);
      if(region!=null)crops[i]=region;
    }
    for(final t in detail.traces) {
      final mapped=locateNewPhotoPart(t,detail,sheet,registration);
      if(mapped==null)continue;
      final nearby=existingForFocusedPart(mapped,rows);
      if(nearby!=null) {
        // Prefer the observed, high resolution symbol box for the crop.
        if(nearby.info.kind==mapped.info.kind && (nearby.info.tag.isEmpty || mapped.info.tag.isEmpty || nearby.info.tag==mapped.info.tag)) {
          crops[rows.indexOf(nearby)]=photoCropForSymbol(t,detail.width,detail.height);
        }
        continue;
      }
      // A tag already present elsewhere is ambiguous and cannot be inserted twice.
      if(t.info.tag.isNotEmpty && rows.any((other)=>other.info.kind==t.info.kind && other.info.tag==t.info.tag &&
          (t.info.kind!=PidKind.nozzle || other.info.to==t.info.to))) {
        continue;
      }
      crops[rows.length]=photoCropForSymbol(t,detail.width,detail.height);
      rows.add(mapped);
    }
    for(final located in locatePhotoPipes(detail,sheet,registration,rows)){
      crops[rows.length]=located.detailCrop;
      rows.add(located.part);
    }
  }
  final cuts=await compute(_cutMatches,(data,q,[for(final e in crops.entries) (index:e.key,region:e.value)]));
  return (registration:registration,detail:detail,parts:rows,crops:cuts);
}

class PidMatchPhotos extends StatefulWidget {
  const PidMatchPhotos(
      {super.key, required this.projectId, required this.parts, required this.owner,required this.drawing,required this.onAdded});
  final String projectId;
  final PidDrawing drawing;
  final void Function(List<PipeTrace> previous,List<PipeTrace> added) onAdded;
  final List<PipeTrace> parts;
  final LocalRecordOwner owner;
  @override
  State<PidMatchPhotos> createState() => _PidMatchPhotosState();
}

class _PidMatchPhotosState extends State<PidMatchPhotos> {
  bool busy = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  Future<void> inspectCrop(BuildContext dialog, PidInfo info, Uint8List bytes, bool pl) =>
      showDialog<void>(context: dialog, builder: (ctx) => Dialog.fullscreen(
          child: Scaffold(
              appBar: workshopAppBar(context,leading: const CloseButton(), title: Text(info.label(pl),
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
              body: SafeArea(child: InteractiveViewer(
                  minScale: 1, maxScale: 8,
                  child: SizedBox.expand(child: Image.memory(bytes,
                      fit: BoxFit.contain, filterQuality: FilterQuality.high)))))));

  Future<void> open() async {
    if (busy) return;
    final sheet = widget.projectId, owner = widget.owner, before = widget.parts;
    bool current() => mounted && sheet == widget.projectId && owner.isCurrent;
    void message(String text) =>
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    setState(() => busy = true);
    try {
      final choice = await FilePicker.platform.pickFiles(
          dialogTitle: tr('Wybierz zdjęcie fragmentu arkusza', 'Choose a close-up of the sheet'),
          type: FileType.custom,
          allowedExtensions: ['png', 'jpg', 'jpeg'],
          withReadStream: true);
      if (choice == null || !current()) return;
      final review=await readPidPhotoReview(await readPickedPid(choice.files.single),widget.drawing,before);
      final parts=review.parts,matches=review.crops;
      bool isNew(PidMatchedPhoto m)=>m.index>=before.length;

      final existing = await PidStore.photoAnchors(sheet, owner);
      if (!mounted || !current()) return;
      final available =
          matches.where((m) => !existing.contains(PidStore.photoAnchor(parts[m.index]))).toList();
      if (available.isEmpty) {
        message(matches.isEmpty
            ? tr(
                'Brak jednoznacznie zgodnych oznaczeń. Zbliżenie możesz dodać bezpośrednio na karcie części.',
                'No unique matching tags. You can add a close-up directly on a part card.')
            : tr('Wszystkie dopasowane części mają już zbliżenie.',
                'All matched parts already have a close-up.'));
        return;
      }
      available.sort((a,b){
        if(isNew(a)!=isNew(b))return isNew(a)?-1:1;
        if((parts[a.index].info.kind==PidKind.pipe)!=(parts[b.index].info.kind==PidKind.pipe))return parts[a.index].info.kind==PidKind.pipe?1:-1;
        if(parts[a.index].info.kind==PidKind.evrb && parts[b.index].info.kind!=PidKind.evrb)return -1;
        if(parts[b.index].info.kind==PidKind.evrb && parts[a.index].info.kind!=PidKind.evrb)return 1;
        return a.index.compareTo(b.index);
      });
      final selected = {for (final m in available) if(!isNew(m)) m.index};
      final pl = context.language == AppLanguage.pl;
      final newItems=[for(final m in available)if(isNew(m))parts[m.index]];
      final newPipes=[for(final m in available)if(isNew(m) && parts[m.index].info.kind==PidKind.pipe)m];
      Widget row(BuildContext ctx, StateSetter refresh, PidMatchedPhoto m) =>
ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    key: ValueKey('match-photo-${m.index}'),
                                    onTap: () => refresh(() {
                                      if (!selected.remove(m.index)) selected.add(m.index);
                                    }),
                                    leading: Tooltip(message: tr('Powiększ zdjęcie', 'Enlarge photo'),
                                      child: InkWell(key:ValueKey('enlarge-photo-${m.index}'),
                                        onTap: () => inspectCrop(ctx,parts[m.index].info,m.image,pl),
                                        child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 3),
                                        child: ClipRRect(
                                            borderRadius: BorderRadius.circular(5),
                                            child: SizedBox(
                                                width: MediaQuery.sizeOf(ctx).width < 500 ? 65 : 80,
                                                height: 56,
                                                child:
                                                    Image.memory(m.image, fit: BoxFit.contain)))))),
                                    title: Text(parts[m.index].info.noun(pl)),
                                    subtitle: Text([
                                      if(isNew(m)) parts[m.index].info.kind==PidKind.pipe ? tr('Nowy odcinek','New section') : tr('Nowa część','New part'),
                                      if(parts[m.index].info.tag.isNotEmpty) parts[m.index].info.tag,
                                      if (parts[m.index].info.dn.isNotEmpty)
                                        'DN ${parts[m.index].info.dn}'
                                    ].join(' · ')),
                                    trailing: Checkbox(value: selected.contains(m.index),
                                    onChanged: (v) => refresh(() {
                                          if (v == true) {
                                            selected.add(m.index);
                                          } else {
                                            selected.remove(m.index);
                                          }
                                        })));
      final save = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
              builder: (ctx, refresh) => AlertDialog(
                    insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
                    title: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(review.registration==null?tr('Dopasowane zbliżenia','Matched close-ups'):tr('Zbliżenie na arkuszu','Detail on sheet')),
                          Text(
                              tr('Wybrano ${selected.length} z ${available.length}',
                                  'Selected ${selected.length} of ${available.length}'),
                              key: const ValueKey('photo-selection-count'),
                              style: Theme.of(ctx).textTheme.bodyMedium)
                        ]),
                    content: SizedBox(
                        width: review.registration == null ? 470 : 600,
                        child: ConstrainedBox(
                            constraints:
                                BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * (review.registration == null ? .47 : .62)),
                            child: ListView(shrinkWrap: true, children: [
                              if(review.registration case final map?) Padding(padding:const EdgeInsets.only(bottom:10),
                                child:PidRegisteredPhotoView(sheet:widget.drawing,detail:review.detail,registration:map)),
                              Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Text(tr(
                                      review.registration==null ? 'Zaznacz fragmenty zdjęcia, które chcesz zapisać na kartach części.' : 'Ramka pokazuje miejsce zdjęcia na arkuszu. Zaznacz nowe części, które rozpoznajesz.',
                                      review.registration==null ? 'Select the details you want to save on the part cards.' : 'The outline locates the photo on the sheet. Select the new parts you recognize.'))),
                              if(newItems.isNotEmpty && review.registration!=null)
                                Align(alignment:Alignment.centerLeft,child:TextButton.icon(
                                  icon:const Icon(Icons.map_outlined),
                                  label:Text(tr('Sprawdź nowe elementy na rysunku','Check new items on the drawing')),
                                  onPressed:()async{
                                    final choice=await showDialog<Set<PipeTrace>>(context:ctx,builder:(_)=>PidAdditionsMap(
                                      drawing:widget.drawing,parts:newItems,selected:{for(final i in selected)if(i>=before.length)parts[i]}));
                                    if(choice!=null && ctx.mounted) {
                                      refresh((){
                                      selected.removeWhere((i)=>i>=before.length);
                                      for(final m in available){if(isNew(m)&&choice.contains(parts[m.index]))selected.add(m.index);}
                                    });
                                    }
                                  })),
                              for(final m in available)if(isNew(m) && !newPipes.contains(m))row(ctx,refresh,m),
                              if(newPipes.isNotEmpty)ExpansionTile(
                                tilePadding:EdgeInsets.zero,title:Text(tr('Odcinki rur ze zbliżenia (${newPipes.length})','Pipe sections from detail (${newPipes.length})')),
                                children:[for(final m in newPipes)row(ctx,refresh,m)]),
                              for(final m in available)if(!isNew(m))row(ctx,refresh,m),
                            ]))),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx), child: Text(tr('Anuluj', 'Cancel'))),
                      FilledButton(
                          onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true),
                          child: Text(available.any(isNew) ? tr('Zapisz wybór','Save selection') : tr('Zapisz zbliżenia','Save close-ups'))),
                    ],
                  )));
      if (save != true || !current()) return;
      if(!identical(before,widget.parts)){
        message(tr('Model zmienił się w czasie porównania. Wczytaj zbliżenie ponownie.','The model changed during comparison. Reopen the close-up.'));
        return;
      }
      final additions=[for(final m in available) if(isNew(m) && selected.contains(m.index)) parts[m.index]];
      final saved = await PidStore.saveMatchedPhotoReview(
          sheet,
          {
            for (final m in available)
              if (selected.contains(m.index)) parts[m.index]: m.image
          },
          owner,expected:before,additions:additions);
      if (current()) {
        if(saved==null){
          message(tr('Model zmienił się w czasie porównania. Wczytaj zbliżenie ponownie.','The model changed during comparison. Reopen the close-up.'));
          return;
        }
        if(additions.isNotEmpty)widget.onAdded(before,additions);
        message(tr('Zapisane zbliżenia: $saved. Możesz je otworzyć na kartach części.',
            'Saved close-ups: $saved. Open them on the part cards.'));
      }
    } catch (e) {
      if (current()) {
        message(e is FormatException && e.message == 'size'
            ? tr('Wybierz zdjęcie do 16 MB i 20 megapikseli.',
                'Choose an image up to 16 MB and 20 megapixels.')
            : tr('Nie udało się dopasować tego zdjęcia. Możesz dodać je na karcie części.',
                'Could not match this photo. You can add it on a part card.'));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
      onPressed: busy ? null : open,
      icon: busy ? const Icon(Icons.hourglass_top) : const Icon(Icons.add_photo_alternate_outlined),
      label: Text(busy
          ? tr('Odczytywanie zbliżenia…', 'Reading close-up…')
          : tr('Wczytaj zbliżenie arkusza', 'Load a detail photo')));
}
