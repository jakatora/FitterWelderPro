part of 'pid_mesh.dart';

// The visual radius at each axial end, in local profile units.
double? _profilePort(PidInfo info) {
  if (info.kind != PidKind.valve) return null;
  if (info.isSwingCheck) return 18;
  return switch (info.valveType) {
    ValveType.ball => 11,
    ValveType.plug => 11,
    ValveType.globe => 13,
    ValveType.butterfly => 33,
    ValveType.diaphragm => 9.8,
    _ => null
  };
}

// Local profiles are illustrative. Only explicitly identified dimensions or DN appear on cards.
void _pipingModel(
    PipeTrace t, ModelPoint Function(double, double, double) local, List<MeshSolid> solids,
    {required bool detail,
    required PidIndustry industry,
    (double, double)? joinedRadii,
    double? radialScale}) {
  final k = t.length / 100;
  final transverse = radialScale ?? k;
  final sign = t.info.mirrored ? -1.0 : 1.0;
  final safety = t.info.valveType == ValveType.safety;
  ModelPoint p(double x, double y, double z) {
    if (safety && !detail) return local((50 + z) * k, sign * x * k, sign * y * k);
    return local((x + 50) * k, y * transverse, z * transverse);
  }

  void band(TubeRing a, TubeRing b, int material, {bool capped = false}) =>
      solids.add((line: t, a: a, b: b, material: material, capped: capped));
  TubeRing ring(int axis, double u, double radius, {double v = 0, double w = 0, int sides = 24}) =>
      List.generate(sides, (i) {
        final a = 2 * math.pi * i / sides,
            b = v + radius * math.cos(a),
            c = w + radius * math.sin(a);
        return switch (axis) { 0 => p(u, b, c), 1 => p(c, u, b), _ => p(b, c, u) };
      });
  void cylinder(int axis, double x1, double x2, double r1, double r2, int material,
          {double v = 0, double w = 0, int sides = 24, bool capped = true}) =>
      band(ring(axis, x1, r1, v: v, w: w, sides: sides),
          ring(axis, x2, r2, v: v, w: w, sides: sides), material,
          capped: capped);
  void socket(int axis, double start, double end, double r, {int surface = 8}) {
    final inner = r * .84;
    band(ring(axis, start, r), ring(axis, end, r), surface);
    band(ring(axis, end, r), ring(axis, end, inner), surface);
    band(ring(axis, end, inner), ring(axis, start, inner), 10);
  }

  // Split each face into sectors around real open bolt holes.
  void drilledFlange(double side,
      {required double back,
      required double rim,
      required double bore,
      required double boltCircle,
      required double hole,
      required int count,
      required int material}) {
    final half = math.pi / count;
    TubeRing face(double u, List<Offset> loop) => [for (final v in loop) p(side * u, v.dx, v.dy)];
    for (var i = 0; i < count; i++) {
      final angle = (i * 2 + 1) * half;
      final bolt = Offset(boltCircle * math.cos(angle), boltCircle * math.sin(angle));
      Offset at(double radius, double a) =>
          Offset(radius * math.cos(angle + a), radius * math.sin(angle + a));
      final outline = [
        for (var j = 0; j <= 10; j++) at(rim, -half + 2 * half * j / 10),
        for (var j = 1; j <= 4; j++) at(rim - (rim - bore) * j / 4, half),
        for (var j = 1; j <= 10; j++) at(bore, half - 2 * half * j / 10),
        for (var j = 1; j < 4; j++) at(bore + (rim - bore) * j / 4, -half),
      ];
      final cut = [for (final v in outline) bolt + (v - bolt) / (v - bolt).distance * hole];
      band(face(50, outline), face(50, cut), 15);
      band(face(back, cut), face(back, outline), material);
      band(face(back, cut), face(50, cut), 10);
    }
    cylinder(0, side * back, side * 50, rim, rim, material, capped: false);
  }

  if (t.info.kind == PidKind.manhole) {
    // Short neck and removable bolted cover, drawn about the outward normal.
    cylinder(0, -50, 18, 41, 41, 7, capped: false);
    cylinder(0, 13, 27, 48, 48, 8, sides: 40, capped: false);
    cylinder(0, 27, 32, 46, 46, 10, sides: 40, capped: false);
    cylinder(0, 32, 43, 48, 48, 8, sides: 40, capped: false);
    // Subdivide the visible cover so a single broad face cannot hide the far-side bolts.
    for (final (inside, outside) in [
      (0.0, 17.0),
      (17.0, 32.0),
      (32.0, 39.0),
      (39.0, 44.0),
      (44.0, 48.0)
    ]) {
      band(ring(0, 43, outside, sides: 48), ring(0, 43, inside, sides: 48), 8);
    }
    for (var i = 0; i < 8; i++) {
      final angle = 2 * math.pi * i / 8;
      cylinder(0, 43, 50, 3.3, 3.3, 9, v: 41 * math.cos(angle), w: 41 * math.sin(angle), sides: 6);
    }
    return;
  }
  if (t.info.kind == PidKind.tee) {
    socket(0, 1, -50, 17);
    socket(0, -1, 50, 17);
    cylinder(1, 0, sign * 16, 20, 17, 8, capped: false);
    socket(1, sign * 16, sign * 50, 17);
    return;
  }
  if (t.info.kind == PidKind.reducer) {
    final ports = t.info.drawingReference?.portSizes;
    final label = t.info.source == PidSource.reviewed
        ? RegExp(r'^(\d+)\s*/\s*(\d+)(?:\s+(exz)\.?)?$', caseSensitive: false)
            .firstMatch(t.info.original.trim())
        : null;
    final a = ports == null || ports.isEmpty
        ? double.tryParse(label?[t.info.mirrored ? 2 : 1] ?? '')
        : double.tryParse(ports.first);
    final b = ports == null || ports.length < 2
        ? double.tryParse(label?[t.info.mirrored ? 1 : 2] ?? '')
        : double.tryParse(ports[1]);
    final ratio = a != null && b != null && a > 0 && b > 0 ? math.min(a, b) / math.max(a, b) : .62;
    final small = 23 * ratio.clamp(.2, 1.0);
    final smallerFirst = a != null && b != null && a < b;
    final r1 = joinedRadii == null ? (smallerFirst ? small : 23.0) : joinedRadii.$1 / k;
    final r2 = joinedRadii == null ? (smallerFirst ? 23.0 : small) : joinedRadii.$2 / k;
    if (label?[3] != null && detail) {
      // Both bores share the flat side of the eccentric fitting.
      final z1 = 23 - r1, z2 = 23 - r2;
      TubeRing end(double x, double rad, double z) => ring(0, x, rad, w: z);
      for (final (start, finish, first, last, zStart, zEnd) in [
        (-50.0, -34.0, r1, r1, z1, z1),
        (-34.0, 34.0, r1, r2, z1, z2),
        (34.0, 50.0, r2, r2, z2, z2)
      ]) {
        band(end(start, first, zStart), end(finish, last, zEnd), 8);
        band(end(finish, last * .84, zEnd), end(start, first * .84, zStart), 10);
      }
      band(end(-50, r1 * .84, z1), end(-50, r1, z1), 8);
      band(end(50, r2, z2), end(50, r2 * .84, z2), 8);
      return;
    }
    socket(0, -34, -50, r1);
    cylinder(0, -34, 34, r1, r2, 8, capped: false);
    cylinder(0, 34, -34, r2 * .84, r1 * .84, 10, capped: false);
    socket(0, 34, 50, r2);
    return;
  }
  if (t.info.kind == PidKind.plug) {
    // Solid closure with a wrenching head. The thread type is unknown.
    cylinder(0, -41, -33, 18, 22, 8);
    cylinder(0, -33, 10, 22, 22, 7);
    cylinder(0, 10, 18, 30, 30, 8);
    cylinder(0, 18, 39, 29, 29, 8, sides: 6);
    return;
  }
  if (t.info.kind == PidKind.restrictionOrifice) {
    // A plate with a through-aperture. Its calibrated bore is not in the drawing.
    final a = ring(0, -2.2, 43, sides: 48),
        b = ring(0, 2.2, 43, sides: 48),
        c = ring(0, 2.2, 12, sides: 48),
        d = ring(0, -2.2, 12, sides: 48);
    band(a, b, 7);
    band(b, c, 8);
    band(c, d, 10);
    band(d, a, 8);
    return;
  }
  if (t.info.kind == PidKind.blindFlange || t.info.kind == PidKind.flange) {
    const holes = 8, inner = 29.0, outer = 50.0, boltCircle = 39.5, bore = 4.2;
    if (t.info.kind == PidKind.blindFlange) {
      cylinder(0, -5, 5, inner, inner, 8, sides: 64);
      cylinder(0, -8, -5, 26, 27, 7, sides: 64);
    } else {
      // The nominal diameter, flange standard and bolt pattern are separate facts.
      cylinder(0, -5, 5, inner, inner, 10, sides: 64, capped: false);
    }
    // Each annular sector has a real open bolt hole on both faces.
    for (var i = 0; i < holes; i++) {
      final a = i * math.pi * 2 / holes, half = math.pi / holes;
      final cy = boltCircle * math.cos(a), cz = boltCircle * math.sin(a);
      Offset edge(double radius, double angle) =>
          Offset(radius * math.cos(angle), radius * math.sin(angle));
      final border = [
        for (var j = 0; j <= 8; j++) edge(outer, a - half + 2 * half * j / 8),
        for (var j = 1; j <= 5; j++) edge(outer + (inner - outer) * j / 5, a + half),
        for (var j = 1; j <= 8; j++) edge(inner, a + half - 2 * half * j / 8),
        for (var j = 1; j < 5; j++) edge(inner + (outer - inner) * j / 5, a - half)
      ];
      final hole = [
        for (final v in border)
          Offset(cy, cz) + (v - Offset(cy, cz)) / ((v - Offset(cy, cz)).distance) * bore
      ];
      TubeRing at(List<Offset> loop, double x) => [for (final v in loop) p(x, v.dx, v.dy)];
      band(at(border, 5), at(hole, 5), 8);
      band(at(hole, -5), at(border, -5), 8);
      band(at(hole, 5), at(hole, -5), 10);
    }
    band(ring(0, -5, outer, sides: 64), ring(0, 5, outer, sides: 64), 7);
    return;
  }
  if (t.info.kind == PidKind.offPage) {
    final outline=t.info.drawingReference?.connectorOutline;
    // No source silhouette means the drawing identifies a continuation only.
    // A rectangular marker carries no implied arrow direction.
    final border=(outline!=null && outline.length>=3)?outline:
        const [(-48.0,-13.0),(48.0,-13.0),(48.0,13.0),(-48.0,13.0)];
    TubeRing face(double z)=>[for(final v in border)p(v.$1,v.$2,z)];
    band(face(-.7),face(.7),5,capped:true);
    return;
  }
  if (t.info.kind == PidKind.flowArrow) {
    // The flat arrow represents a drawing continuation, not physical pipework.
    TubeRing arrow(double z) => [
          for (final (x, y) in [
            (-45.0, -10.0),
            (8.0, -10.0),
            (8.0, -25.0),
            (48.0, 0.0),
            (8.0, 25.0),
            (8.0, 10.0),
            (-45.0, 10.0)
          ])
            p(x, y, z)
        ];
    band(arrow(-1), arrow(1), 5, capped: true);
    return;
  }
  if (t.info.isSwingCheck) {
    // Representative unweighted swing check. Its top inspection cover and
    // crosswise hinge distinguish the family from a piston or spring check.
    for (final side in [-1.0, 1.0]) {
      socket(0, side * 26, side * 50, 18);
      drilledFlange(side,
          back: 43, rim: 32, bore: 15.1, boltCircle: 25.5, hole: 3, count: 8, material: 13);
    }
    for (final (a, b, ra, rb) in [
      (-34.0, -22.0, 18.0, 22.0),
      (-22.0, -8.0, 22.0, 28.0),
      (-8.0, 12.0, 28.0, 28.0),
      (12.0, 31.0, 28.0, 18.0)
    ]) {
      cylinder(0, a, b, ra, rb, 13, capped: false);
    }
    TubeRing cover(double z, double x, double y) => List.generate(32, (i) {
          final a = math.pi * i / 16, c = math.cos(a), s = math.sin(a);
          return p(-3 + x * c.sign * math.sqrt(c.abs()), y * s.sign * math.sqrt(s.abs()), z);
        });
    band(cover(10, 21, 20), cover(30, 23, 22), 13);
    band(cover(30, 25, 24), cover(33, 25, 24), 8);
    band(cover(33, 25, 24), cover(34.5, 25, 24), 10);
    band(cover(34.5, 25, 24), cover(39, 25, 24), 13);
    band(cover(39, 25, 24), cover(43, 18, 17), 13, capped: true);
    for (final x in [-21.0, 15.0]) {
      for (final y in [-17.0, 17.0]) {
        cylinder(2, 39, 43, 3.3, 3.3, 9, v: x, w: y, sides: 6);
      }
    }
    for (final side in [-1.0, 1.0]) {
      cylinder(1, side * 16, side * 26, 7.3, 7.3, 13, v: 22, w: -13);
      cylinder(1, side * 26, side * 29.5, 5.1, 5.1, 8, v: 22, w: -13, sides: 6);
    }
    return;
  }
  if (t.info.valveType == ValveType.plug) {
    // Representative tapered-plug body, with a four-stud square head plate.
    // Neck and gearbox details vary by manufacturer and operating mechanism.
    for (final side in [-1.0,1.0]) {
      socket(0,side*16,side*50,11);
      cylinder(0,side*35,side*14,11,17,7,capped:false);
      drilledFlange(side,back:44,rim:23,bore:9.3,boltCircle:17.8,hole:2.9,count:4,material:7);
    }
    cylinder(2,-23,-17,11,17.5,7);
    cylinder(2,-17,16,17.5,20,7);
    TubeRing plate(double z,double a,double b)=>[
      for(final q in [(a-3,b),(-a+3,b),(-a,b-3),(-a,-b+3),(-a+3,-b),(a-3,-b),(a,-b+3),(a,b-3)])
        p(q.$1,q.$2,z),
    ];
    band(plate(15,21,20),plate(19,21,20),7,capped:true);
    band(plate(19,20,19),plate(20,20,19),10);
    band(plate(20,21,20),plate(24,21,20),8,capped:true);
    for(final x in [-15.5,15.5]){
      for(final y in [-14.5,14.5]){
        cylinder(2,24,28,3.1,3.1,9,v:x,w:y,sides:6);
        cylinder(2,28,29.8,1.45,1.45,8,v:x,w:y,sides:8);
      }
    }
    cylinder(2,24,33,9.5,7.5,8);
    cylinder(2,33,36,10,10,9,sides:8);
    cylinder(2,36,44,4.6,4.6,8,sides:4);
    if(t.info.drive==ValveDrive.lever){
      cylinder(0,-3,32,2.5,2.5,8,w:42);
      cylinder(0,30,51,3.3,3.3,3,w:42);
    } else if(t.info.drive==ValveDrive.actuator){
      cylinder(2,41,50,8,10,8);
      cylinder(0,-18,18,11,11,13,w:60);
    } else if(t.info.drive==ValveDrive.wheel){
      cylinder(2,41,49,9,11,13);
      band(ring(2,49,19),ring(2,52,19),9);
      band(ring(2,52,19),ring(2,52,16),9);
      cylinder(0,-17,17,1.5,1.5,9,w:50.5);
    }
    return;
  }
  if (t.info.valveType == ValveType.ball) {
    // Open flow passage, split body, packing and keyed stem. All sizes here are visual proportions.
    final sanitary = industry == PidIndustry.pharmaceutical,
        cold = industry == PidIndustry.refrigeration;
    final split = sanitary ? 20.0 : 12.0, neckTop = cold ? 66.0 : 37.0;
    void shell(double a, double b, double ra, double rb, int mat) =>
        cylinder(0, a, b, ra, rb, mat, capped: false);
    for (final side in [-1.0, 1.0]) {
      socket(0, side * 22, side * 50, 11.0);
      if (sanitary) {
        shell(side * 42, side * 46, 11, 15.5, 15);
        shell(side * 46, side * 50, 15.5, 15.5, 15);
        band(ring(0, side * 50, 15.5), ring(0, side * 50, 9.3), 15);
      } else if (!cold) {
        drilledFlange(side,
            back: 44, rim: 26, bore: 9.3, boltCircle: 20, hole: 3, count: 4, material: 8);
      }
      shell(side * 32, side * 24, 11, 16, 7);
    }
    shell(-24, -15, 16, 20, 14);
    shell(-15, split, 20, 20, 14);
    shell(split, split + 3, 22.5, 22.5, 8);
    shell(split + 3, split + 4, 21, 21, 10);
    shell(split + 4, 24, 21, 16, 14);
    cylinder(0, -24, 24, 9.3, 9.3, 10, capped: false);
    for (var i = 0; i < 4; i++) {
      final a = math.pi / 4 + i * math.pi / 2, y = 19.6 * math.cos(a), z = 19.6 * math.sin(a);
      cylinder(0, sanitary ? -22 : split - 3, split + 8, 1.45, 1.45, 8, v: y, w: z, sides: 8);
      cylinder(0, split + 4, split + 7.5, 2.7, 2.7, 9, v: y, w: z, sides: 6);
    }
    cylinder(2, 13, 23, 11, 8.7, 14);
    cylinder(2, 23, neckTop, 8.7, cold ? 6.5 : 8, 8);
    cylinder(2, neckTop, neckTop + 3.8, 12.5, 12.5, 15, sides: 8);
    cylinder(2, neckTop + 3.8, neckTop + 7.2, 5, 5, 9, sides: 6);
    cylinder(2, neckTop + 7.2, neckTop + 11.5, 3.6, 3.6, 8, sides: 4);
    if (t.info.drive == ValveDrive.lever) {
      cylinder(0, -3, 36, 2.2, 2.4, 8, w: neckTop + 10.2);
      cylinder(0, 31, 50, 3, 3, 3, w: neckTop + 10.2);
    } else if (t.info.drive == ValveDrive.actuator) {
      cylinder(2, neckTop + 4, neckTop + 13, 10, 10, 8);
      cylinder(0, -18, 18, 10.5, 10.5, 13, w: neckTop + 21);
    } else if (t.info.drive == ValveDrive.wheel) {
      final z = neckTop + 12;
      band(ring(2, z, 15), ring(2, z + 2.8, 15), 9);
      band(ring(2, z + 2.8, 15), ring(2, z + 2.8, 12), 9);
      cylinder(0, -13, 13, 1.4, 1.4, 9, w: z + 1);
    }
    return;
  }
  if (t.info.valveType == ValveType.diaphragm) {
    // Two-way weir body. The visible diaphragm edge is clamped under the bonnet.
    // Overall shape follows the DV-ST family; lengths are schematic model units.
    for (final side in [-1.0, 1.0]) {
      socket(0, side * 18, side * 50, 9.8);
      cylinder(0, side * 27, side * 15, 9.8, 14, 8, capped: false);
    }
    TubeRing oval(double z, double x, double y) => List.generate(40, (i) {
          final a = 2 * math.pi * i / 40;
          return p(x * math.cos(a), y * math.sin(a), z);
        });
    band(oval(-13, 17, 9), oval(-4, 23, 16), 8, capped: true);
    band(oval(-4, 23, 16), oval(10, 23, 18), 8, capped: false);
    band(oval(10, 23, 18), oval(12.4, 23, 18), 10, capped: false);
    band(oval(12.4, 23, 18), oval(15.8, 23, 18), 8, capped: true);
    band(oval(15.8, 21, 16), oval(25, 11, 11), 7, capped: true);
    for (final x in [-15.0, 15.0]) {
      for (final y in [-9.0, 9.0]) {
        cylinder(2, 15.5, 18.7, 2.5, 2.5, 9, v: x, w: y, sides: 6);
      }
    }
    if (t.info.drive == ValveDrive.actuator) {
      cylinder(2, 24, 35, 9, 9, 8);
      cylinder(2, 35, 39, 13, 15, 8);
      cylinder(2, 39, 77, 15, 15, 8);
      cylinder(2, 77, 80, 15, 12.8, 9);
    } else if (t.info.drive == ValveDrive.wheel) {
      cylinder(2, 24, 41, 10.8, 9.3, 8);
      cylinder(2, 41, 48, 5, 5, 9);
      TubeRing handle(double z, double r) => List.generate(64, (i) {
            final a = 2 * math.pi * i / 64, rad = r * (.93 + .07 * math.cos(8 * a));
            return p(rad * math.cos(a), rad * math.sin(a), z);
          });
      band(handle(47.5, 16), handle(50.5, 19), 10, capped: true);
      band(handle(50.5, 19), handle(55, 18.5), 10, capped: true);
      cylinder(2, 55, 56, 5, 5, 9);
    }
    return;
  }
  if (safety) {
    // Angle-way inlet below the body and side outlet, as in the Danfoss SFA family.
    socket(2, -19, -50, 13);
    cylinder(2, -29, -19, 18, 18, 8, sides: 6);
    cylinder(2, -19, -10, 18, 22, 7);
    cylinder(2, -10, 18, 22, 22, 7);
    cylinder(0, 10, 29, 17, 14, 7);
    socket(0, 29, 50, 14);
    cylinder(2, 18, 24, 24, 24, 8, sides: 6);
    cylinder(2, 24, 65, 17, 15, 7);
    cylinder(2, 65, 73, 16, 16, 8, sides: 6);
    cylinder(2, 73, 78, 10, 9, 7);
    return;
  }
  if (t.info.valveType == ValveType.butterfly) {
    // Wafer ring, shaft and disc. Actuation is only added when specified.
    if (!detail) {
      socket(0, -11, -50, 33);
      socket(0, 11, 50, 33);
    }
    final a = ring(0, -11, 43), b = ring(0, 11, 43), c = ring(0, 11, 33), d = ring(0, -11, 33);
    band(a, b, 13);
    band(b, c, 8);
    band(c, d, 10);
    band(d, a, 8);
    TubeRing disc(double thick) => List.generate(32, (i) {
          final angle = 2 * math.pi * i / 32,
              y = 31.6 * math.cos(angle),
              z = 31.6 * math.sin(angle);
          return p(thick + y * .65, y * .76, z);
        });
    band(disc(-1.25), disc(1.25), 15, capped: true);
    cylinder(2, -38, 38, 3.8, 3.8, 8);
    cylinder(2, 34, 58, 7, 7, 13);
    cylinder(2, 58, 61, 12, 12, 8);
    cylinder(2, 61, 70, 4, 4, 8, sides: 4);
  } else {
    socket(0, -30, -50, 13);
    socket(0, 30, 50, 13);
    for (final (a, b, r1, r2) in [
      (-32.0, -18.0, 14.0, 22.0),
      (-18.0, 1.0, 22.0, 26.0),
      (1.0, 20.0, 26.0, 21.0),
      (20.0, 32.0, 21.0, 14.0)
    ]) {
      cylinder(0, a, b, r1, r2, 7);
    }
    cylinder(2, 6, 29, 18, 16, 7);
    cylinder(2, 29, 34, 21, 21, 8);
    cylinder(2, 34, 40, 21, 21, 7);
    for (var i = 0; i < 4; i++) {
      final a = math.pi / 4 + i * math.pi / 2;
      cylinder(2, 40, 43, 2.5, 2.5, 8, v: 16 * math.cos(a), w: 16 * math.sin(a), sides: 6);
    }
    cylinder(2, 40, 56, 12, 8, 7);
    cylinder(2, 56, 69, 4, 4, 8);
  }
  if (t.info.drive == ValveDrive.actuator) {
    cylinder(2, 68, 77, 10, 11, 8);
    cylinder(2, 77, 90, 20, 20, 13);
    cylinder(2, 90, 94, 20, 15, 8);
  } else if (t.info.drive == ValveDrive.lever) {
    cylinder(0, -4, 40, 2.8, 3.8, 3, w: 71);
  } else if (t.info.drive == ValveDrive.wheel) {
    final a = ring(2, 70, 23), b = ring(2, 74, 23), c = ring(2, 74, 20), d = ring(2, 70, 20);
    band(a, b, 9);
    band(b, c, 9);
    band(c, d, 9);
    band(d, a, 9);
    cylinder(0, -21, 21, 1.9, 1.9, 9, w: 72);
  }
}
