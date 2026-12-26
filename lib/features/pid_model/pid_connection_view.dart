import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_project_path.dart';
import 'pid_info.dart';
import 'pid_reader.dart';
import 'pid_mesh.dart';
import 'pid_viewport.dart';

class PidConnectionView extends StatefulWidget {
  const PidConnectionView(
      {super.key,
      required this.drawing,
      required this.parts,
      required this.initial,
      required this.industry,
      required this.radius,
      required this.bores,
      required this.turns});
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final PipeTrace initial;
  final int turns;
  final PidIndustry industry;
  final double radius;
  final PidBoreScale bores;
  @override
  State<PidConnectionView> createState() => _PidConnectionViewState();
}

class _PidConnectionViewState extends State<PidConnectionView> {
  late final PidProjectConnections network;
  List<PidPathStep>? path;
  List<PipeTrace> pipeStrokes = const [];
  List<PipeTrace> flowArrows = const [];
  PipeMesh? routeMesh;
  bool showModel = false;
  late PipeTrace current;
  final history = <PipeTrace>[];
  bool get pl => context.language == AppLanguage.pl;
  String tr(String a, String b) => pl ? a : b;

  @override
  void initState() {
    super.initState();
    current = widget.initial;
    network = PidProjectConnections(
        widget.parts, current.info.drawingReference!.file);
  }

  String name(PipeTrace p) {
    final info = p.info;
    if (info.kind == PidKind.nozzle && info.to.isNotEmpty) {
      return [
        info.noun(pl),
        info.to,
        info.tag,
        if (info.dn.isNotEmpty) 'DN ${info.dn}'
      ].where((s) => s.isNotEmpty).join(' ');
    }
    final ports =
        info.drawingReference?.portSizes.where((dn) => dn.isNotEmpty).toSet();
    if (info.kind == PidKind.reducer &&
        info.dn.isEmpty &&
        ports != null &&
        ports.length > 1) {
      return '${info.label(pl)} · DN ${ports.join(" / ")}';
    }
    return info.label(pl);
  }

  void go(PipeTrace p) => setState(() {
        if (path == null) history.add(current);
        current = p;
      });

