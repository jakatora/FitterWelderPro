import '../../widgets/workshop_app_bar.dart';
import '../../widgets/account_session_popup.dart';
import 'pid_legend_index.dart';
import 'pid_photo_contrast.dart';
import 'dart:typed_data' show BytesBuilder;
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import 'pid_project.dart';
import 'pid_reader.dart';
import 'pid_photo_text.dart';
import 'package:image/image.dart' as img;
import 'dart:math' as math;

Future<Uint8List> readPickedPid(PlatformFile file) async {
  if (file.size > maxDrawingBytes) throw const FormatException('size');
  final buffer = BytesBuilder(copy: false);
  if (file.bytes != null) {
    if (file.bytes!.length > maxDrawingBytes) throw const FormatException('size');
    buffer.add(file.bytes!);
  } else {
    final stream = file.readStream;
    if (stream == null) throw const FormatException('read');
    await for (final chunk in stream) {
      if (buffer.length + chunk.length > maxDrawingBytes) {
        throw const FormatException('size');
      }
      buffer.add(chunk);
    }
  }
  return buffer.takeBytes();
}

Uint8List _preparePhoto(Uint8List bytes) {
  final image = decodePidImage(bytes);
  final scale = math.min(
      1.0,
      math.min(3200 / math.max(image.width, image.height),
          math.sqrt(5200000 / (image.width * image.height))));
  final fitted = scale == 1
      ? image
      : img.copyResize(image,
          width: math.max(1, (image.width * scale).round()),
          height: math.max(1, (image.height * scale).round()),
          interpolation: img.Interpolation.average);
  return bytes.first == 0xff ? img.encodeJpg(fitted, quality: 95) : img.encodePng(fitted);
}

class PidDetailPhoto extends StatefulWidget {
  const PidDetailPhoto(
      {super.key,
      required this.projectId,
      required this.line,
      required this.owner,
      this.originalPreview})
      : area = null, onIdentify = null, comparisonTitle=null, comparisonHint=null;
  const PidDetailPhoto.legend({super.key, required this.projectId, required this.owner, this.originalPreview, this.onIdentify, this.comparisonTitle, this.comparisonHint})
      : line = null,
        area = null;
  const PidDetailPhoto.area(
      {super.key,
      required this.projectId,
      required this.area,
      required this.owner,
      required this.originalPreview})
      : line = null, onIdentify = null, comparisonTitle=null, comparisonHint=null;
  final String? comparisonTitle, comparisonHint;
  final ValueChanged<LegendValveChoice>? onIdentify;
  final String? area;
  final Widget Function(BoxConstraints bounds)? originalPreview;
  final String projectId;
  final PipeTrace? line;
  bool get isLegend => line == null && area == null;
  final LocalRecordOwner owner;
  @override
  State<PidDetailPhoto> createState() => _PidDetailPhotoState();
}

class _PidDetailPhotoState extends State<PidDetailPhoto> {
  // A walk and the underlying sheet can both display the same legend.
  // Refresh only live views of this sheet, without retaining any photos.
  static final _changes = StreamController<({String owner, String sheet, Object sender})>.broadcast();
  final _sender=Object();
  StreamSubscription<({String owner, String sheet, Object sender})>? _watch;
  int _read=0;

  void _changed() {
    if(mounted && widget.isLegend && widget.owner.isCurrent) {
      _changes.add((owner:widget.owner.key,sheet:widget.projectId,sender:_sender));
    }
  }

  @override
  void dispose(){
    _watch?.cancel();
    super.dispose();
  }

  Uint8List? image;
  Rect? focus;
  int turns = 0;
  bool busy = true;
  String error = '';
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void initState() {
    super.initState();
    if(widget.isLegend){
      _watch=_changes.stream.listen((event){
        if(mounted && widget.owner.isCurrent && event.sender!=_sender &&
           event.owner==widget.owner.key && event.sheet==widget.projectId) {
          load();
        }
      });
    }
    load();
  }

  Future<void> load() async {
    final token=++_read;
    try {
      final existing =
          await PidStore.photo(widget.projectId, widget.line, widget.owner, area: widget.area);
      if (mounted && token==_read && widget.owner.isCurrent) {
        setState(() {
          error='';
          image = existing?.$1;
          turns = existing?.$2 ?? 0;
          focus = existing?.$3;
          busy = false;
        });
      }
    } catch (_) {
      if (mounted && token==_read && widget.owner.isCurrent) {
        setState(() {
          image=null;
          busy = false;
          error = 'load';
        });
      }
    }
  }

