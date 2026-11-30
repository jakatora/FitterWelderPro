import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:image/image.dart' as img;
import '../../i18n/app_language.dart';
import 'pid_info.dart';
import 'pid_project.dart';
import 'pid_reader.dart';

/// The selection is relative to the upright photo, including its saved rotation.
Uint8List cropPidPhoto((Uint8List, int, Rect) request) {
  final (data, turns, region) = request;
  final source = decodePidImage(data);
  final upright = turns % 4 == 0 ? source : img.copyRotate(source, angle: 90 * (turns % 4));
  final area = region.intersect(const Rect.fromLTWH(0, 0, 1, 1));
  if (area.isEmpty) throw const FormatException('selection');
  final left = (area.left * upright.width).floor(), top = (area.top * upright.height).floor();
  final width = (area.right * upright.width).ceil() - left;
  final height = (area.bottom * upright.height).ceil() - top;
  return img.encodePng(img.copyCrop(upright, x: left, y: top, width: width, height: height));
}

Future<List<String>?> readPidCrop(Uint8List crop) async {
  final header = img.PngDecoder().startDecode(crop)!;
  final result = await readPidWords(crop, PidDrawing(header.width, header.height, crop, []));
  if (result == null) return null;
  return [for (final row in result['notes'] as List) (row['text'] as String).trim()]
      .where((word) => word.isNotEmpty)
      .toSet()
      .toList();
}

/// OCR sometimes finds a faint caption only when the surrounding page is visible.
/// Keep its box in normalized, upright coordinates so edits to the display
/// rotation do not move readings from adjacent devices into the selection.
class PidPhotoLabels {
  PidPhotoLabels(this.turns, this.notes);
  final int turns;
  final List<PidNote> notes;

  static Future<PidPhotoLabels?> read(Uint8List data) async {
    final header = img.findDecoderForData(data)!.startDecode(data)!;
    final result = await readPidWords(data, PidDrawing(header.width, header.height, data, []));
    if (result == null) return null;
    final q = result['turns'] as int;
    final w = q.isEven ? header.width : header.height;
    final h = q.isEven ? header.height : header.width;
    final notes = (result['notes'] as List).cast<Map>().map(PidNote.read).map((n) {
      final r = n.box;
      return PidNote(n.text, Rect.fromLTRB(r.left / w, r.top / h, r.right / w, r.bottom / h));
    }).toList();
    return PidPhotoLabels(q, notes);
  }

  List<String> within(Rect selection, int viewTurns, {bool? pdf}) {
    final box = rotatePhotoRegion(selection, turns - viewTurns);
    return [
      for (final note in notes)
        if ((pdf == null || note.pdfText == pdf) &&
            box.contains(note.box.center) &&
            !note.box.isEmpty &&
            box.intersect(note.box).width * box.intersect(note.box).height >=
                note.box.width * note.box.height * .65)
          note.text
    ];
  }
}

class PidPhotoText extends StatefulWidget {
  const PidPhotoText(
      {super.key,
      required this.data,
      required this.turns,
      this.initialSelection,
      this.selectRegionOnly = false,
      this.allowFullSheet = false,
      this.selectionTitle,
      this.selectionHint,
      this.exactLabels = false,
      this.savedLabels});
  final Uint8List data;
  final int turns;
  final Rect? initialSelection;
  final PidPhotoLabels? savedLabels;
  final bool exactLabels, selectRegionOnly, allowFullSheet;
  final String? selectionTitle, selectionHint;
  @override
  State<PidPhotoText> createState() => _PidPhotoTextState();
}