  Future<void> chooseDestination() async {
    final paths = network.pathsFrom(current);
    final choice = await showDialog<List<PidPathStep>>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(
                    tr('Dokąd prowadzi linia?', 'Where does this line lead?')),
                content: SizedBox(
                    width: 400,
                    child: paths.isEmpty
                        ? Text(tr(
                            'Na tym arkuszu nie udało się prześledzić ciągłego połączenia do urządzenia ani wyjścia z arkusza.',
                            'No continuous connection to equipment or a sheet exit could be traced on this sheet.'))
                        : ConstrainedBox(
                            constraints: BoxConstraints(
                                maxHeight: MediaQuery.sizeOf(ctx).height * .55),
                            child: ListView(shrinkWrap: true, children: [
                              for (final route in paths)
                                ListTile(
                                    key: ValueKey(
                                        'pid-destination-${route.last.part.info.drawingReference!.id}'),
                                    title: Text(name(route.last.part)),
                                    subtitle: Text(tr(
                                        'Liczba połączeń: ${route.length - 1}',
                                        'Connections: ${route.length - 1}')),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: () => Navigator.pop(ctx, route))
                            ]))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(tr('Zamknij', 'Close')))
                ]));
    if (choice == null || !mounted) return;
    setState(() {
      path = choice;
      pipeStrokes = network.strokesFor(choice);
      flowArrows=network.arrowsFor(pipeStrokes);
      routeMesh = PipeMesh(
          {
            ...pipeStrokes,
            ...flowArrows,
            ...choice.map((s) => s.part),
            ...network.equipmentAtEnds(choice)
          }.toList(),
          referenceRadius: widget.radius,
          boreScale: widget.bores,
          industry: widget.industry);
      showModel = false;
    });
  }

  Widget routeList(List<PidNeighbour> options) {
    final itinerary = path;
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                itinerary == null
                    ? tr('Wybrana część', 'Selected component')
                    : tr('Cel trasy', 'Destination'),
                style: theme.textTheme.labelMedium),
            Text(name(itinerary?.last.part ?? current),
                style: theme.textTheme.titleLarge),
            if(itinerary!=null) Text(flowArrows.isEmpty?
                tr('Brak odczytanej strzałki na tej trasie.','No flow arrow identified on this path.'):
                tr('Strzałki przepływu z arkusza · ${flowArrows.length}','Flow arrows from the drawing · ${flowArrows.length}'),
                style:theme.textTheme.bodySmall),
            if(showModel && routeMesh?.spanGuides.isNotEmpty==true)
              Padding(padding:const EdgeInsets.only(top:4),child:Text(
                tr('Kreski łączą króciec z poglądowym korpusem urządzenia.',
                    'Dashes link the nozzle to the representative equipment body.'),
                style:theme.textTheme.bodySmall)),
          ])),
      Expanded(
          child: ListView(
              key: ObjectKey(itinerary ?? current),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
            if (itinerary == null) ...[
              if (options.isNotEmpty)
                Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                        onPressed: chooseDestination,
                        icon: const Icon(Icons.route_outlined),
                        label: Text(tr('Dokąd prowadzi linia?',
                            'Where does this line lead?')))),
              Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 2),
                  child: Text(tr('Połączone części', 'Connected components'),
                      style: theme.textTheme.labelMedium)),
              if (options.isEmpty)
                Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(tr('Projekt nie wskazuje dalszej części.',
                        'No further component is identified in the project.'))),
              for (final (i, n) in options.indexed)
                ListTile(
                    key: ValueKey(
                        'dexpi-link-${n.link.segmentId}-${n.link.itemId}-${n.link.node}'),
                    leading: CircleAvatar(radius: 15, child: Text('${i + 1}')),
                    title: Text(n.part == null ? n.link.itemId : name(n.part!)),
                    subtitle: Text([
                      if (n.link.route.isNotEmpty) n.link.route,
                      if (n.link.dn.isNotEmpty && n.link.dn != n.part?.info.dn)
                        'DN ${n.link.dn}',
                      if (n.part == null)
                        tr('Położenie do sprawdzenia', 'Location to verify')
                    ].join(' · ')),
                    trailing:
                        n.part == null ? null : const Icon(Icons.chevron_right),
                    enabled: n.part != null,
                    onTap: n.part == null ? null : () => go(n.part!))
            ] else ...[
              for (final (i, step) in itinerary.indexed)
                ListTile(
                    key: ValueKey('pid-route-step-$i'),
                    selected: identical(current, step.part),
                    selectedTileColor: theme.colorScheme.secondaryContainer,
                    selectedColor: theme.colorScheme.onSecondaryContainer,
                    leading: CircleAvatar(radius: 15, child: Text('${i + 1}')),
                    title: Text(name(step.part)),
                    subtitle: Text(
                        step.via?.route ?? tr('Początek trasy', 'Route start')),
                    onTap: () => go(step.part))
            ]
          ])),
      const Divider(height: 1),
      Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(children: [
            if (itinerary != null)
              TextButton.icon(
                  onPressed: () => setState(() {
                        current = itinerary.first.part;
                        path = null;
                        pipeStrokes = const [];
                      }),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(tr('Połączenia', 'Connections')))
            else
              IconButton(
                  tooltip: tr('Poprzednia część', 'Previous component'),
                  onPressed: history.isEmpty
                      ? null
                      : () => setState(() => current = history.removeLast()),
                  icon: const Icon(Icons.arrow_back)),
            const Spacer(),
            TextButton.icon(
                onPressed: () => Navigator.pop(context, current),
                icon: const Icon(Icons.info_outline),
                label: Text(tr('Karta części', 'Component details')))
          ]))
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final options = network.neighbours(current);
    final marked = path?.map((s) => s.part).toList() ??
        options.map((n) => n.part).toList();
    final page =
        Size(widget.drawing.width.toDouble(), widget.drawing.height.toDouble());
    var frame = _region(current);
    for (final p in [...marked.nonNulls, ...pipeStrokes, if(path!=null && routeMesh!=null) ...routeMesh!.parts.where((p)=>p.info.equipmentReference!=null)]) {
      frame = frame.expandToInclude(_region(p));
    }
    frame = frame
        .inflate(math.max(18, frame.longestSide * .12))
        .intersect(Offset.zero & page);
    final source = showModel && path != null && routeMesh != null
        ? PidPathModel(
            key: ObjectKey(path),
            mesh: routeMesh!,
            pins:marked.nonNulls.toList(),
            current: current,
            frame: frame,
            turns: widget.turns,
            pl: pl,
            select: (part) {
              if (marked.contains(part)) go(part);
            })
        : PidConnectionMap(
            key: ObjectKey(path ?? current),
            drawing: widget.drawing,
            turns: widget.turns,
            current: current,
            parts: marked,
            strokes: pipeStrokes,
            arrows:path==null?const []:flowArrows,
            frame: frame,
            go: go,
            name: name);
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                actions: [
                  if (path != null)
                    TextButton.icon(
                        key: const ValueKey('pid-path-mode'),
                        onPressed: () => setState(() => showModel = !showModel),
                        icon: Icon(showModel
                            ? Icons.map_outlined
                            : Icons.view_in_ar_outlined),
                        label:
                            Text(showModel ? tr('Rysunek', 'Drawing') : '3D'))
                ],
                title:
                    Text(tr('Połączenia w projekcie', 'Project connections'))),
            body: SafeArea(child: LayoutBuilder(builder: (ctx, box) {
              if (box.maxWidth >= 720 ||
                  (box.maxWidth >= 550 && box.maxHeight < 430)) {
                return Row(children: [
                  Expanded(child: source),
                  SizedBox(
                      width: math.min(356, box.maxWidth * .42),
                      child: routeList(options))
                ]);
              }
              return Column(children: [
                SizedBox(
                    height: math.min(box.maxWidth * .75, box.maxHeight * .48),
                    child: source),
                Expanded(child: routeList(options))
              ]);
            }))));
  }
}