  Future<void> attach() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png'],
          withReadStream: true,
          dialogTitle: widget.isLegend
              ? tr('Wybierz zdjęcie legendy', 'Choose a legend photo')
              : widget.area != null
                  ? tr('Wybierz zdjęcie fragmentu arkusza', 'Choose a close-up of the drawing area')
                  : tr('Wybierz zbliżenie symbolu', 'Choose symbol close-up'));
      if (picked == null || !mounted) return;
      final prepared = await compute(_preparePhoto, await readPickedPid(picked.files.single));
      if (!mounted) return;
      await PidStore.savePhoto(widget.projectId, widget.line, prepared, widget.owner,
          area: widget.area);
      _changed();
      if (mounted) {
        setState(() {
          image = prepared;
          focus = null;
          turns = 0;
        });
        if (widget.isLegend) await viewPhoto();
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = e is FormatException && e.message == 'size' ? 'size' : 'save');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> viewPhoto() async {
    final data = image;
    if (data == null || !widget.owner.isCurrent) return;
    var saving = false;
    var comparing = widget.isLegend && widget.originalPreview != null, contrast = false;
    Widget closeup({bool useFocus = false}) => PidSavedCloseUp(
        bytes: data, turns: turns, focus: useFocus ? focus : null, contrast: contrast);

    Future<void> chooseFocus(BuildContext ctx, StateSetter refresh, {bool reset = false}) async {
      final line = widget.line;
      if ((line == null && widget.area == null) || saving) return;
      final rect = reset
          ? null
          : await showOwnerBoundDialog<Rect>(
              context: ctx,
              builder: (_) => PidPhotoText(
                  data: data,
                  turns: turns,
                  selectRegionOnly: true,
                  initialSelection: focus == null ? null : rotatePhotoRegion(focus!, turns)));
      if (!ctx.mounted || (!reset && rect == null)) return;
      final raw = rect == null ? null : rotatePhotoRegion(rect, -turns);
      refresh(() => saving = true);
      try {
        final saved = await PidStore.focusPhoto(widget.projectId, line, data, raw, widget.owner,
            area: widget.area);
        if (ctx.mounted && mounted && saved) setState(() => focus = raw);
        if (!saved && ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
              content: Text(tr('Zdjęcie zostało zmienione. Otwórz je ponownie.',
                  'The photo changed. Open it again.'))));
        }
      } catch (_) {
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
              content:
                  Text(tr('Nie udało się zapisać zaznaczenia.', 'Could not save the selection.'))));
        }
      } finally {
        if (ctx.mounted) refresh(() => saving = false);
      }
    }

    Widget pane(String title, Widget child, {Widget? action, int flex = 1}) => Expanded(
            flex: flex, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              child: Row(children: [
                Expanded(child: widget.comparisonTitle==null ?
                    Text(title,style:Theme.of(context).textTheme.titleSmall) :
                    SingleChildScrollView(scrollDirection:Axis.horizontal,child:Text(title,
                        style:Theme.of(context).textTheme.titleSmall))),
                if (action != null) action
              ])),
          Expanded(child: ClipRect(child: child)),
        ]));
    final picked = await showOwnerBoundDialog<LegendValveChoice>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, refresh) => Dialog.fullscreen(
                child: Scaffold(
                    bottomNavigationBar: widget.isLegend ? SafeArea(child:Padding(
                        padding:const EdgeInsets.fromLTRB(16,4,16,8),child:OutlinedButton.icon(
                          icon:const Icon(Icons.view_list_outlined),
                          label:Text(widget.comparisonTitle!=null ? tr('Symbole z legendy','Legend symbols') :
                            tr('Przeglądaj symbole z legendy','Browse symbols in legend')),
                          onPressed:() async {
                            final result=await showOwnerBoundDialog<LegendValveChoice>(context:ctx,
                              builder:(_)=>PidLegendIndex(bytes:data,turns:turns,originalPreview:widget.originalPreview,
                                  canIdentify:widget.onIdentify!=null));
                            if(result!=null && ctx.mounted) Navigator.pop(ctx,result);
                          }))) : null,
                    appBar: workshopAppBar(context,
                        leading: const CloseButton(),
                        title: Text(widget.isLegend
                            ? widget.comparisonTitle!=null ? tr('Legenda','Legend') : tr('Legenda rysunku', 'Drawing legend')
                            : tr('Zbliżenie symbolu', 'Symbol close-up')),
                        actions: [
                          PidContrastButton(
                              enabled: contrast, toggle: () => refresh(() => contrast = !contrast)),
                          IconButton(
                              tooltip: tr('Zaznacz tekst', 'Select text'),
                              icon: const Icon(Icons.document_scanner_outlined),
                              onPressed: saving
                                  ? null
                                  : () => showOwnerBoundDialog<void>(
                                      context: ctx,
                                      builder: (_) => PidPhotoText(data: data, turns: turns))),
                          IconButton(
                              tooltip: tr('Obróć zdjęcie', 'Rotate photo'),
                              icon: const Icon(Icons.rotate_right),
                              onPressed: saving
                                  ? null
                                  : () async {
                                      refresh(() => saving = true);
                                      final next = (turns + 1) % 4;
                                      try {
                                        await PidStore.turnPhoto(
                                            widget.projectId, widget.line, next, widget.owner,
                                            area: widget.area);
                                        _changed();
                                        if (mounted) setState(() => turns = next);
                                      } catch (_) {
                                        if (ctx.mounted) {
                                          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                                              content: Text(tr('Nie udało się zapisać obrotu.',
                                                  'Could not save rotation.'))));
                                        }
                                      } finally {
                                        if (ctx.mounted) refresh(() => saving = false);
                                      }
                                    })
                        ]),
                    body: widget.originalPreview != null
                        ? Column(children: [
                            Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                    child: Wrap(
                                        spacing: 8,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          FilterChip(
                                              selected: comparing,
                                              showCheckmark: false,
                                              avatar: const Icon(Icons.compare_outlined, size: 18),
                                              label: Text(tr(
                                                  'Porównaj z arkuszem', 'Compare with drawing')),
                                              onSelected: (value) =>
                                                  refresh(() => comparing = value)),
                                          if (comparing && !widget.isLegend)
                                            TextButton.icon(
                                                onPressed:
                                                    saving ? null : () => chooseFocus(ctx, refresh),
                                                icon: const Icon(Icons.crop_free, size: 18),
                                                label: Text(tr('Wskaż symbol', 'Locate symbol'))),
                                        ]))),
                            if(widget.comparisonHint case final hint? when comparing)
                              ConstrainedBox(
                                  constraints:BoxConstraints(maxHeight:MediaQuery.sizeOf(ctx).height*.14),
                                  child:SingleChildScrollView(child:Padding(
                                    padding:const EdgeInsets.symmetric(horizontal:14,vertical:4),child:Text(hint)))),
                            Expanded(
                                child: comparing
                                    ? LayoutBuilder(builder: (context, bounds) {
                                        final wide = bounds.maxWidth >= 640 &&
                                            bounds.maxWidth > bounds.maxHeight * .85;
                                        return Flex(
                                            direction: wide ? Axis.horizontal : Axis.vertical,
                                            children: [
                                              pane(
                                                  widget.comparisonTitle ?? tr('Symbol na arkuszu', 'Symbol on drawing'),
                                                  InteractiveViewer(
                                                      maxScale: 10,
                                                      child: LayoutBuilder(
                                                          builder: (_, bounds) => pidPhotoContrast(
                                                              widget.originalPreview!(bounds),
                                                              contrast))),
                                                  flex:widget.comparisonTitle!=null && !wide ? (bounds.maxHeight<500 ? 3 : 2) : 1),
                                              wide
                                                  ? const VerticalDivider(width: 1)
                                                  : const Divider(height: 1),
                                              pane(
                                                  widget.isLegend ? tr('Legenda', 'Legend') : focus == null
                                                      ? tr('Dołączone zbliżenie',
                                                          'Attached close-up')
                                                      : tr('Wskazany fragment', 'Selected detail'),
                                                  closeup(useFocus: true),
                                                  flex: widget.isLegend ? (wide ? 2 : 3) : 1,
                                                  action: focus == null
                                                      ? null
                                                      : IconButton(
                                                          visualDensity: VisualDensity.compact,
                                                          onPressed: saving
                                                              ? null
                                                              : () => chooseFocus(ctx, refresh,
                                                                  reset: true),
                                                          tooltip: tr('Pokaż całe zbliżenie',
                                                              'Use entire close-up'),
                                                          icon: const Icon(
                                                              Icons.fit_screen_outlined,
                                                              size: 19)))
                                            ]);
                                      })
                                    : Center(
                                        child: AspectRatio(aspectRatio: 4 / 3, child: closeup())))
                          ])
                        : Center(child: AspectRatio(aspectRatio: 4 / 3, child: closeup()))))));
    if(picked!=null && mounted && widget.owner.isCurrent)widget.onIdentify?.call(picked);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (image == null)
        TextButton.icon(
            onPressed: busy ? null : attach,
            icon: Icon(widget.isLegend ? Icons.menu_book_outlined : Icons.add_a_photo_outlined,
                size: 18),
            label: Text(widget.isLegend
                ? tr('Dodaj legendę rysunku', 'Add drawing legend')
                : tr('Dodaj zdjęcie z bliska', 'Add a close-up photo')))
      else if(widget.comparisonTitle!=null)
        Row(children:[
          Expanded(child:OutlinedButton.icon(
              onPressed:busy?null:viewPhoto,icon:const Icon(Icons.menu_book_outlined),
              label:Text(tr('Porównaj z legendą','Compare with legend')))),
          IconButton(onPressed:busy?null:attach,icon:const Icon(Icons.image_search),
              tooltip:tr('Zmień zdjęcie legendy','Replace legend photo')),
        ])
      else
        Wrap(children: [
          TextButton.icon(
              onPressed: viewPhoto,
              icon: Icon(widget.isLegend ? Icons.menu_book_outlined : Icons.zoom_in, size: 18),
              label: Text(widget.isLegend
                  ? widget.originalPreview == null ? tr('Otwórz legendę', 'Open legend') : tr('Porównaj z legendą', 'Compare with legend')
                  : tr('Otwórz zbliżenie', 'Open close-up'))),
          IconButton(
              onPressed: busy ? null : attach,
              icon: const Icon(Icons.image_search),
              tooltip: widget.isLegend
                  ? tr('Zmień zdjęcie legendy', 'Replace legend photo')
                  : tr('Zmień zdjęcie z bliska', 'Replace close-up photo'))
        ]),
      if(widget.comparisonTitle!=null && image==null && !busy && error.isEmpty)
        Text(tr('Wybierz zdjęcie legendy z tego projektu. Zestawisz je z wybranym fragmentem rury.',
          'Choose a photo of this project’s legend to compare with the pipe.'),
          style:Theme.of(context).textTheme.bodySmall),
      if (error.isNotEmpty)
        Text(
            error == 'size'
                ? tr('Wybierz zdjęcie do 16 MB i 20 megapikseli.',
                    'Choose an image up to 16 MB and 20 megapixels.')
                : error == 'load'
                    ? tr('Nie udało się odczytać zdjęcia.', 'Could not load the photo.')
                    : tr('Nie udało się zapisać zdjęcia. Wybierz plik JPG lub PNG.',
                        'Could not save the photo. Choose a JPG or PNG.'),
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ]);
  }
}

