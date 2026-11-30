part of 'pid_mesh.dart';

double? _shellRadius(PidKind kind) => switch (kind) {
      PidKind.tank => 43.0,
      PidKind.processColumn => 12.0,
      PidKind.oilSeparator => 24.0,
      PidKind.vessel => 31.0,
      _ => null
    };

// The side elevation occupies the verified symbol envelope on the sheet. Its depth is illustrative.
Rect? _sideOutline(PipeTrace vessel) {
  final box = vessel.info.evidence, kind = vessel.info.kind;
  if (box == null ||
      box.isEmpty ||
      box.height < box.width * 1.35 ||
      !(vessel.info.source == PidSource.reviewed &&
              {PidKind.oilSeparator, PidKind.vessel}.contains(kind) ||
          vessel.info.source == PidSource.engineering &&
              {PidKind.tank, PidKind.processColumn, PidKind.columnSection}.contains(kind))) {
    return null;
  }
  return box;
}

/// A P&ID draws nozzles at the outline of a symbol. When a verified nozzle
/// names one vessel, carry its neck to the rendered shell along its own axis.
/// These are display lengths in sheet coordinates, never fabrication dimensions.
(double, double) _nozzleSpan(PipeTrace port, List<PipeTrace> vessels) {
  final len = port.length;
  if (port.info.to.isEmpty || port.info.source == PidSource.candidate) return (0, len);
  final reference=port.info.drawingReference;
  final matches = vessels.where((v) => reference!=null && reference.ownerId.isNotEmpty ?
      v.info.drawingReference?.file==reference.file && v.info.drawingReference?.id==reference.ownerId :
      v.info.tag == port.info.to);
  if (matches.length != 1) return (0, len);
  final v = matches.single;
  final start = Offset(port.x1, port.y1);
  final axis = (Offset(port.x2, port.y2) - start) / len;
  final profile = _sideOutline(v);
  if (profile!=null && axis.dx.abs()<.05) {
    final half=profile.width/2;
    final fraction=(start.dx-profile.center.dx)/half;
    if(fraction.abs()>1) return (0,len);
    final cap=profile.height*switch (v.info.kind) { PidKind.tank=>.185,
        PidKind.processColumn=>.0432,_=>.165 };
    final insetFromTip=cap*(1-math.sqrt(1-fraction*fraction));
    final y=start.dy<profile.center.dy?profile.top+insetFromTip:profile.bottom-insetFromTip;
    final along=(y-start.dy)/axis.dy, inner=math.min(half*.06,1.0);
    if(along>=len && along-len<half*.7)return (0,along+inner);
    if(along<=0 && -along<half*.7)return (along-inner,len);
    return (0,len);
  }
  if (profile != null && axis.dy.abs() < .05) {
    final y = start.dy, half = profile.width / 2;
    final cap = profile.height *
        switch (v.info.kind) { PidKind.tank => .185, PidKind.processColumn => .0432, _ => .165 };
    if (y < profile.top || y > profile.bottom) return (0, len);
    final intoCap = (1 - math.min(y - profile.top, profile.bottom - y) / cap).clamp(0.0, 1.0);
    final reach = half * math.sqrt(1 - intoCap * intoCap);
    final edge = profile.center.dx + (start.dx < profile.center.dx ? -reach : reach);
    final along = (edge - start.dx) / axis.dx, inset = math.min(half * .06, 1.0);
    if (along >= len && along - len < half * .7) return (0, along + inset);
    if (along <= 0 && -along < half * .7) return (along - inset, len);
    return (0, len);
  }
  final centre = Offset((v.x1 + v.x2) / 2, (v.y1 + v.y2) / 2) - start;
  final projection = centre.dx * axis.dx + centre.dy * axis.dy;
  final side = centre.dx * axis.dy - centre.dy * axis.dx;
  final shell = _shellRadius(v.info.kind)! * v.length / 100;
  final chord = shell * shell - side * side;
  if (chord <= 0) return (0, len);
  final half = math.sqrt(chord);
  final leftEdge = projection - half, rightEdge = projection + half;
  final inset = math.min(shell * .10, half * .4);
  if (leftEdge >= len && leftEdge - len < shell * 1.3) return (0, leftEdge + inset);
  if (rightEdge <= 0 && -rightEdge < shell * 1.3) return (rightEdge - inset, len);
  return (0, len);
}