class _PidPhotoTextState extends State<PidPhotoText> {
  late final aspect = () {
    final header = img.findDecoderForData(widget.data)!.startDecode(widget.data)!;
    return widget.turns.isEven ? header.width / header.height : header.height / header.width;
  }();
  Rect? selection;
  Uint8List? crop;
  List<String>? words;
  List<String> pdfWords = const [];
  Future<PidPhotoLabels?>? pageLabels;
  bool busy = false, failed = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    if (widget.savedLabels case final saved?) pageLabels = Future.value(saved);
    selection = widget.initialSelection;
    if (selection != null && !widget.selectRegionOnly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) read();
      });
    }
  }

  Future<void> read() async {
    final rect = selection;
    if (busy || rect == null) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final piece = await compute(cropPidPhoto, (widget.data, widget.turns, rect));
      if (!mounted) return;
      setState(() => crop = piece);
      if (widget.savedLabels case final labels? when widget.exactLabels) {
        setState(() => words = labels.within(rect, widget.turns).toSet().toList());
        return;
      }
      final source = widget.savedLabels;
      final printed = source?.within(rect, widget.turns, pdf: true).toSet();
      if (printed != null && printed.isNotEmpty) {
        setState(() {
          pdfWords = printed.toList();
          words = source!
              .within(rect, widget.turns, pdf: false)
              .where((s) => !printed.contains(s))
              .toSet()
              .toList();
        });
        return;
      }
      final readings = await Future.wait<Object?>(
          [readPidCrop(piece), pageLabels ??= PidPhotoLabels.read(widget.data)]);
      final close = readings[0] as List<String>?;
      final page = readings[1] as PidPhotoLabels?;
      if (mounted) {
        final combined = <String>{...?close, ...?(page?.within(rect, widget.turns))};
        setState(() {
          words = combined.toList();
          failed = close == null && page == null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void reset() => setState(() {
        selection = null;
        crop = null;
        words = null;
        pdfWords = const [];
        failed = false;
      });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final polish = context.language == AppLanguage.pl;
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(widget.selectRegionOnly
                    ? widget.selectionTitle ??
                        tr('Wskaż symbol na zdjęciu', 'Locate symbol on photo')
                    : tr('Odczyt fragmentu', 'Read a detail'))),
            body: SafeArea(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: Column(children: [
                          if (crop == null) ...[
                            Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(widget.selectRegionOnly
                                    ? widget.selectionHint ??
                                        tr('Obrysuj symbol razem z jego oznaczeniem.',
                                            'Drag around the symbol and its tag.')
                                    : tr('Zaznacz palcem lub myszą napis, który chcesz odczytać.',
                                        'Drag over the label you want to read.'))),
                            Expanded(
                              child: _PhotoSelectionCanvas(
                                data: widget.data,
                                turns: widget.turns,
                                aspect: aspect,
                                selection: selection,
                                enabled: !busy,
                                onSelect: (r) => setState(() => selection = r),
                              ),
                            )
                          ] else ...[
                            Expanded(
                                flex: 2,
                                child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: SizedBox.expand(
                                        child: Image.memory(crop!, fit: BoxFit.contain)))),
                            const Divider(height: 1),
                            if (pdfWords.isNotEmpty || (words != null && words!.isNotEmpty))
                              Expanded(
                                  flex: 3,
                                  child: ListView(padding: const EdgeInsets.all(16), children: [
                                    if (pdfWords.isNotEmpty) ...[
                                      Text(tr('Warstwa tekstowa PDF', 'PDF text layer'),
                                          style: theme.textTheme.titleMedium),
                                      for (final word in pdfWords)
                                        Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 4),
                                            child: SelectableText([word, translatePid(word, polish)]
                                                .nonNulls
                                                .toSet()
                                                .join(' · '))),
                                      const SizedBox(height: 8)
                                    ],
                                    if (words?.isNotEmpty == true)
                                      Text(
                                          widget.exactLabels
                                              ? tr('Opisy z pliku DEXPI',
                                                  'Labels from the DEXPI file')
                                              : tr('Tekst odczytany ze zdjęcia',
                                                  'Text read from the photo'),
                                          style: theme.textTheme.titleMedium),
                                    const SizedBox(height: 8),
                                    for (final word in words!)
                                      Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 4),
                                          child: SelectableText([word, translatePid(word, polish)]
                                              .nonNulls
                                              .toSet()
                                              .join(' · ')))
                                  ]))
                            else if (!busy && !failed)
                              Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(widget.exactLabels
                                      ? tr(
                                          'Brak opisu XML w zaznaczeniu. Spróbuj objąć cały napis.',
                                          'No XML label in the selection. Try including the entire label.')
                                      : tr(
                                          'Brak czytelnego tekstu w zaznaczeniu. Spróbuj objąć cały napis.',
                                          'No readable text in the selection. Try including the entire label.')))
                          ],
                          if (widget.allowFullSheet && widget.selectRegionOnly)
                            Align(child: TextButton.icon(
                              onPressed: () => Navigator.pop(context, const Rect.fromLTWH(0,0,1,1)),
                              icon: const Icon(Icons.find_in_page_outlined),
                              label: Text(tr('Sprawdź ponownie cały arkusz', 'Recheck the full sheet')))),
                          if (busy) const LinearProgressIndicator(),
                          if (failed)
                            Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(tr(
                                    'Odczyt jest niedostępny. Możesz obejrzeć wybrany fragment w powiększeniu.',
                                    'Text recognition is unavailable. You can inspect the enlarged detail.'))),
                          Padding(
                              padding: const EdgeInsets.all(8),
                              child: crop == null
                                  ? FilledButton.icon(
                                      onPressed: busy ||
                                              selection == null ||
                                              math.min(selection!.width, selection!.height) < .008
                                          ? null
                                          : widget.selectRegionOnly
                                              ? () => Navigator.of(context).pop(selection)
                                              : read,
                                      icon: Icon(widget.selectRegionOnly
                                          ? Icons.check
                                          : Icons.text_fields),
                                      label: Text(widget.selectRegionOnly
                                          ? tr('Użyj fragmentu', 'Use selection')
                                          : tr('Odczytaj zaznaczenie', 'Read selection')))
                                  : TextButton.icon(
                                      onPressed: busy ? null : reset,
                                      icon: const Icon(Icons.crop_free),
                                      label: Text(
                                          tr('Zaznacz inny fragment', 'Select another detail'))))
                        ]))))));
  }
}

