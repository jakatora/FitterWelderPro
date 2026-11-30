import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_info.dart';
import 'pid_mesh.dart';
import 'pid_pump_flow.dart';
import 'pid_reader.dart';
import 'pid_viewport.dart';

class PidFlowView extends StatefulWidget {
  const PidFlowView(
      {super.key,
      required this.flow,
      this.quarterTurns = 0,
      this.initialStep = 0,
      required this.drawing,
      required this.radius,
      required this.boreScale,
      required this.inspect,
      required this.industry});
  final PidPumpFlow flow;
  final int quarterTurns;
  final int initialStep;
  final PidDrawing drawing;
  final double radius;
  final PidBoreScale boreScale;
  final ValueChanged<PipeTrace> inspect;
  final PidIndustry industry;
  @override
  State<PidFlowView> createState() => _PidFlowViewState();
}

class _PidFlowViewState extends State<PidFlowView> {
  late final mesh = PipeMesh(widget.flow.parts,
      referenceRadius: widget.radius, boreScale: widget.boreScale, industry: widget.industry);
  late int current = widget.initialStep;
  bool source = false, orbit = false;
  Offset pan = Offset.zero;
  late final Rect frame = _flowFrame(flow, widget.drawing);
  double yaw = -.11, pitch = 1.12, zoom = 1, initialZoom = 1;
  PidPumpFlow get flow => widget.flow;
  bool get pl => context.language == AppLanguage.pl;
  String tr(String pol, String en) => pl ? pol : en;
  late final rowKeys = [for (final _ in flow.steps) GlobalKey()];
  @override
  void initState() {
    super.initState();
    if (current > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final row = rowKeys[current].currentContext;
        if (row != null) Scrollable.ensureVisible(row, alignment: .5);
      });
    }
  }

  void choose(int index) {
    setState(() => current = index);
    final row = rowKeys[index].currentContext;
    if (row != null) {
      Scrollable.ensureVisible(row, alignment: .5, duration: const Duration(milliseconds: 160));
    }
  }

  String sideLabel(PidFlowSide side) => switch (side) {
        PidFlowSide.suction => tr('Strona ssawna', 'Suction side'),
        PidFlowSide.discharge => tr('Strona tłoczna', 'Discharge side'),
        PidFlowSide.pump => tr('Pompa', 'Pump')
      };
  Widget marker(int i, bool active) {
    final step = flow.steps[i], colors = Theme.of(context).colorScheme;
    return CircleAvatar(
        radius: 15,
        backgroundColor: active ? colors.primary : colors.surfaceContainerHighest,
        foregroundColor: active ? colors.onPrimary : colors.onSurfaceVariant,
        child: Text(step.header ? (i == 0 ? 'A' : 'B') : '${i + 1}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)));
  }

  Widget sequence({bool inSheet = false}) => SingleChildScrollView(
      key: const ValueKey('flow-list'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Column(
          children: List.generate(flow.steps.length, (i) {
        final step = flow.steps[i], active = i == current;
        final details = flow.description(step, pl);
        return ListTile(
            key: inSheet ? null : rowKeys[i],
            leading: marker(i, active),
            selected: active,
            selectedTileColor: Theme.of(context).colorScheme.primary.withValues(alpha: .09),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            title: Text(step.title(pl)),
            subtitle: details.isEmpty ? null : Text(details),
            onTap: () {
              choose(i);
              if (inSheet) Navigator.pop(context);
            });
      })));
  Widget controls(bool compact) {
    final step = flow.steps[current];
    return Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (compact) ...[
                Text(step.title(pl), style: Theme.of(context).textTheme.titleMedium),
                Text(flow.description(step, pl)),
                const SizedBox(height: 4),
              ],
              Row(children: [
                IconButton(
                    tooltip: tr('Poprzedni element', 'Previous part'),
                    onPressed: current == 0 ? null : () => choose(current - 1),
                    icon: const Icon(Icons.arrow_back)),
                Expanded(
                    child: compact
                        ? TextButton(
                            onPressed: () => showModalBottomSheet<void>(
                                context: context,
                                showDragHandle: true,
                                builder: (_) => SafeArea(child: sequence(inSheet: true))),
                            child: Text(
                                '${current + 1} / ${flow.steps.length} · ${sideLabel(step.side)}'))
                        : Text('${current + 1} / ${flow.steps.length} · ${sideLabel(step.side)}',
                            textAlign: TextAlign.center)),
                IconButton(
                    tooltip: tr('Następny element', 'Next part'),
                    onPressed: current == flow.steps.length - 1 ? null : () => choose(current + 1),
                    icon: const Icon(Icons.arrow_forward)),
              ])
            ]));
  }

  Widget model() {
    final step = flow.steps[current];
    final painter = PipeModelPainter(
        mesh,
        (orbit ? yaw : 0) + widget.quarterTurns * PipeModelPainter.sheetPitch,
        orbit ? pitch : PipeModelPainter.sheetPitch,
        zoom,
        drawingFrame: orbit ? null : frame,
        pan: orbit ? Offset.zero : pan,
        selected: step.part,
        showLabels: false,
        flow: flow,
        flowStep: step,
        polish: pl);
    return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) {
            GestureBinding.instance.pointerSignalResolver.register(e, (_) {
              setState(() => zoom = (zoom * math.exp(-e.scrollDelta.dy * .0015)).clamp(.5, 4));
            });
          }
        },
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: () => setState(() {
                  orbit = false;
                  pan = Offset.zero;
                  yaw = -.11;
                  pitch = 1.12;
                  zoom = 1;
                }),
            onTapUp: (e) {
              final part = painter.pick(e.localPosition);
              final i = flow.steps.indexWhere((s) => s.part == part);
              if (i >= 0) {
                choose(i);
              } else if (part != null) {
                widget.inspect(part);
              }
            },
            onScaleStart: (_) => initialZoom = zoom,
            onScaleUpdate: (g) => setState(() {
                  if (orbit) {
                    yaw += g.focalPointDelta.dx * .014;
                    pitch = (pitch - g.focalPointDelta.dy * .012)
                        .clamp(.1, PipeModelPainter.sheetPitch);
                  } else {
                    pan += g.focalPointDelta;
                  }
                  zoom = (initialZoom * g.scale).clamp(.5, 4);
                }),
            child: CustomPaint(
                key: const ValueKey('pump-flow-model'),
                painter: painter,
                child: const SizedBox.expand())));
  }

  Widget scene() => ColoredBox(
      color: const Color(0xff111b26),
      child: Center(
          child: AspectRatio(
              aspectRatio: 4 / 3,
              child: ClipRect(
                  child: source
                      ? RotatedBox(
                          quarterTurns: widget.quarterTurns,
                          child: _FlowPhoto(
                              flow: flow,
                              drawing: widget.drawing,
                              step: flow.steps[current],
                              frame: frame,
                              zoom: zoom,
                              pan: switch (widget.quarterTurns % 4) {
                                1 => Offset(pan.dy, -pan.dx),
                                2 => -pan,
                                3 => Offset(-pan.dy, pan.dx),
                                _ => pan
                              }))
                      : model()))));
  void explain() => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
              title: Text(tr('Jak czytać przepływ', 'Reading the flow path')),
              content: SingleChildScrollView(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(tr(
                        'A oznacza kolektor po stronie ssawnej, B po stronie tłocznej. Strzałki pokazują kierunek wynikający z króćców wybranej pompy.',
                        'A marks the suction header and B the discharge header. The arrows follow the direction established by the pump ports.')),
                    const SizedBox(height: 12),
                    Text(tr(
                        'Położenie zaworów i rzeczywisty przepływ podczas pracy wymagają danych z instalacji.',
                        'Operating valve positions and actual flow require plant data.')),
                    const SizedBox(height: 12),
                    if (widget.boreScale.maximum > 0)
                      Text(widget.boreScale.outer
                          ? tr(
                              'Grubości rur na modelu zachowują proporcje podanych średnic zewnętrznych.',
                              'Pipe widths follow the recorded outside-diameter ratios.')
                          : tr(
                              'Szerokości rur na modelu zachowują proporcje średnic nominalnych DN.',
                              'Pipe widths follow the nominal DN ratios.')),
                    Text(tr('Rozstaw urządzeń i wysokości są poglądowe.',
                        'Equipment spacing and elevations are illustrative.')),
                    Text(tr(
                        'Przerywana kreska łączy króciec modelu z miejscem przyłączenia na schemacie.',
                        'A dashed guide connects the model nozzle to its attachment point on the drawing.')),
                  ])),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Zamknij', 'Close')))
              ]));
  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(
                    MediaQuery.sizeOf(context).width < 480
                        ? flow.pump.info.tag
                        : tr('Przepływ · ${flow.pump.info.tag}', 'Flow · ${flow.pump.info.tag}'),
                    maxLines: 1),
                actions: [
                  if (!source)
                    IconButton(
                        tooltip: orbit
                            ? tr('Ustaw jak na rysunku', 'Align with drawing')
                            : tr('Obróć model 3D', 'Orbit 3D model'),
                        icon: Icon(
                            orbit ? Icons.screen_rotation_alt_outlined : Icons.threed_rotation),
                        onPressed: () => setState(() => orbit = !orbit)),
                  Tooltip(
                      message: source
                          ? tr('Pokaż model 3D', 'Show 3D model')
                          : tr('Pokaż na P&ID', 'Show on P&ID'),
                      child: TextButton.icon(
                          icon: Icon(source ? Icons.view_in_ar : Icons.layers_outlined, size: 18),
                          label: Text(source ? '3D' : 'P&ID'),
                          onPressed: () => setState(() {
                                source = !source;
                                orbit = false;
                              }))),
                  IconButton(
                      tooltip: tr('Jak czytać przepływ', 'Reading the flow path'),
                      onPressed: explain,
                      icon: const Icon(Icons.info_outline))
                ]),
            body: SafeArea(child: LayoutBuilder(builder: (ctx, box) {
              if (box.maxWidth >= 760 ||
                  box.maxWidth >= 610 && box.maxHeight < box.maxWidth * .68) {
                return Row(children: [
                  Expanded(child: scene()),
                  SizedBox(
                      width: math.min(box.maxWidth * .38, 360),
                      child: Column(children: [
                        Expanded(child: sequence()),
                        const Divider(height: 1),
                        controls(false)
                      ]))
                ]);
              }
              if (box.maxHeight - box.maxWidth * .75 >= 205) {
                return Column(children: [
                  AspectRatio(aspectRatio: 4 / 3, child: scene()),
                  Expanded(child: sequence()),
                  const Divider(height: 1),
                  controls(false)
                ]);
              }
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Expanded(child: scene()), controls(true)]);
            }))));
  }
}