// Local dimensions are proportional to the symbol span. These meshes communicate
// construction and function; the source P&ID does not contain fabrication sizes.
void _industrialMesh(PipeTrace t, ModelPoint Function(double, double, double) point,
    List<MeshSolid> out, PidIndustry industry,
    {Rect? profile, bool cutaway = false, bool detail = false}) {
  final k = t.length / 100;
  ModelPoint p(double x, double y, double z) {
    if (profile == null) return point(x * k, y * k, z * k);
    if (t.info.kind == PidKind.processColumn || t.info.kind == PidKind.columnSection) {
      // Local 0..100 is the verified artwork envelope. Depth is schematic.
      final s = profile.width / 24;
      return (
        x: profile.center.dx + (x - 50) * s,
        y: profile.bottom - z * profile.height / 100,
        z: y * s
      );
    }
    final radius = _shellRadius(t.info.kind)!, height = t.info.kind == PidKind.tank ? 82.0 : 54.0;
    final xScale = profile.width / (2 * radius),
        yScale = profile.height / (height + 2 * radius * .56);
    return (
      x: profile.center.dx + (x - 50) * xScale,
      y: profile.bottom - (z + 12 + radius * .56) * yScale,
      z: y * xScale
    );
  }

  void solid(TubeRing a, TubeRing b, int c, {bool caps = true}) =>
      out.add((line: t, a: a, b: b, material: c, capped: caps));
  void box(double x, double y, double z, double w, double d, double h, int c) {
    TubeRing rect(double level) =>
        [p(x, y, level), p(x + w, y, level), p(x + w, y + d, level), p(x, y + d, level)];
    solid(rect(z), rect(z + h), c);
  }

  void cyl(double x, double y, double z, double length, double a, double b, int axis, int c,
      {int sides = 16}) {
    TubeRing ring(double offset, double radius) => List.generate(sides, (i) {
          final u = radius * math.cos(2 * math.pi * i / sides),
              v = radius * math.sin(2 * math.pi * i / sides);
          return switch (axis) {
            0 => p(x + offset, y + u, z + v),
            1 => p(x + u, y + offset, z + v),
            _ => p(x + u, y + v, z + offset)
          };
        });
    solid(ring(0, a), ring(length, b), c);
  }

  void motor(double x, double length, double r) {
    cyl(x, 0, 5, length, r, r, 0, 13);
    for (var i = 0; i < 12; i++) {
      final a = i * math.pi / 6;
      cyl(x + 2, r * math.cos(a), 5 + r * math.sin(a), length - 4, 1.65, 1.65, 0, 8, sides: 6);
    }
    cyl(x + length, 0, 5, 5, r, r * .82, 0, 13);
    box(x + length * .28, -5, 5 + r, length * .40, 10, 7, 10);
  }

  switch (t.info.kind) {
    case PidKind.processColumn:
      final dims = t.info.equipmentReference?.dimensions ?? const <PidDimension>[];
      final heights = dims.where((v) => v.measure == PidMeasure.chamberHeight).toList(),
          diameters = dims.where((v) => v.measure == PidMeasure.chamberInsideDiameter).toList();
      final confirmed = heights.length == 1 &&
          diameters.length == 1 &&
          heights.single.sourceId == diameters.single.sourceId;
      final r = profile == null && confirmed ? 50 * diameters.single.mm / heights.single.mm : 12.0;
      // Chamber dimensions refer to the inside. No outside diameter is displayed.
      final cap = math.min(r * .36, 12.0);
      if (cutaway && profile != null) {
        // Open the front of the shell so the separately placed XML sections remain visible.
        // Each ring follows the remaining 230 degrees, then returns on its inside face.
        TubeRing openRing(double level, double radius) {
          final arc = [for (var i = 0; i <= 36; i++) (155 + 230 * i / 36) * math.pi / 180];
          return [
            for (final a in arc) p(50 + radius * math.cos(a), radius * math.sin(a), level),
            for (final a in arc.reversed)
              p(50 + radius * .94 * math.cos(a), radius * .94 * math.sin(a), level)
          ];
        }

        solid(openRing(cap, r), openRing(100 - cap, r), 8, caps: false);
        for (final side in [-1.0, 1.0]) {
          final base = side < 0 ? cap : 100 - cap;
          for (var i = 0; i < 6; i++) {
            final a = i * math.pi / 12, b = (i + 1) * math.pi / 12;
            solid(openRing(base + side * cap * math.sin(a), r * math.cos(a)),
                openRing(base + side * cap * math.sin(b), r * math.cos(b)), 8,
                caps: false);
          }
        }
        break;
      }
      cyl(50, 0, cap, 100 - 2 * cap, r, r, 2, 8, sides: 32);
      for (final side in [-1.0, 1.0]) {
        final base = side < 0 ? cap : 100 - cap;
        for (var i = 0; i < 6; i++) {
          final a = i * math.pi / 12, b = (i + 1) * math.pi / 12;
          cyl(50, 0, base + side * cap * math.sin(a), side * cap * (math.sin(b) - math.sin(a)),
              r * math.cos(a), r * math.cos(b), 2, 8,
              sides: 32);
        }
      }
    case PidKind.columnSection:
      // A visible open cage marks the section extent without filling the column with a second shell.
      const radius = 12.0;
      for (final z in [1.5, 98.5]) {
        TubeRing ring(double r, double level) => List.generate(32,
            (i) => p(50 + r * math.cos(i * math.pi / 16), r * math.sin(i * math.pi / 16), level));
        solid(ring(radius, z - 1.5), ring(radius, z + 1.5), 13, caps: false);
        solid(ring(radius, z + 1.5), ring(radius * .91, z + 1.5), 8, caps: false);
        solid(ring(radius * .91, z + 1.5), ring(radius * .91, z - 1.5), 13, caps: false);
        solid(ring(radius * .91, z - 1.5), ring(radius, z - 1.5), 8, caps: false);
      }
      for (final a in [0.0, math.pi / 2, math.pi, 3 * math.pi / 2]) {
        cyl(50 + radius * math.cos(a), radius * math.sin(a), 1.5, 97, .38, .38, 2, 13);
      }
    case PidKind.plateExchanger:
      final engineering = t.info.equipmentReference;
      final width = engineering?.mm(PidMeasure.plateWidth),
          height = engineering?.mm(PidMeasure.plateHeight);
      final known = width != null && height != null;
      final w = known ? 66 * width / math.max(width, height) : 42.0;
      final h = known ? 66 * height / math.max(width, height) : 66.0;
      final half = w / 2, boltScale = math.min(1.0, math.min(w / 42, h / 66));
      for (final x in [10.0, 80.0]) {
        box(x, -half - 10, -21, 9, w + 20, 5, 10);
        box(x, -half - 4, -17, 8, w + 8, h + 10, 13);
      }
      for (var i = 0; i < 16; i++) {
        box(19 + i * 3.7, -half, -11, 3.2, w, h, 8);
      }
      for (final y in [-half - 2, half + 2]) {
        for (final z in [-7.0, -11 + h * .545, -11 + h - 4]) {
          cyl(6, y, z, 87, 1.7 * boltScale, 1.7 * boltScale, 0, 15, sides: 8);
          cyl(5, y, z, 4, 3.2 * boltScale, 3.2 * boltScale, 0, 8, sides: 6);
        }
      }
      for (final y in [-w * 13 / 42, w * 13 / 42]) {
        for (final z in [-11 + h * 10 / 66, -11 + h * 54 / 66]) {
          cyl(0, y, z, 10, 5 * boltScale, 5 * boltScale, 0, 8);
          cyl(-2, y, z, 3, 7.3 * boltScale, 7.3 * boltScale, 0, 15);
          cyl(-2.4, y, z, .3, 4.3 * boltScale, 4.3 * boltScale, 0, 6);
        }
      }
    case PidKind.tubeExchanger:
      cyl(15, 0, 1, 70, 12, 12, 0, 8, sides: 24);
      for (final left in [true, false]) {
        final x = left ? 3.0 : 85.0;
        cyl(x, 0, 1, 12, 12, 12, 0, 13, sides: 24);
        cyl(left ? 0 : 97, 0, 1, 3, left ? 9 : 13, left ? 13 : 9, 0, 13, sides: 24);
        cyl(left ? 14 : 83, 0, 1, 4, 14, 14, 0, 8, sides: 24);
        for (var i = 0; i < 8; i++) {
          final angle = i * math.pi / 4;
          cyl(left ? 13 : 82, 12.7 * math.cos(angle), 1 + 12.7 * math.sin(angle), 6, 1.1, 1.1, 0,
              10,
              sides: 6);
        }
      }
      for (final x in [29.0, 71.0]) {
        box(x - 2, -10, -15, 4, 20, 9, 13);
        box(x - 5, -13, -17, 10, 26, 2, 9);
      }
      for (final (x, top) in [(9.0, true), (9.0, false), (33.0, true), (76.0, false)]) {
        final sign = top ? 1.0 : -1.0;
        cyl(x, 0, 1 + sign * 11, sign * 8, 3.1, 3.1, 2, 8);
        cyl(x, 0, 1 + sign * 19, sign * 2, 4.6, 4.6, 2, 8);
        cyl(x, 0, 1 + sign * 21.02, sign * .02, 2.6, 2.6, 2, 6);
      }
    case PidKind.shellPlate:
      cyl(8, 0, 3, 83, 21, 21, 0, 8);
      for (final x in [8.0, 89.0]) {
        cyl(x - 3, 0, 3, 5, 24, 24, 0, 7);
        for (var i = 0; i < 10; i++) {
          final a = i * math.pi / 5;
          cyl(x - 4, 21 * math.cos(a), 3 + 21 * math.sin(a), 7, 1.8, 1.8, 0, 10, sides: 6);
        }
      }
      for (final x in [26.0, 70.0]) {
        box(x, -14, -23, 6, 28, 12, 13);
        box(x - 2, -20, -25, 10, 40, 3, 9);
        cyl(x, 0, 21, 10, 5, 5, 2, 8);
        cyl(x, 0, 30, 3, 8, 8, 2, 7);
      }
      for (final y in [-9.0, 9.0]) {
        cyl(0, y, 3, 7, 5, 5, 0, 7);
      }
    case PidKind.reciprocatingPump:
      // External reference: CAT 5CP3120 casting, plunger manifold and shaft.
      for (final y in [-23.0, 18.0]) {
        box(6, y, -22, 85, 8, 2, 8);
        box(10, y + 2, -21, 65, 2, 9, 16);
        for (final x in [20.0, 32.0, 44.0, 56.0, 68.0]) {
          cyl(x, y + 4.02, -16, .15, 1.6, 1.6, 1, 6, sides: 10);
        }
      }
      TubeRing crankcase(double y) => [
            p(12, y, -12),
            p(54, y, -12),
            p(60, y, -6),
            p(60, y, 10),
            p(49, y, 13),
            p(41, y, 22),
            p(18, y, 22),
            p(12, y, 16)
          ];
      solid(crankcase(-19), crankcase(19), 16);
      box(14, 18, -9, 31, 2, 18, 8);
      cyl(28, 20, 2, 3, 11, 10, 1, 8);
      cyl(28, 23, 2, 13, 7, 5, 1, 15);
      for (final x in [17.0, 38.0]) {
        for (final z in [-7.0, 11.0]) {
          cyl(x, 20, z, 2, 2, 2, 1, 7, sides: 6);
        }
      }
      cyl(47, 2, 13, 7, 4, 4, 2, 8);
      cyl(47, 2, 20, 3, 5, 4, 2, 15, sides: 10);
      box(57, -21, -9, 21, 42, 20, 8);
      for (final y in [-14.0, 0.0, 14.0]) {
        cyl(53, y, 0, 12, 5, 6, 0, 15);
        cyl(72, y, -10, 19, 7.5, 7.5, 2, 16);
        cyl(72, y, 9, 10, 7.5, 5.7, 2, 16);
        cyl(72, y, 19, 1.6, 6.2, 6.2, 2, 9);
        cyl(72, y, 20.6, 3.6, 5.2, 5.2, 2, 8, sides: 6);
        cyl(74, y, -5, 11, 7, 6.8, 0, 16);
        cyl(85, y, -5, 2.1, 6.6, 6.6, 0, 9);
        cyl(87.1, y, -5, 2.4, 5.2, 5.2, 0, 8, sides: 6);
        cyl(89.55, y, -5, .05, 2.1, 2.1, 0, 6, sides: 6);
      }
      for (final y in [-20.0, -7.0, 7.0, 20.0]) {
        cyl(77, y, 6, 4, 2.5, 2.5, 0, 15, sides: 6);
        cyl(81.02, y, 6, .03, 1, 1, 0, 6, sides: 6);
      }
      for (final z in [-7.0, 9.0]) {
        cyl(65, 20, z, 5, 4.8, 4.8, 1, 16);
        cyl(65, 25.02, z, .05, 3.2, 3.2, 1, 6);
      }
    case PidKind.pump:
    case PidKind.screwCompressor:
      final pump = t.info.kind == PidKind.pump;
      if (pump && t.info.equipmentReference?.opposedPortsOnSymbol == true) {
        // A representative inline casing. The two connection planes follow
        // the photographed symbol; casing, drive and flange sizes are illustrative.
        final metal = industry == PidIndustry.pharmaceutical ? 15 : 13;
        cyl(0, 0, 0, 4, 13, 13, 0, 8);
        cyl(4, 0, 0, 24, 7, 10, 0, metal);
        cyl(25, 0, 0, 15, 10, 20, 0, metal);
        cyl(40, 0, 0, 20, 20, 20, 0, metal);
        cyl(60, 0, 0, 15, 20, 10, 0, metal);
        cyl(72, 0, 0, 24, 10, 7, 0, metal);
        cyl(96, 0, 0, 4, 13, 13, 0, 8);
        cyl(50, 0, 13, 7, 18, 19, 2, metal);
        cyl(50, 0, 20, 12, 14, 10, 2, 9);
        cyl(50, 0, 32, 4, 16, 16, 2, 8);
        cyl(50, 0, 36, 32, 14, 14, 2, metal);
        if (industry != PidIndustry.pharmaceutical) {
          for (var i=0;i<12;i++) {
            final a=i*math.pi/6;
            cyl(50+14*math.cos(a),14*math.sin(a),38,27,1.5,1.5,2,8,sides:6);
          }
        }
        cyl(50, 0, 68, 5, 16, 13, 2, 9);
        box(59, -8, 44, 12, 16, 18, 10);
        break;
      }
      if (pump && industry == PidIndustry.pharmaceutical) {
        // Representative shrouded sanitary pump, with axial suction and tangential discharge.
        cyl(36, 0, 5, 12, 12, 17, 0, 8);
        cyl(48, 0, 5, 44, 17, 17, 0, 16);
        cyl(92, 0, 5, 4, 17, 15.5, 0, 8);
        cyl(12, 0, 5, 7, 11, 21, 0, 15);
        cyl(19, 0, 5, 9, 21, 21, 0, 16);
        cyl(28, 0, 5, 8, 21, 13, 0, 8);
        cyl(1, 0, 5, 12, 6, 7, 0, 15);
        cyl(0, 0, 5, 2, 8, 8, 0, 8);
        cyl(-.05, 0, 5, .03, 5, 5, 0, 6, sides: 24);
        cyl(23, 9, 18, 16, 5, 5, 2, 15);
        cyl(23, 9, 34, 2, 7, 7, 2, 8);
        cyl(23, 9, 36.03, .03, 4, 4, 2, 6, sides: 24);
        for (final x in [43.0, 82.0]) {
          for (final y in [-10.0, 10.0]) {
            cyl(x, y, -21, 16, 2, 2.5, 2, 8);
            cyl(x, y, -23, 2, 4, 4, 2, 9);
          }
        }
        break;
      }
      box(5, -19, -17, 90, 38, 4, 10);
      box(44, -12, -14, 40, 24, 8, 13);
      motor(48, 42, pump ? 13 : 16);
      cyl(34, 0, 5, 14, 7, 7, 0, 9);
      if (pump) {
        cyl(13, 0, 4, 6, 14, 20, 0, 13);
        cyl(19, 0, 4, 10, 20, 21, 0, 13);
        cyl(29, 0, 4, 7, 21, 12, 0, 13);
        cyl(1, 0, 4, 13, 7, 10, 0, 13);
        cyl(0, 0, 4, 3, 11, 11, 0, 8);
        cyl(23, 8, 14, 19, 7, 6, 2, 13);
        cyl(23, 8, 31, 3, 10, 10, 2, 8);
      } else {
        for (final y in [-7.0, 7.0]) {
          cyl(8, y, 5, 29, 13, 12, 0, 12);
        }
        for (final x in [9.0, 34.0]) {
          cyl(x, 0, 5, 4, 19, 19, 0, 7);
        }
        cyl(15, 0, 15, 9, 7, 7, 2, 12);
        cyl(15, 0, 24, 3, 10, 10, 2, 8);
        cyl(30, -15, 6, 9, 6, 6, 1, 12);
        box(10, -13, -13, 23, 26, 7, 12);
      }
    case PidKind.vessel:
      // Exterior of the 8704200 reference. Millimetre profile sampled from
      // Reflex's 3D STEP and checked against its 280 mm shell and 518 mm overall height.
      // The diagram outline sets placement; it supplies no installed dimensions.
      final factor = t.length / 518;
      ModelPoint vesselPoint(double x, double y, double z) {
        if (profile != null) {
          return (
            x: profile.center.dx + x * profile.width / 280,
            y: profile.bottom - z * profile.height / 518,
            z: y * profile.width / 280
          );
        }
        return point(t.length * .5 + x * factor, y * factor, (z - 259) * factor);
      }
      TubeRing shellRing(double z, double radius) => List.generate(40, (i) {
            final a = 2 * math.pi * i / 40;
            return vesselPoint(radius * math.cos(a), radius * math.sin(a), z);
          });
      void surface(List<(double, double)> levels, int material) {
        for (var i = 1; i < levels.length; i++) {
          final a = levels[i - 1], b = levels[i];
          solid(shellRing(a.$1, a.$2), shellRing(b.$1, b.$2), material, caps: false);
        }
      }
      surface(
          [(0, 10.4), (0, 11.9), (3, 13.2), (20, 13.2), (24, 47.25), (30, 47.25), (37, 35.7)], 8);
      surface([(0, 10.4), (16, 10.4)], 10);
      surface([
        (37, 35.7),
        (43, 63),
        (49, 84),
        (55, 100),
        (61, 113),
        (67, 124),
        (73, 132),
        (79, 137),
        (85, 139.4),
        (93, 140),
        (436, 140),
        (442, 139.7),
        (448, 138.4),
        (454, 135),
        (460, 129),
        (466, 120),
        (472, 107),
        (478, 91),
        (484, 71),
        (489, 42),
        (491, 27),
        (491, 19)
      ], 16);
      surface([(491, 19), (493, 21), (498, 18), (505, 14), (513, 9.8), (518, 6.4), (518, 0)], 10);
    case PidKind.oilSeparator:
    case PidKind.tank:
      final tank = t.info.kind == PidKind.tank;
      final oil = t.info.kind == PidKind.oilSeparator;
      final body = detail && tank ? t.info.equipmentReference?.cylindricalBody : null;
      final r = _shellRadius(t.info.kind)!;
      final h = body != null ? 2 * r * body.length.mm / body.diameter.mm : tank ? 82.0 : 54.0;
      final c = tank ? 8 : 9;
      cyl(50, 0, -12, h, r, r, 2, c, sides: 28);
      for (var i = 0; i < 6; i++) {
        final a = math.pi / 2 * i / 6, b = math.pi / 2 * (i + 1) / 6;
        for (final sign in [-1.0, 1.0]) {
          final base = sign < 0 ? -12.0 : h - 12;
          cyl(50, 0, base + sign * r * .56 * math.sin(a),
              sign * r * .56 * (math.sin(b) - math.sin(a)), r * math.cos(a), r * math.cos(b), 2, c,
              sides: 28);
        }
      }
      if (profile != null || body != null) {
        if (oil) {
          cyl(50, 0, h - 14, 3, r + .8, r + .8, 2, 8, sides: 32);
        }
        break;
      }
      if (oil) {
        cyl(50, 0, h - 14, 4, r + 3, r + 3, 2, 8);
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4;
          cyl(50 + (r + 1) * math.cos(a), (r + 1) * math.sin(a), h - 10, 3, 2, 2, 2, 10, sides: 6);
        }
        for (final x in [39.0, 61.0]) {
          cyl(x, 0, h - 3, 11, 4, 4, 2, 8);
        }
      } else {
        cyl(50, 0, h + 10, 7, 7, 7, 2, 8);
        cyl(50, 0, h + 17, 2, 10, 10, 2, 7);
        cyl(50, 0, -45, 10, 5, 5, 2, 8);
        for (final x in [28.0, 72.0]) {
          for (final y in [-20.0, 20.0]) {
            cyl(x, y, -48, 28, 3, 3, 2, 8);
            cyl(x, y, -50, 2, 5, 5, 2, 7);
          }
        }
        break;
      }
      for (final y in [-12.0, 12.0]) {
        box(40, y - 2, -34, 20, 4, 17, 9);
      }
    case PidKind.coolerBank:
    case PidKind.fan:
      final bank = t.info.kind == PidKind.coolerBank;
      final top = bank ? 27.0 : 0.0;
      if (bank) {
        for (final sign in [-1.0, 1.0]) {
          TubeRing slab(double x) =>
              [p(x, sign * 13, -10), p(x, sign * 48, 19), p(x, sign * 48, 24), p(x, sign * 12, -5)];
          solid(slab(0), slab(100), 7);
          for (var i = 0; i < 19; i++) {
            solid(slab(i * 5.3), slab(i * 5.3 + 1), 8);
          }
          box(0, sign * 48 - 1, 20, 100, 2, 4, 14);
          for (final x in [2.0, 94.0]) {
            box(x, sign * 22 - 2, -18, 4, 4, 31, 8);
          }
        }
        for (final x in [0.0, 97.0]) {
          box(x, -48, 20, 3, 96, 4, 14);
        }
      }
      TubeRing ring(double r, double z) => List.generate(40,
          (i) => p(50 + r * math.cos(i * math.pi / 20), r * math.sin(i * math.pi / 20), z + top));
      solid(ring(48, -7), ring(48, 7), 7, caps: false);
      solid(ring(44, 7), ring(48, 7), 8, caps: false);
      solid(ring(44, -7), ring(44, 7), 9, caps: false);
      for (var i = 0; i < 5; i++) {
        final a = i * 2 * math.pi / 5;
        ModelPoint blade(double radius, double shift, double z) =>
            p(50 + radius * math.cos(a + shift), radius * math.sin(a + shift), z + top);
        TubeRing profile(double z) => [
              blade(6, 0, z),
              blade(29, -.18, z + 1),
              blade(42, -.18, z + 2),
              blade(40, .28, z + 5),
              blade(24, .44, z + 4),
              blade(7, .42, z)
            ];
        solid(profile(-2), profile(0), 13);
      }
      cyl(50, 0, -4 + top, 10, 10, 9, 2, 8);
    default:
      throw StateError('Unsupported industrial family: ${t.info.kind}');
  }
}