/// Show the saved orientation and the same optional focus area on every part view.
class PidSavedCloseUp extends StatelessWidget {
  const PidSavedCloseUp({super.key, required this.bytes, required this.turns, this.focus, this.contrast=false});
  final Uint8List bytes;
  final int turns;
  final Rect? focus;
  final bool contrast;
  @override
  Widget build(BuildContext context) {
    final region=focus;
    final original=pidPhotoContrast(Image.memory(bytes,fit:BoxFit.contain,filterQuality:FilterQuality.high,
      errorBuilder:(ctx,error,stack)=>Center(child:Text(context.tr(pl:'Nie można odczytać zdjęcia.',en:'Cannot read this photo.')))),contrast);
    Widget picture=original;
    if(region!=null && !region.isEmpty) {
      final header=img.findDecoderForData(bytes)?.startDecode(bytes);
      if(header==null)return Center(child:Text(context.tr(pl:'Nie można odczytać zdjęcia.',en:'Cannot read this photo.')));
      final w=header.width.toDouble(),h=header.height.toDouble();
      picture=FittedBox(fit:BoxFit.contain,child:ClipRect(child:SizedBox(
        width:region.width*w,height:region.height*h,
        child:Stack(children:[Positioned(left:-region.left*w,top:-region.top*h,width:w,height:h,child:original)]))));
    }
    return InteractiveViewer(key:ValueKey(('closeup',turns,region)),maxScale:10,
        child:RotatedBox(quarterTurns:turns,child:picture));
  }
}
