import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_guide.dart';
import 'pid_info.dart';
import 'pid_project.dart';
import 'pid_reader.dart';
import 'pid_viewport.dart' show drawingRect;

typedef PhotoMark = ({PidNote? note, PipeTrace? part});

/// Coordinates and tolerances are expressed in the original drawing space.
PhotoMark? markAt(
    Offset at, List<PidNote> notes, List<PipeTrace> parts, double tolerance) {
  PidNote? label;
  PipeTrace? symbol, segment;
  double labelArea = double.infinity,
      symbolArea = double.infinity,
      closest = tolerance;
  for (final n in notes) {
    if (n.box.contains(at) && n.box.width * n.box.height < labelArea) {
      label = n;
      labelArea = n.box.width * n.box.height;
    }
  }
  if (label != null) {
    final tag = label.text.trim().toUpperCase();
    final linked = tag.isEmpty
        ? null
        : parts
            .where((p) =>
                p.info.source != PidSource.candidate &&
                p.info.tag.trim().toUpperCase() == tag)
            .singleOrNull;
    return (note: label, part: linked);
  }
  for (final p in parts) {
    final box = p.info.evidence;
    if (box != null &&
        p.info.kind != PidKind.pipe &&
        box.contains(at) &&
        box.width * box.height < symbolArea) {
      symbol = p;
      symbolArea = box.width * box.height;
    }
    final a = Offset(p.x1, p.y1),
        v = Offset(p.x2 - p.x1, p.y2 - p.y1),
        delta = at - a;
    final t = v.distanceSquared == 0
        ? 0.0
        : ((delta.dx * v.dx + delta.dy * v.dy) / v.distanceSquared)
            .clamp(0.0, 1.0);
    final distance = (at - a - v * t).distance;
    if (distance < closest) {
      closest = distance;
      segment = p;
    }
  }
  if (symbol != null) return (note: null, part: symbol);
  if (segment != null) return (note: null, part: segment);
  return null;
}

class PidPhotoReader extends StatefulWidget {
  const PidPhotoReader(
      {super.key,
      required this.drawing,
      required this.notes,
      required this.parts,
      required this.onPart,
      required this.onNote,
      required this.onUnknown});
  final PidDrawing drawing;
  final List<PidNote> notes;
  final List<PipeTrace> parts;
  final ValueChanged<PipeTrace> onPart;
  final ValueChanged<PidNote> onNote;
  final ValueChanged<Offset> onUnknown;
  @override
  State<PidPhotoReader> createState() => _PidPhotoReaderState();
}

class _PidPhotoReaderState extends State<PidPhotoReader> {
  final transform = TransformationController();
  List<GuideEntry> guide = [];
  PhotoMark? pinned, hover;
  Offset? unknown;
  @override
  void initState() {
    super.initState();
    GuideEntry.load().then((items) {
      if (mounted) setState(() => guide = items);
    }, onError: (Object _) {});
  }