Rect _flowFrame(PidPumpFlow flow, PidDrawing drawing) {
  final legs = [...flow.suction, ...flow.discharge];
  var region = Rect.fromPoints(legs.first.start, legs.first.end);
  for (final leg in legs) {
    region = region.expandToInclude(Rect.fromPoints(leg.start, leg.end));
  }
  return region
      .inflate(28)
      .intersect(Rect.fromLTWH(0, 0, drawing.width.toDouble(), drawing.height.toDouble()));
}

class _FlowPhoto extends StatelessWidget {
  const _FlowPhoto(
      {required this.flow,
      required this.drawing,
      required this.step,
      required this.frame,
      required this.zoom,
      required this.pan});
  final PidPumpFlow flow;
  final PidDrawing drawing;
  final PidFlowStep step;
  final Rect frame;
  final double zoom;
  final Offset pan;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      final scale = zoom * math.min(box.maxWidth / frame.width, box.maxHeight / frame.height);
      final shift = box.biggest.center(Offset.zero) + pan - frame.center * scale;
      return Stack(clipBehavior: Clip.hardEdge, children: [
        Positioned(
            left: shift.dx,
            top: shift.dy,
            width: drawing.width * scale,
            height: drawing.height * scale,
            child: Image.memory(drawing.displayImage,
                fit: BoxFit.fill, filterQuality: FilterQuality.medium)),
        Positioned.fill(
            child: CustomPaint(
                key: const ValueKey('pump-flow-source'),
                painter: _PhotoOverlay(flow, step, shift, scale)))
      ]);
    });
  }
}