// Selection coordinates stay in the rotated source image, regardless of the viewport transform.
class _PhotoSelectionCanvas extends StatefulWidget {
  const _PhotoSelectionCanvas(
      {required this.data,
      required this.turns,
      required this.aspect,
      required this.selection,
      required this.enabled,
      required this.onSelect});
  final Uint8List data;
  final int turns;
  final double aspect;
  final Rect? selection;
  final bool enabled;
  final ValueChanged<Rect?> onSelect;
  @override
  State<_PhotoSelectionCanvas> createState() => _PhotoSelectionCanvasState();
}

class _PhotoSelectionCanvasState extends State<_PhotoSelectionCanvas> {
  final transform = TransformationController();
  bool move = false;
  Offset? start;
  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  void zoom(Size viewport, double factor) {
    final scale = (transform.value.getMaxScaleOnAxis() * factor).clamp(1.0, 12.0);
    final center = viewport.center(Offset.zero);
    final anchor = transform.toScene(center);
    final dx = (center.dx - anchor.dx * scale).clamp(viewport.width * (1 - scale), 0.0);
    final dy = (center.dy - anchor.dy * scale).clamp(viewport.height * (1 - scale), 0.0);
    transform.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    return Column(children: [
      Expanded(child: LayoutBuilder(builder: (context, canvas) {
        final size = canvas.biggest;
        return ValueListenableBuilder<Matrix4>(
            valueListenable: transform,
            builder: (context, matrix, _) {
              final scale = matrix.getMaxScaleOnAxis();
              final panel = Center(
                  child: AspectRatio(
                      aspectRatio: widget.aspect,
                      child: LayoutBuilder(builder: (context, photo) {
                        Offset relative(Offset p) => Offset((p.dx / photo.maxWidth).clamp(0.0, 1.0),
                            (p.dy / photo.maxHeight).clamp(0.0, 1.0));
                        final r = widget.selection;
                        return GestureDetector(
                            key: const ValueKey('pid-photo-selection'),
                            dragStartBehavior: DragStartBehavior.down,
                            onPanStart: move || !widget.enabled
                                ? null
                                : (e) {
                                    start = relative(e.localPosition);
                                    widget.onSelect(null);
                                  },
                            onPanUpdate: move || !widget.enabled
                                ? null
                                : (e) {
                                    if (start != null) {
                                      widget.onSelect(
                                          Rect.fromPoints(start!, relative(e.localPosition)));
                                    }
                                  },
                            child: Stack(fit: StackFit.expand, children: [
                              RotatedBox(
                                  quarterTurns: widget.turns,
                                  child: Image.memory(widget.data,
                                      fit: BoxFit.fill, filterQuality: FilterQuality.high)),
                              if (r != null)
                                Positioned.fromRect(
                                    rect: Rect.fromLTRB(
                                        r.left * photo.maxWidth,
                                        r.top * photo.maxHeight,
                                        r.right * photo.maxWidth,
                                        r.bottom * photo.maxHeight),
                                    child: DecoratedBox(
                                        decoration: BoxDecoration(
                                            color: const Color(0x2246c6ff),
                                            border: Border.all(
                                                color: const Color(0xff0065ad), width: 3 / scale))))
                            ]));
                      })));
              return ClipRect(
                  child: Stack(fit: StackFit.expand, children: [
                if (move)
                  InteractiveViewer(
                      key: const ValueKey('pid-photo-pan'),
                      transformationController: transform,
                      maxScale: 12,
                      child: panel)
                else
                  Transform(alignment: Alignment.topLeft, transform: matrix, child: panel),
                Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Material(
                            color: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
                            borderRadius: BorderRadius.circular(20),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                  tooltip: tr('Pomniejsz zdjęcie', 'Zoom photo out'),
                                  icon: const Icon(Icons.remove),
                                  onPressed: !widget.enabled || scale <= 1.001
                                      ? null
                                      : () => zoom(size, 1 / 1.7)),
                              IconButton(
                                  tooltip: tr('Powiększ zdjęcie', 'Zoom photo in'),
                                  icon: const Icon(Icons.add),
                                  onPressed: !widget.enabled || scale >= 11.999
                                      ? null
                                      : () => zoom(size, 1.7))
                            ]))))
              ]));
            });
      })),
      Padding(
          padding: const EdgeInsets.only(top: 5),
          child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.crop_free),
                    label: Text(tr('Zaznacz', 'Select'))),
                ButtonSegment(
                    value: true,
                    icon: const Icon(Icons.pan_tool_outlined),
                    label: Text(tr('Przesuń', 'Pan')))
              ],
              selected: {move},
              onSelectionChanged: widget.enabled ? (s) => setState(() => move = s.single) : null))
    ]);
  }
}