  @override
  void didUpdateWidget(PidPhotoReader old) {
    super.didUpdateWidget(old);
    if (!identical(old.drawing, widget.drawing) ||
        !identical(old.parts, widget.parts) ||
        !identical(old.notes, widget.notes)) {
      pinned = null;
      hover = null;
      unknown = null;
    }
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  String tr(String p, String e) => context.tr(pl: p, en: e);
  @override
  Widget build(BuildContext context) {
    final d = widget.drawing, pl = context.language == AppLanguage.pl;
    final mark = hover ?? pinned,
        n = mark?.note,
        p = mark?.part,
        info = p?.info;
    final raw = n?.text ?? info?.original ?? '';
    final code = info?.instrumentCode;
    final entry = guideForPart(info, guide) ?? guideForMark(code ?? raw, guide);
    final title = n?.text ??
        (code != null
            ? [code, if (info!.tag != code) info.tag]
                .where((s) => s.isNotEmpty)
                .join(' ')
            : info?.label(pl));
    final text = entry == null
        ? n?.caption(pl) ?? info?.instrumentMeaning(pl)
        : entry.body(pl);
    final flow = info?.flowMark;
    final focused = mark != null || unknown != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr(
          'Wskaż oznaczenie na zdjęciu. Powiększ rysunek, aby rozdzielić bliskie symbole.',
          'Point to or tap a mark. Zoom in to separate nearby symbols.')),
      const SizedBox(height: 8),
      LayoutBuilder(builder: (context, constraints) {
        final size = Size(constraints.maxWidth,
            (constraints.maxWidth * .75).clamp(220.0, 580.0));
        final rect = drawingRect(size, d), scale = rect.width / d.width;
        Offset? locate(Offset pos) =>
            rect.contains(pos) ? (pos - rect.topLeft) / scale : null;
        PhotoMark? hit(Offset pos) {
          final point = locate(pos);
          return point == null
              ? null
              : markAt(
                  point,
                  widget.notes,
                  widget.parts,
                  math.min(
                      10, 6 / (scale * transform.value.getMaxScaleOnAxis())));
        }

        final highlight = n?.box ??
            info?.evidence ??
            (p == null
                ? null
                : Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2))
                    .inflate(2));
        return SizedBox.fromSize(
            size: size,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(fit: StackFit.expand, children: [
                  InteractiveViewer(
                      transformationController: transform,
                      maxScale: 12,
                      child: MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          onHover: (event) {
                            final next = hit(event.localPosition);
                            if (next != hover) setState(() => hover = next);
                          },
                          onExit: (_) {
                            if (hover != null) setState(() => hover = null);
                          },
                          child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (event) {
                                final point = locate(event.localPosition);
                                if (point == null) return;
                                final next = hit(event.localPosition);
                                setState(() {
                                  pinned = next;
                                  hover = null;
                                  unknown = next == null ? point : null;
                                });
                              },
                              child: Stack(fit: StackFit.expand, children: [
                                Image.memory(d.displayImage,
                                    fit: BoxFit.contain,
                                    semanticLabel: tr(
                                        'Oryginalny schemat instalacji',
                                        'Original process drawing')),
                                if (highlight != null)
                                  Positioned.fromRect(
                                      rect: Rect.fromLTWH(
                                              rect.left +
                                                  highlight.left * scale,
                                              rect.top + highlight.top * scale,
                                              math.max(
                                                  3, highlight.width * scale),
                                              math.max(
                                                  3, highlight.height * scale))
                                          .inflate(2),
                                      child: IgnorePointer(
                                          child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                  border: Border.all(
                                                      color: Colors.deepOrange,
                                                      width: 1.6),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          2)))))
                              ])))),
                  if (focused)
                    ListenableBuilder(
                        listenable: transform,
                        builder: (context, _) {
                          final point = highlight?.center ?? unknown;
                          if (point == null) return const SizedBox.shrink();
                          final screen = MatrixUtils.transformPoint(
                              transform.value, rect.topLeft + point * scale);
                          if (!(Offset.zero & size).contains(screen)) {
                            return const SizedBox.shrink();
                          }
                          final summary = entry?.title(pl) ??
                              text ??
                              title ??
                              tr('Sprawdź znak w legendzie',
                                  'Check the project legend');
                          final line = title != null && title != summary
                              ? '$title · $summary'
                              : summary;
                          return IgnorePointer(
                              child: Align(
                                  alignment: screen.dy < size.height / 2
                                      ? Alignment.bottomCenter
                                      : Alignment.topCenter,
                                  child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: DecoratedBox(
                                          decoration: BoxDecoration(
                                              color: const Color(0xf2143831),
                                              borderRadius:
                                                  BorderRadius.circular(9)),
                                          child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 10,
                                                      vertical: 6),
                                              child: Text(line,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 14,
                                                      fontWeight: FontWeight
                                                          .w500)))))));
                        }),
                ])));
      }),
      if (focused)
        Card(
            child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          title ??
                              tr('Nieodczytane oznaczenie',
                                  'Unidentified mark'),
                          style: Theme.of(context).textTheme.titleMedium),
                      if (entry != null) Text(entry.title(pl)),
                      if (text != null && text != title)
                        Text(text)
                      else if (n != null || unknown != null)
                        Text(tr(
                            'Sprawdź znak w legendzie projektu lub wyszukaj go w słowniku.',
                            'Check the project legend or search the dictionary.')),
                      if (info?.needsReview == true)
                        Text(tr(
                            'Rozpoznanie wymaga potwierdzenia na schemacie.',
                            'Check this identification against the drawing.')),
                      if (p != null && flow != null && flow.visible)
                        Text(
                            '${tr('Kierunek na arkuszu', 'Direction on sheet')} · ${flow.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), pl)}'),
                      Wrap(spacing: 8, children: [
                        if (mark != null)
                          TextButton(
                              onPressed: () => n != null
                                  ? widget.onNote(n)
                                  : widget.onPart(p!),
                              child: Text(tr('Szczegóły', 'Details'))),
                        if (unknown != null && mark == null)
                          TextButton(
                              onPressed: () => widget.onUnknown(unknown!),
                              child: Text(
                                  tr('Oznacz na zdjęciu', 'Mark on photo'))),
                        TextButton(
                            onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                    builder: (_) => PidGuidePage(
                                        initialQuery: entry?.original ?? ''))),
                            child: Text(
                                tr('Słownik oznaczeń', 'Symbol dictionary')))
                      ])
                    ]))),
    ]);
  }
}
