import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'pid_reader.dart';
import 'pid_info.dart';
import 'pid_mesh.dart';
import 'pid_pump_flow.dart';
import 'pid_evrb_mesh.dart';

Rect drawingRect(Size size, PidDrawing drawing) {
  final fitted =
      applyBoxFit(BoxFit.contain, Size(drawing.width.toDouble(), drawing.height.toDouble()), size);
  return Alignment.center.inscribe(fitted.destination, Offset.zero & size);
}

class DrawingCaptions extends CustomPainter {
  DrawingCaptions(this.drawing, this.captions);
  final PidDrawing drawing;
  final Map<Rect, String> captions;

  @override
  void paint(Canvas canvas, Size size) {
    final area = drawingRect(size, drawing);
    if (area.width < 36) return;
    final scale = area.width / drawing.width;
    final placed = <Rect>[];
    for (final entry in captions.entries) {
      final anchor = area.topLeft + entry.key.bottomCenter * scale;
      final text = TextPainter(
        text: TextSpan(
            text: entry.value,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            )),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: math.min(area.width - 16, 174));
      final left = (anchor.dx - text.width / 2).clamp(area.left, area.right - text.width - 10);
      for (final top in [anchor.dy + 2, anchor.dy - entry.key.height * scale - text.height - 8]) {
        final bounds = Rect.fromLTWH(left.toDouble(), top, text.width + 10, text.height + 5);
        if (!area.contains(bounds.topLeft) ||
            bounds.bottom > area.bottom ||
            placed.any((other) => other.inflate(2).overlaps(bounds))) {
          continue;
        }
        canvas.drawRRect(RRect.fromRectAndRadius(bounds, const Radius.circular(4)),
            Paint()..color = const Color(0xf0264248));
        text.paint(canvas, bounds.topLeft + const Offset(5, 2));
        placed.add(bounds);
        break;
      }
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(DrawingCaptions old) => old.drawing != drawing || old.captions != captions;
}

class TraceOverlay extends CustomPainter {
  TraceOverlay(this.drawing, this.traces, this.start, [this.selected]);
  final PipeTrace? selected;
  final PidDrawing drawing;
  final List<PipeTrace> traces;
  final Offset? start;

  @override
  void paint(Canvas canvas, Size size) {
    final area = drawingRect(size, drawing);
    final scale = area.width / drawing.width;
    Offset point(double x, double y) => area.topLeft + Offset(x, y) * scale;
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (final line in traces) {
      final a = point(line.x1, line.y1), b = point(line.x2, line.y2);
      if (line.info.kind == PidKind.equipment) {
        canvas.drawRect(
            Rect.fromPoints(a, b),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = const Color(0xff57dbd1));
        continue;
      }
      canvas.drawLine(
          a,
          b,
          paint
            ..color = const Color(0xFF043C4B)
            ..strokeWidth = 4);
      canvas.drawLine(
          a,
          b,
          paint
            ..color = selected != null &&
                    selected!.info.route.isNotEmpty &&
                    line.info.route == selected!.info.route
                ? const Color(0xffffbd62)
                : const Color(0xFF64FFE5)
            ..strokeWidth = 1.7);
    }
    if (selected case final t?) {
      final a = point(t.x1, t.y1), b = point(t.x2, t.y2);
      paint
        ..color = const Color(0xffffa022)
        ..strokeWidth = 4;
      if (t.info.kind == PidKind.equipment) {
        canvas.drawRect(
            Rect.fromPoints(a, b),
            Paint()
              ..color = paint.color
              ..strokeWidth = 3
              ..style = PaintingStyle.stroke);
      } else {
        canvas.drawLine(a, b, paint);
      }
      final e = t.info.evidence;
      if (e != null) {
        canvas.drawRect(
            Rect.fromPoints(point(e.left, e.top), point(e.right, e.bottom)),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = const Color(0xffffab33));
      }
    }
    for(final t in traces){
      final mark=t.info.flowMark;
      if(t.info.kind!=PidKind.pipe || mark==null || !mark.visible || t.length<=0)continue;
      final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2), pos=mark.position(a,b), axis=mark.axis(a,b);
      final p=point(pos.dx,pos.dy);
      drawPidFlowArrow(canvas,p-axis*7,p+axis*7,const Color(0xffffcf85),const Color(0xff25231f),sourceMark:true);
    }
    if (start != null) {
      canvas.drawCircle(point(start!.dx, start!.dy), 5, paint..color = Colors.deepOrange);
    }
  }