Rect _region(PipeTrace p) {
  if (p.info.evidence case final bounds?) return bounds;
  final line = Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2));
  if (p.info.kind == PidKind.pipe) return line.inflate(1);
  // Ports define the axis, while the body occupies space on both sides.
  final breadth = math.max(4.0, line.longestSide * .62);
  return Rect.fromCenter(
      center: line.center,
      width: math.max(line.width, breadth),
      height: math.max(line.height, breadth));
}

class PidConnectionMap extends StatelessWidget {
  const PidConnectionMap(
      {super.key,
      this.badge,
      this.originalOnly = false,
      this.focusPipe = false,
      required this.drawing,
      required this.turns,
      required this.current,
      required this.parts,
      required this.strokes,
      this.emphasized=const [],
      required this.arrows,
      required this.frame,
      required this.go,
      required this.name});
  final PidDrawing drawing;
  final int turns;
  final PipeTrace current;
  final List<PipeTrace> arrows;
  final List<PipeTrace?> parts;
  final List<PipeTrace> strokes, emphasized;
  final Rect frame;
  final ValueChanged<PipeTrace> go;
  final String Function(PipeTrace) name;
  final bool originalOnly;
  final bool focusPipe;
  final String Function(int)? badge;

  @override
  Widget build(BuildContext context) {
    final size = Size(drawing.width.toDouble(), drawing.height.toDouble());
    final here = _region(current);
    final others = [
      for (final (i, p) in parts.indexed)
        if (p != null) (i: i, part: p, pos: _region(p).center)
    ];
    final region = frame;
    return ColoredBox(
        color: const Color(0xff111b26),
        child: Center(
            child: AspectRatio(
                aspectRatio: 4 / 3,
                child: ClipRect(
                    child: RotatedBox(
                        quarterTurns: turns,
                        child: LayoutBuilder(builder: (ctx, box) {
                          final scale = math.min(
                              3.5,
                              math.min(box.maxWidth / region.width,
                                  box.maxHeight / region.height));
                          final shift = box.biggest.center(Offset.zero) -
                              region.center * scale;
                          Offset at(Offset p) => p * scale + shift;
                          final selected = Rect.fromPoints(
                                  at(here.topLeft), at(here.bottomRight))
                              .inflate(4);
                          // Place badges clear of the symbol and other badges.
                          final badges = <Rect>[];
                          final pins = <({
                            int index,
                            PipeTrace part,
                            Offset anchor,
                            Rect box
                          })>[];
                          for (final n in others) {
                            final anchor = at(n.pos);
                            final radius = math.min(
                                38.0,
                                math.max(
                                    19.0,
                                    _region(n.part).shortestSide * scale / 2 +
                                        14));
                            Rect? best;
                            var bestScore = double.infinity;
                            for (final dir in const [
                              Offset(0, 1),
                              Offset(1, 0),
                              Offset(-1, 0),
                              Offset(0, -1),
                              Offset(1, 1),
                              Offset(-1, -1)
                            ]) {
                              final pos = anchor + dir * (radius + 4);
                              final badge = Rect.fromCenter(
                                  center: Offset(
                                      pos.dx.clamp(22.0,
                                          math.max(22.0, box.maxWidth - 22.0)),
                                      pos.dy.clamp(
                                          22.0,
                                          math.max(
                                              22.0, box.maxHeight - 22.0))),
                                  width: 44,
                                  height: 44);
                              double overlap(Rect rect) {
                                final common = badge.intersect(rect);
                                return common.isEmpty
                                    ? 0
                                    : common.width * common.height;
                              }

                              // A clamped badge at the edge can cover the
                              // arrowhead itself. Keep both comparison
                              // markers clear of the two source locations.
                              final covered = this.badge == null ? 0.0 :
                                  others.fold<double>(0, (cost, point) =>
                                      cost + math.max(0.0, 27 -
                                          (badge.center - at(point.pos)).distance));
                              final clearance = focusPipe
                                  ? math.max(0.0, 30 - (badge.center - anchor).distance) * 100
                                  : 0.0;
                              final score = clearance + covered * 100 + (badge.center - anchor).distance +
                                  overlap(selected) +
                                  badges.fold<double>(
                                      0, (sum, rect) => sum + overlap(rect));
                              if (score < bestScore) {
                                best = badge;
                                bestScore = score;
                              }
                            }
                            badges.add(best!);
                            pins.add((
                              index: n.i,
                              part: n.part,
                              anchor: anchor,
                              box: best
                            ));
                          }
                          return InteractiveViewer(
                              minScale: 1,
                              maxScale: 5,
                              child: Stack(
                                  fit: StackFit.expand,
                                  clipBehavior: Clip.hardEdge,
                                  children: [
                                    Positioned(
                                        left: shift.dx,
                                        top: shift.dy,
                                        width: size.width * scale,
                                        height: size.height * scale,
                                        child: Image.memory(
                                            drawing.displayImage,
                                            fit: BoxFit.fill,
                                            filterQuality: FilterQuality.high)),
                                    if (!originalOnly) IgnorePointer(
                                        child: CustomPaint(
                                            painter: _MapMarkers(focusPipe ? null : selected, [
                                      for (final p in strokes)
                                        (
                                          at(Offset(p.x1, p.y1)),
                                          at(Offset(p.x2, p.y2))
                                        )
                                    ], [
                                      for(final p in emphasized)(at(Offset(p.x1,p.y1)),at(Offset(p.x2,p.y2)))
                                    ], [
                                      for (final p in strokes)
                                        if(p.info.flowMark case final mark? when mark.visible && p.length>0 && (!focusPipe || p==current))
                                          ...[() {
                                            final a=Offset(p.x1,p.y1),b=Offset(p.x2,p.y2);
                                            final pos=at(mark.position(a,b)),axis=mark.axis(a,b);
                                            return (pos-axis*8,pos+axis*8);
                                          }()],
                                      for (final p in arrows) (at(Offset(p.x1,p.y1)),at(Offset(p.x2,p.y2)))
                                    ], [
                                      for (final pin in pins)
                                        (pin.anchor, pin.box.center)
                                    ]))),
                                    if (!originalOnly) for (final pin in pins)
                                      Positioned.fromRect(
                                          rect: pin.box,
                                          child: RotatedBox(
                                              quarterTurns: -turns,
                                              child: Tooltip(
                                                  message: name(pin.part),
                                                  child: Semantics(
                                                      button: true,
                                                      label: name(pin.part),
                                                      child: InkWell(
                                                          onTap: () =>
                                                              go(pin.part),
                                                          child: Center(
                                                              child: Container(
                                                                  alignment:
                                                                      Alignment
                                                                          .center,
                                                                  width: 24,
                                                                  height: 24,
                                                                  decoration: BoxDecoration(
                                                                      shape: BoxShape
                                                                          .circle,
                                                                      color: const Color(
                                                                          0xff283842),
                                                                      border: Border.all(
                                                                          color: Colors.white,
                                                                          width: 1.5)),
                                                                  child: FittedBox(
                                                                      fit: BoxFit.scaleDown,
                                                                      child: Text(badge?.call(pin.index) ?? '${pin.index + 1}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700))))))))))
                                  ]));
                        }))))));
  }
}

class _MapMarkers extends CustomPainter {
  const _MapMarkers(this.selected, this.strokes, this.emphasized, this.arrows, this.leaders);
  final List<(Offset,Offset)> arrows;
  final List<(Offset, Offset)> strokes, emphasized;
  final Rect? selected;
  final List<(Offset, Offset)> leaders;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..style = PaintingStyle.stroke;
    for (final (start, end) in strokes) {
      canvas.drawLine(
          start,
          end,
          pen
            ..color = const Color(0xAA007C98)
            ..strokeWidth = 5
            ..strokeCap = StrokeCap.round);
    }
    for(final (a,b) in emphasized) {
      canvas.drawLine(a,b,pen..strokeWidth=5..color=const Color(0xff28444d));
      canvas.drawLine(a,b,pen..strokeWidth=2.4..color=const Color(0xffffc36e));
    }
    for (final (a,b) in arrows) {
      drawPidFlowArrow(canvas,a,b,const Color(0xff00536b),Colors.white,sourceMark:true);
    }
    for (final (start, end) in leaders) {
      canvas.drawLine(
          start,
          end,
          pen
            ..color = Colors.white
            ..strokeWidth = 3);
      canvas.drawLine(
          start,
          end,
          pen
            ..color = const Color(0xff283842)
            ..strokeWidth = 1.2);
    }
    // A box around a sloped pipe can cover its tag or a nearby arrow.
    final box = selected;
    if (box == null) return;
    final outline = RRect.fromRectAndRadius(box, const Radius.circular(5));
    canvas.drawRRect(
        outline,
        pen
          ..color = const Color(0xff322414)
          ..strokeWidth = 4);
    canvas.drawRRect(
        outline,
        pen
          ..color = const Color(0xffffc46d)
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_MapMarkers old) =>
      selected != old.selected ||
      emphasized!=old.emphasized || arrows!=old.arrows ||
      leaders != old.leaders ||
      strokes != old.strokes;
}

/// Starts in the same orientation and crop as the paper. Orbit is local to
/// this view, so inspecting a valve cannot rotate the saved drawing.
class PidPathModel extends StatefulWidget {
  const PidPathModel(
      {super.key,
      required this.mesh,
      required this.pins,
      required this.current,
      required this.frame,
      required this.turns,
      required this.pl,
      this.startInPerspective=false, required this.select});
  final bool startInPerspective;
  final PipeMesh mesh;
  final List<PipeTrace> pins;
  final PipeTrace current;
  final Rect frame;
  final int turns;
  final bool pl;
  final ValueChanged<PipeTrace> select;
  @override
  State<PidPathModel> createState() => _PidPathModelState();
}

class _PidPathModelState extends State<PidPathModel> {
  late double yaw=widget.startInPerspective ? -.18 : 0;
  late double pitch=widget.startInPerspective ? 1.05 : PipeModelPainter.sheetPitch;
  double zoom=1, startZoom=1;
  Offset pan = Offset.zero;
  void zoomAt(double requested, Offset previousFocus, Offset nextFocus, Size viewport) {
    final next = requested.clamp(.6, 4.0);
    final center = viewport.center(Offset.zero);
    pan = (pan + center - previousFocus) * (next / zoom) + nextFocus - center;
    zoom = next;
  }
  bool get aligned => yaw == 0 && pitch == PipeModelPainter.sheetPitch;
  void reset() => setState(() {
        yaw = 0;
        pitch = PipeModelPainter.sheetPitch;
        zoom = 1;
        pan = Offset.zero;
      });
  @override
  Widget build(BuildContext context) => ColoredBox(
      color: const Color(0xff111b26),
      child: Center(
          child: AspectRatio(
              aspectRatio: 4 / 3,
              child: LayoutBuilder(builder: (context, box) {
                final odd = widget.turns.isOdd;
                final frame = Rect.fromCenter(
                    center: widget.frame.center,
                    width: math.max(widget.frame.width,
                        (odd ? box.maxHeight : box.maxWidth) / 3.5),
                    height: math.max(widget.frame.height,
                        (odd ? box.maxWidth : box.maxHeight) / 3.5));
                final painter = PipeModelPainter(
                    widget.mesh,
                    yaw + widget.turns * PipeModelPainter.sheetPitch,
                    pitch,
                    zoom,
                    pan: pan,
                    drawingFrame: aligned ? frame : null,
                    numberedParts:widget.pins, selected: widget.current,
                    polish: widget.pl);
                return Stack(fit: StackFit.expand, children: [
                  Listener(
                    onPointerSignal: (event) {
                      if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
                      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
                        setState(() => zoomAt(zoom * math.exp(-event.scrollDelta.dy * .0015),
                            event.localPosition, event.localPosition, box.biggest));
                      });
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: reset,
                      onTapUp: (event) {
                        final p = painter.pick(event.localPosition);
                        if (p != null) widget.select(p);
                      },
                      onScaleStart: (_) => startZoom = zoom,
                      onScaleUpdate: (g) => setState(() {
                            if (g.pointerCount > 1 || g.scale != 1) {
                              zoomAt(startZoom * g.scale, g.localFocalPoint - g.focalPointDelta,
                                  g.localFocalPoint, box.biggest);
                            } else {
                              yaw += g.focalPointDelta.dx * .008;
                              pitch = (pitch - g.focalPointDelta.dy * .008)
                                  .clamp(-1.55, PipeModelPainter.sheetPitch);
                            }
                          }),
                      child: ClipRect(
                          child: CustomPaint(
                              key: const ValueKey('pid-path-model'),
                              painter: painter)))),
                  if (!aligned || zoom != 1 || pan != Offset.zero)
                    Positioned(
                        right: 8,
                        top: 8,
                        child: IconButton.filledTonal(
                            tooltip: widget.pl
                                ? 'Ustaw jak na schemacie'
                                : 'Align with drawing',
                            onPressed: reset,
                            icon: const Icon(Icons.center_focus_strong))),
                ]);
              }))));
}