class _PhotoOverlay extends CustomPainter {
  const _PhotoOverlay(this.flow, this.step, this.shift, this.scale);
  final PidPumpFlow flow;
  final PidFlowStep step;
  final Offset shift;
  final double scale;
  @override
  void paint(Canvas canvas, Size size) {
    Offset at(Offset p) => p * scale + shift;
    for (final (legs, color) in [
      (flow.suction, const Color(0xba00679b)),
      (flow.discharge, const Color(0xbab74e00))
    ]) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      for (final l in legs.where((l) => l.part.info.kind == PidKind.pipe)) {
        final a = at(l.start), b = at(l.end);
        canvas.drawLine(a, b, paint);
        drawPidFlowArrow(canvas, a, b, color.withAlpha(255), Colors.white);
      }
    }
    final p = step.part;
    final rect = step.anchor != null
        ? Rect.fromCircle(center: step.anchor!, radius: 8)
        : p.info.evidence ?? Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).inflate(4);
    final mark = RRect.fromRectAndRadius(
        Rect.fromPoints(at(rect.topLeft), at(rect.bottomRight)).inflate(3),
        const Radius.circular(5));
    for (final (width, color) in [(4.5, Colors.white), (2.2, const Color(0xff352300))]) {
      canvas.drawRRect(
          mark,
          Paint()
            ..color = color
            ..strokeWidth = width
            ..style = PaintingStyle.stroke);
    }
  }

  @override
  bool shouldRepaint(_PhotoOverlay old) =>
      old.step != step || old.flow != flow || old.scale != scale || old.shift != shift;
}