  @override
  bool shouldRepaint(TraceOverlay old) =>
      drawing != old.drawing ||
      traces != old.traces ||
      start != old.start ||
      selected != old.selected;
}

class PipeModelPainter extends CustomPainter {
  PipeModelPainter(this.mesh, this.yaw, this.pitch, this.zoom,
      {this.selected,
      this.centerOnSelection = false,
      this.polish = true,
      this.closeUp = false,
      this.showLabels = true,
      this.nozzleLabelsOnly = false,
      this.numberedParts,
      this.fitVector = false,
      this.sheetOnly = false,
      this.sheet,
      this.sheetSize,
      this.flow,
      this.flowStep,
      this.drawingFrame,
      this.pan = Offset.zero});
  // A source-aligned camera fits this rectangle in drawing coordinates.
  static const sheetPitch = math.pi / 2;
  final Rect? drawingFrame;
  final PidPumpFlow? flow;
  final PidFlowStep? flowStep;
  final bool sheetOnly;
  final ui.Image? sheet;
  final Size? sheetSize;
  final Offset pan;
  Matrix4? _sheetToCanvas;
  Offset? drawingAt(Offset screen) {
    final inverse = _sheetToCanvas == null ? null : Matrix4.tryInvert(_sheetToCanvas!);
    if (inverse == null || sheetSize == null) return null;
    final pos = MatrixUtils.transformPoint(inverse, screen);
    return (Offset.zero & sheetSize!).contains(pos) ? pos : null;
  }

  final PipeMesh mesh;
  final double yaw, pitch, zoom;
  final PipeTrace? selected;
  final List<PipeTrace>? numberedParts;
  final bool polish, closeUp, showLabels, nozzleLabelsOnly, fitVector, centerOnSelection;
  final _hits = <({PipeTrace line, Path path, EvrbMember? member})>[];
  final labelPositions = <PipeTrace, Offset>{};
  bool related(PipeTrace t) =>
      selected != null &&
      (selected == t ||
          (flow == null &&
              selected!.info.route.isNotEmpty &&
              selected!.info.route == t.info.route));
  EvrbMember? memberAt(Offset p) =>
      _hits.reversed.where((f) => f.path.contains(p)).firstOrNull?.member;
  PipeTrace? pick(Offset p) {
    for (final item in _hits.reversed) {
      if (item.path.contains(p)) return item.line;
    }
    for (final item in _hits.reversed) {
      if (item.path.getBounds().inflate(3).contains(p) && item.path.getBounds().longestSide < 48) {
        return item.line;
      }
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _hits.clear();
    labelPositions.clear();
    _sheetToCanvas = null;
    if ((mesh.parts.isEmpty && sheet == null) || size.isEmpty) return;
    final rad = mesh.radius;
    final t = selected;
    final focus = fitVector && !closeUp && sheet == null ? mesh.vectorBounds : null;
    final bounds = closeUp && t != null
        ? Rect.fromPoints(Offset(t.x1, t.y1), Offset(t.x2, t.y2)).inflate(rad * 6)
        : focus ?? mesh.bounds;
    final cy = math.cos(yaw), sy = math.sin(yaw), sp = math.sin(pitch), cp = math.cos(pitch);
    ({Offset pos, double depth}) rotate(ModelPoint p) {
      final x = p.x - bounds.center.dx, y = p.y - bounds.center.dy, v = x * sy + y * cy;
      return (pos: Offset(x * cy - y * sy, v * sp - p.z * cp), depth: v * cp + p.z * sp);
    }

    Rect? projectedBounds;
    final branch = flow == null
        ? null
        : {flow!.pump, ...flow!.suction.map((l) => l.part), ...flow!.discharge.map((l) => l.part)};
    for (final solid in mesh.tubes) {
      if (branch != null && !branch.contains(solid.line)) continue;
      if (focus != null && solid.line.info.vectorKey.isEmpty) continue;
      if (closeUp && t != null && solid.line != t) continue;
      for (final ring in [solid.a, solid.b]) {
        for (final vertex in ring) {
          final p = rotate(vertex).pos;
          final point = Rect.fromPoints(p, p);
          projectedBounds = projectedBounds?.expandToInclude(point) ?? point;
        }
      }
    }
    final marks = mesh.parts
        .where((line) => line.info.kind == PidKind.drawingMark && (!closeUp || t == line));
    for (final mark in marks) {
      if (focus != null) continue;
      final pos = rotate((x: (mark.x1 + mark.x2) / 2, y: (mark.y1 + mark.y2) / 2, z: 0.0)).pos;
      final box = Rect.fromCenter(center: pos, width: mark.length, height: mark.length);
      projectedBounds = projectedBounds?.expandToInclude(box) ?? box;
    }
    final paper = sheetSize;
    if (sheet != null && paper != null) {
      for (final edge in [
        Offset.zero,
        Offset(paper.width, 0),
        Offset(0, paper.height),
        Offset(paper.width, paper.height)
      ]) {
        final p = rotate((x: edge.dx, y: edge.dy, z: 0)).pos;
        final box = Rect.fromPoints(p, p);
        projectedBounds = projectedBounds?.expandToInclude(box) ?? box;
      }
    }
    if (projectedBounds == null) return;
    final frame = drawingFrame;
    final centre = frame != null
        ? rotate((x: frame.center.dx, y: frame.center.dy, z: 0.0)).pos
        : centerOnSelection && t != null
            ? rotate((x: (t.x1 + t.x2) / 2, y: (t.y1 + t.y2) / 2, z: rad)).pos
            : projectedBounds.center;
    final scale = frame != null
        ? zoom *
            math.min(size.width / (frame.width * cy.abs() + frame.height * sy.abs()),
                size.height / (frame.width * sy.abs() + frame.height * cy.abs()))
        : zoom *
            math.min(
                size.width *
                    (sheet != null
                        ? .96
                        : showLabels
                            ? .85
                            : .72) /
                    math.max(1, projectedBounds.width),
                size.height *
                    (sheet != null
                        ? .94
                        : flow != null
                            ? .80
                            : .70) /
                    math.max(1, projectedBounds.height));
    final origin = size.center(Offset.zero) + pan;
    ({Offset pos, double depth}) project(ModelPoint p) {
      final point = rotate(p);
      return (pos: origin + (point.pos - centre) * scale, depth: point.depth);
    }

    final grid = Paint()..color = const Color(0xff253446);
    final side = math.max(bounds.longestSide, 1) * .58;
    Offset floor(double x, double y) =>
        project((x: x + bounds.center.dx, y: y + bounds.center.dy, z: -rad * 5)).pos;
    if (sheet == null && !nozzleLabelsOnly) {
      for (var i = -5; i <= 5; i++) {
        final k = side * i / 5;
        canvas.drawLine(floor(-side, k), floor(side, k), grid);
        canvas.drawLine(floor(k, -side), floor(k, side), grid);
      }
    }
    if (sheet != null && paper != null) {
      final o = project((x: 0, y: 0, z: 0)).pos;
      final axisX = Offset(cy, sy * sp) * scale, axisY = Offset(-sy, cy * sp) * scale;
      final transform = Matrix4.identity()
        ..setEntry(0, 0, axisX.dx)
        ..setEntry(1, 0, axisX.dy)
        ..setEntry(0, 1, axisY.dx)
        ..setEntry(1, 1, axisY.dy)
        ..setEntry(0, 3, o.dx)
        ..setEntry(1, 3, o.dy);
      _sheetToCanvas = transform;
      canvas.save();
      canvas.transform(transform.storage);
      canvas.drawImageRect(
          sheet!,
          Rect.fromLTWH(0, 0, sheet!.width.toDouble(), sheet!.height.toDouble()),
          Offset.zero & paper,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..color = sheetOnly ? Colors.white : const Color(0xcaffffff));
      canvas.restore();
      if (sheetOnly) return;
    }
    for (final guide in mesh.spanGuides) {
      if (closeUp) continue;
      final a = project(guide.from).pos, b = project(guide.to).pos, delta = b - a;
      final length = delta.distance;
      if (length < 1) continue;
      final direction = delta / length;
      final ink = Paint()
        ..color = const Color(0xffb1bfca)
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round;
      for (double step = 0; step < length; step += 7) {
        canvas.drawLine(a + direction * step, a + direction * math.min(length, step + 3.8), ink);
      }
    }
    final faces = <({Path path, double depth, Color color, PipeTrace part, EvrbMember? member})>[];
    for (final t in mesh.tubes) {
      final line = t.line;
      final member = mesh.evrbMembers[t];
      final colors = [
        switch (line.ink) {
          TraceInk.red => const Color(0xffff8070),
          TraceInk.ochre => const Color(0xffefbb65),
          TraceInk.blue => const Color(0xff72b7ff),
          TraceInk.green => const Color(0xff7ad78e),
          TraceInk.olive => const Color(0xffc3bb60),
          _ => const Color(0xff58cdc7)
        },
        const Color(0xffb7cbd5),
        const Color(0xff48cbb8),
        const Color(0xffff9b40),
        const Color(0xff698599),
        const Color(0xff7cbded),
        const Color(0xff273440),
        const Color(0xff8198a6),
        const Color(0xffc1cbd2),
        const Color(0xff62676c),
        const Color(0xff34404a),
        const Color(0xffcc4942),
        const Color(0xff50b6a0),
        const Color(0xff477da3),
        const Color(0xffe0e1df), // EVRB machined steel block
        const Color(0xffe9e9e6), // polished cartridge steel
        const Color(0xffc5c7c6), // satin steel
        const Color(0xffd0c64a), // SVA 148B5035 catalog finish
      ];
      var base = colors[t.material];
      if (selected != null && numberedParts == null && !related(line)) {
        base = Color.lerp(base, const Color(0xff344456), flow == null ? .58 : .23)!;
      }
      if (selected == line) {
        base = Color.lerp(base, const Color(0xffffd886), .42)!;
      }
      final a = t.a.map(project).toList(), b = t.b.map(project).toList(), n = a.length;
      void face(List<({Offset pos, double depth})> points, double light) {
        if ((line.info.kind == PidKind.pipe ||
                line.info.kind == PidKind.valve ||
                pidFittingNames.containsKey(line.info.kind) ||
                line.info.kind == PidKind.evrb ||
                industrialFamilies.containsKey(line.info.kind)) &&
            points.length >= 3) {
          // Front-facing normal in camera space. Studio light is above and
          // to the left, so necks, bolt flats and port lips read at any angle.
          final u = points[1].pos - points[0].pos, v = points[2].pos - points[0].pos;
          final uz = (points[1].depth - points[0].depth) * scale;
          final vz = (points[2].depth - points[0].depth) * scale;
          final nx = u.dy * vz - uz * v.dy, ny = uz * v.dx - u.dx * vz;
          final nz = u.dx * v.dy - u.dy * v.dx;
          if ((line.info.kind == PidKind.evrb || line.info.kind == PidKind.pipe) && nz <= 0) return;
          final norm = math.sqrt(nx * nx + ny * ny + nz * nz);
          if (norm > 1e-8) {
            final dot = (-.47 * nx - .70 * ny + .53 * nz) * (nz >= 0 ? 1 : -1) / norm;
            light = .49 + .50 * math.max(0.0, dot);
            if (t.material == 15) {
              final x = nx * (nz >= 0 ? 1 : -1) / norm;
              final reflection = math.exp(-math.pow((x + .48) / .19, 2)) +
                  .74 * math.exp(-math.pow((x - .79) / .11, 2));
              light = (.20 + .47 * math.max(0.0, dot) + .44 * reflection).clamp(.12, 1.0);
            }
          }
        }
        faces.add((
          path: Path()..addPolygon(points.map((p) => p.pos).toList(), true),
          depth: points.fold<double>(0, (v, p) => v + p.depth) / points.length,
          color: Color.lerp(const Color(0xff19232d), base, light)!,
          member: member,
          part: line
        ));
      }

      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        face([a[i], a[j], b[j], b[i]], .66 + .30 * math.sin((i + .5) * 2 * math.pi / n));
      }
      if (t.capped) {
        face(line.info.kind == PidKind.evrb ? a.reversed.toList() : a, .64);
        face(b, .87);
      }
    }
    faces.sort((a, b) => a.depth.compareTo(b.depth));
    final brush = Paint();
    for (final f in faces) {
      brush.color = f.color;
      if (f.part.info.kind == PidKind.evrb ||
          f.part.info.kind == PidKind.pipe ||
          f.part.info.kind == PidKind.manhole ||
          f.part.info.kind == PidKind.blindFlange) {
        brush
          ..style = PaintingStyle.stroke
          ..strokeWidth = .55;
        canvas.drawPath(f.path, brush);
        brush.style = PaintingStyle.fill;
      }
      canvas.drawPath(f.path, brush);
      _hits.add((line: f.part, path: f.path, member: f.member));
    }
    for(final pipe in mesh.parts){
      final mark=pipe.info.flowMark;
      if(pipe.info.kind!=PidKind.pipe || mark==null || !mark.visible || pipe.length<=0)continue;
      final a=Offset(pipe.x1,pipe.y1),b=Offset(pipe.x2,pipe.y2);
      final p=mark.position(a,b),u=mark.axis(a,b),height=rad*mesh.bores.factor(pipe.info);
      final tail=project((x:p.dx-u.dx*5,y:p.dy-u.dy*5,z:height)).pos;
      final tip=project((x:p.dx+u.dx*5,y:p.dy+u.dy*5,z:height)).pos;
      drawPidFlowArrow(canvas,tail,tip,const Color(0xffffd08b),const Color(0xff211d1c),sourceMark:true);
    }
    if(numberedParts?.isNotEmpty==true) {
      for(final arrow in mesh.parts.where((p)=>p.info.kind==PidKind.flowArrow && p.info.source==PidSource.engineering)) {
        final a=project((x:arrow.x1,y:arrow.y1,z:0.0)).pos;
        final b=project((x:arrow.x2,y:arrow.y2,z:0.0)).pos;
        drawPidFlowArrow(canvas,a,b,const Color(0xffa9f2ff),const Color(0xff17212c),sourceMark:true);
      }
    }
    for (final mark in marks) {
      final pos = project((x: (mark.x1 + mark.x2) / 2, y: (mark.y1 + mark.y2) / 2, z: 0.0)).pos;
      if (!(Offset.zero & size).inflate(8).contains(pos)) continue;
      final diamond = Path()
        ..addPolygon([
          pos + const Offset(0, -6),
          pos + const Offset(6, 0),
          pos + const Offset(0, 6),
          pos + const Offset(-6, 0)
        ], true);
      canvas.drawPath(diamond, Paint()..color = const Color(0xff352c21));
      canvas.drawPath(
          diamond,
          Paint()
            ..color = const Color(0xffffca73)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
      canvas.drawCircle(pos, 1.4, Paint()..color = const Color(0xffffca73));
      labelPositions[mark] = pos;
      _hits.add((
        line: mark,
        path: Path()..addOval(Rect.fromCircle(center: pos, radius: 7)),
        member: null
      ));
    }
    if (flow case final path?) {
      Offset at(Offset p) => project((x: p.dx, y: p.dy, z: rad)).pos;
      for (final (legs, color) in [
        (path.suction, const Color(0xff8de4ff)),
        (path.discharge, const Color(0xffffca80))
      ]) {
        for (final leg in legs.where((leg) => leg.part.info.kind == PidKind.pipe)) {
          final a = at(leg.start), b = at(leg.end);
          drawPidFlowArrow(canvas, a, b, color, const Color(0xff17212c));
        }
      }
      // These pins mark the actual branch/header junctions, not an assumed
      // longitudinal flow direction in the common header.
      for (final (step, letter) in [
        (path.steps.first, 'A'),
        (path.steps.last, 'B'),
        if (flowStep != null && !flowStep!.header)
          (flowStep!, '${path.steps.indexOf(flowStep!) + 1}')
      ]) {
        final p = step.part;
        final anchor = at(step.anchor ?? Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2)),
            active = identical(step, flowStep);
        final clr = !step.header
            ? Colors.white
            : letter == 'A'
                ? const Color(0xff8de4ff)
                : const Color(0xffffca80);
        final pos = anchor + Offset(letter == 'B' ? -14 : 16, step.header ? -14 : -22);
        canvas.drawLine(
            anchor,
            pos,
            Paint()
              ..strokeWidth = 1.8
              ..color = clr);
        final pin = Path()..addOval(Rect.fromCircle(center: pos, radius: active ? 11 : 9));
        canvas.drawPath(pin, Paint()..color = const Color(0xff162532));
        canvas.drawPath(
            pin,
            Paint()
              ..color = clr
              ..style = PaintingStyle.stroke
              ..strokeWidth = active ? 2 : 1);
        final label = TextPainter(
            text: TextSpan(
                text: letter,
                style: TextStyle(
                    color: clr, fontFamily: 'Roboto', fontSize: 12, fontWeight: FontWeight.w700)),
            textDirection: TextDirection.ltr)
          ..layout();
        label.paint(canvas, pos - Offset(label.width / 2, label.height / 2));
        label.dispose();
        _hits.add((line: step.part, path: pin, member: null));
      }
    }
    if (numberedParts case final parts?) {
      final placed = <Rect>[];
      for (final (i,part) in parts.indexed) {
        final pos = project((x:(part.x1 + part.x2)/2,y:(part.y1+part.y2)/2,z:rad)).pos;
        if (!(Offset.zero & size).contains(pos)) continue;
        final active = identical(part,selected);
        final color = active ? const Color(0xffffca80) : Colors.white;
        Offset? badge;
        for (final d in const [Offset(0,-29),Offset(0,29),Offset(23,-30),Offset(-23,30),Offset(0,-54),Offset(0,54)]) {
          final candidate = pos+d, rect=Rect.fromCircle(center:candidate,radius:15);
          if ((Offset.zero & size).contains(rect.topLeft) && (Offset.zero & size).contains(rect.bottomRight) &&
              !placed.any((r)=>r.overlaps(rect))) {
            placed.add(rect); badge=candidate;break;
          }
        }
        if(badge==null) continue;
        canvas.drawLine(pos,badge,Paint()..color=color..strokeWidth=1.5);
        canvas.drawCircle(badge,11,Paint()..color=const Color(0xff162532));
        canvas.drawCircle(badge,11,Paint()..color=color..style=PaintingStyle.stroke..strokeWidth=active?2.5:1.2);
        final label=TextPainter(text:TextSpan(text:'${i+1}',
            style:TextStyle(color:color,fontFamily:'Roboto',fontSize:12,fontWeight:FontWeight.w700)),
            textDirection:TextDirection.ltr)..layout();
        label.paint(canvas,badge-Offset(label.width/2,label.height/2));
        label.dispose();
        labelPositions[part]=badge;
        _hits.add((line:part,path:Path()..addOval(Rect.fromCircle(center:badge,radius:16)),member:null));
      }
      return;
    }
    if (!showLabels) return;
    final used = <Rect>[], titles = <String>{};
    final engineeringSheet = mesh.parts.any((p) => p.info.drawingReference != null);
    final apparatus = mesh.parts.where((t) => industrialFamilies.containsKey(t.info.kind));
    final pipeLabels = mesh.parts
        .where((t) => t.info.kind == PidKind.pipe && t.info.dn.isNotEmpty && t.info.tag.isNotEmpty);
    final vectorPipes = <String, PipeTrace>{};
    final valveTypes = <ValveType, PipeTrace>{};
    if (focus != null) {
      for (final t in mesh.parts.where((p) => p.info.vectorKey.isNotEmpty)) {
        if (t.info.kind == PidKind.valve) valveTypes.putIfAbsent(t.info.displayedValve, () => t);
        if (t.info.kind != PidKind.pipe || t.info.route.isEmpty) continue;
        final prior = vectorPipes[t.info.route];
        if (prior == null || t.length > prior.length) vectorPipes[t.info.route] = t;
      }
    }
    final visible = [
      if (selected != null) selected!,
      ...vectorPipes.values.where((t) => t.info.dn.isNotEmpty).take(1),
      ...valveTypes.values,
      ...vectorPipes.values,
      if (focus != null)
        ...mesh.parts.where((t) => t.info.vectorKey.isNotEmpty && t.info.kind == PidKind.valve),
      if (engineeringSheet) ...apparatus,
      ...pipeLabels,
      if (!engineeringSheet) ...apparatus,
      ...mesh.parts.where((t) => t.info.kind == PidKind.evrb),
      ...mesh.parts.where((t) => t.info.kind == PidKind.equipment),
      ...mesh.parts.where((t) => related(t) && t.info.kind == PidKind.nozzle),
      ...mesh.parts.where((t) => t.info.kind == PidKind.valve && t.info.tag.isNotEmpty),
      ...mesh.parts.where((t) => t.info.tag.isNotEmpty),
    ];
    for (final t in visible) {
      if (nozzleLabelsOnly && t.info.kind != PidKind.nozzle) continue;
      if (used.length >=
          (nozzleLabelsOnly
              ? 14
              : (size.width < 450
                  ? 3
                  : size.width > 1000
                      ? 15
                      : 5))) {
        break;
      }
      final translation = translatePid(t.info.original, polish);
      final text = switch (t.info.kind) {
        PidKind.nozzle when nozzleLabelsOnly =>
          [t.info.tag, if (t.info.dn.isNotEmpty) 'DN ${t.info.dn}'].join(' · '),
        PidKind.evrb when t.info.source == PidSource.candidate =>
          polish ? 'Możliwy EVRB' : 'Possible EVRB',
        PidKind.coolerBank => polish ? 'Sekcja V · ${t.info.tag}' : 'V-bank · ${t.info.tag}',
        PidKind.tubeExchanger =>
          '${t.info.tag} · ${polish ? "płaszczowo-rurowy" : "shell and tube"}',
        PidKind.reciprocatingPump =>
          '${t.info.tag} · ${polish ? "pompa wyporowa" : "reciprocating pump"}',
        PidKind.instrument when t.info.instrumentCode != null =>
          t.info.tag.startsWith(t.info.instrumentCode!)
              ? t.info.tag
              : [t.info.instrumentCode!, t.info.tag].where((s) => s.isNotEmpty).join(' '),
        PidKind.shellPlate =>
          polish ? '${t.info.tag} · płaszczowo-płytowy' : '${t.info.tag} · plate and shell',
        PidKind.plateExchanger =>
          polish ? '${t.info.tag} · wymiennik płytowy' : '${t.info.tag} · plate exchanger',
        _ when translation != null && t.info.tag.isNotEmpty => '${t.info.tag} · $translation',
        _ => translation ?? t.info.label(polish),
      };
      if (titles.contains(text)) continue;
      final anchor = project((x: (t.x1 + t.x2) / 2, y: (t.y1 + t.y2) / 2, z: rad)).pos;
      if (!(Offset.zero & size).contains(anchor)) continue;
      final tp = TextPainter(
          text: TextSpan(
              text: text,
              style: TextStyle(
                  color: selected == t ? const Color(0xffffca80) : Colors.white,
                  fontFamily: 'Roboto',
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…')
        ..layout(maxWidth: math.min(selected == t ? 225.0 : 175.0, size.width - 14));
      final offsets = [
        for (final y in [-24.0, 8.0, -47.0, 31.0])
          for (final x in [5.0, -tp.width - 10]) Offset(x, y)
      ];
      if (nozzleLabelsOnly && anchor.dx < size.width / 2) {
        // Place left-hand port labels outside the shell when there is room.
        offsets.sort((a, b) => (a.dx < 0 ? 0 : 1).compareTo(b.dx < 0 ? 0 : 1));
      }
      for (final shift in offsets) {
        final x =
            (anchor.dx + shift.dx).clamp(3.0, math.max(3.0, size.width - tp.width - 12)).toDouble();
        final r = Rect.fromLTWH(x, anchor.dy + shift.dy, tp.width + 9, tp.height + 5);
        if (r.top < 2 || r.bottom > size.height - 2 || used.any((b) => b.inflate(2).overlaps(r))) {
          continue;
        }
        canvas.drawLine(anchor, r.center, Paint()..color = const Color(0xff78909c));
        final path = Path()..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)));
        canvas.drawPath(path, Paint()..color = const Color(0xf0233242));
        tp.paint(canvas, r.topLeft + const Offset(4, 2));
        labelPositions[t] = r.center;
        used.add(r);
        titles.add(text);
        _hits.add((line: t, path: path, member: null));
        break;
      }
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(PipeModelPainter old) {
    final changed = numberedParts != old.numberedParts || fitVector != old.fitVector ||
        flow != old.flow ||
        flowStep != old.flowStep ||
        drawingFrame != old.drawingFrame ||
        centerOnSelection != old.centerOnSelection ||
        sheetOnly != old.sheetOnly ||
        sheet != old.sheet ||
        sheetSize != old.sheetSize ||
        pan != old.pan ||
        showLabels != old.showLabels ||
        nozzleLabelsOnly != old.nozzleLabelsOnly ||
        closeUp != old.closeUp ||
        selected != old.selected ||
        mesh != old.mesh ||
        zoom != old.zoom ||
        pitch != old.pitch ||
        yaw != old.yaw ||
        polish != old.polish;
    if (!changed && _hits.isEmpty) {
      _sheetToCanvas = old._sheetToCanvas;
      _hits.addAll(old._hits);
      labelPositions.addAll(old.labelPositions);
    }
    return changed;
  }
}

void drawPidFlowArrow(Canvas canvas, Offset a, Offset b, Color color, Color outline, {bool sourceMark=false}) {
  final delta = b - a;
  if (delta.distance < (sourceMark?2:25)) return;
  final mid = (a + b) * .5, dir = delta / delta.distance, side = Offset(-dir.dy, dir.dx);
  final arrow = Path()
    ..moveTo((mid - dir * 4 + side * 3.6).dx, (mid - dir * 4 + side * 3.6).dy)
    ..lineTo((mid + dir * 3).dx, (mid + dir * 3).dy)
    ..lineTo((mid - dir * 4 - side * 3.6).dx, (mid - dir * 4 - side * 3.6).dy);
  for (final (width, ink) in [(4.5, outline), (2.2, color)]) {
    canvas.drawPath(
        arrow,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = ink);
  }
}
