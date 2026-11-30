part of 'pid_mesh.dart';

/// Family outline in millimetres. D, A, B, C, Ø and ØE follow the manufacturer's
/// drawing; the individual castings, gears and disc opening are illustrative.
void _vfyLgModel(PipeTrace owner, VfyLg sku,
    ModelPoint Function(double, double, double) point, List<MeshSolid> solids) {
  final bore = sku.diameterMm / 2, face = sku.faceToFaceMm / 2;
  final rim = bore + (sku.belowAxisMm - bore) * .45;
  void band(TubeRing a, TubeRing b, int material, {bool capped = false}) =>
      solids.add((line: owner, a: a, b: b, material: material, capped: capped));

  TubeRing ring(int axis, double u, double r,
          {double v = 0, double w = 0, int sides = 32}) =>
      List.generate(sides, (i) {
        final angle = 2 * math.pi * i / sides;
        final a = v + r * math.cos(angle), b = w + r * math.sin(angle);
        return switch (axis) {
          0 => point(u, a, b),
          1 => point(a, u, b),
          _ => point(a, b, u)
        };
      });
  void cylinder(int axis, double from, double to, double r1, double r2, int mat,
          {double v = 0, double w = 0, int sides = 24}) =>
      band(ring(axis, from, r1, v: v, w: w, sides: sides),
          ring(axis, to, r2, v: v, w: w, sides: sides), mat,
          capped: true);
  void sleeve(
      int axis, double from, double to, double outer, double inner, int mat,
      {double v = 0, double w = 0, int sides = 32}) {
    final a = ring(axis, from, outer, v: v, w: w, sides: sides),
        b = ring(axis, to, outer, v: v, w: w, sides: sides);
    final c = ring(axis, to, inner, v: v, w: w, sides: sides),
        d = ring(axis, from, inner, v: v, w: w, sides: sides);
    band(a, b, mat);
    band(b, c, mat);
    band(c, d, 10);
    band(d, a, mat);
  }

  // The resilient seat forms a continuous dark lip on both mating faces.
  sleeve(0, -face + 1.4, face - 1.4, rim, bore + 5, 13);
  sleeve(0, -face, face, bore + 5.5, bore, 10);
  final lugOuter = (sku.belowAxisMm - rim) * .52;
  final boltCircle =
      (sku.belowAxisMm - lugOuter) / math.cos(math.pi / sku.lugCount);
  for (var i = 0; i < sku.lugCount; i++) {
    final angle = (i + .5) * 2 * math.pi / sku.lugCount;
    final y = boltCircle * math.cos(angle), z = boltCircle * math.sin(angle);
    // A cast rib connects each open boss to the body. Both mouths remain visible.
    TubeRing bridge(double x) => [
          for (final dr in [
            (rim - lugOuter, -.58),
            (boltCircle - lugOuter * .56, -.82),
            (boltCircle - lugOuter * .56, .82),
            (rim - lugOuter, .58)
          ])
            point(
                x,
                dr.$1 * math.cos(angle) - dr.$2 * lugOuter * math.sin(angle),
                dr.$1 * math.sin(angle) + dr.$2 * lugOuter * math.cos(angle))
        ];
    band(bridge(-face * .75), bridge(face * .75), 13, capped: true);
    sleeve(0, -face + 2, face - 2, lugOuter, lugOuter * .50, 13,
        v: y, w: z, sides: 20);
  }

  TubeRing disc(double side) => List.generate(40, (i) {
        final a = 2 * math.pi * i / 40, lateral = (bore - 1.2) * math.cos(a);
        return point(side * 1.8 + lateral * .48, lateral * .877,
            (bore - 1.2) * math.sin(a));
      });
  band(disc(-1), disc(1), 15, capped: true);
  cylinder(2, -rim + 1, rim, bore * .067 + 2, bore * .067 + 2, 8);
  final wheelR = VfyLg.wheelDiameterMm / 2, wheelZ = sku.aboveAxisMm - wheelR;
  final neckR = math.min(21.0, bore * .2 + 6);
  cylinder(2, rim - 3, wheelZ - 24, neckR * 1.15, neckR, 13);
  cylinder(2, wheelZ - 27, wheelZ - 21, neckR * 1.34, neckR * 1.34, 8);
  TubeRing gearFace(double z, double a, double b) => [
        for (final q in [
          (a - 4, b),
          (-a + 4, b),
          (-a, b - 4),
          (-a, -b + 4),
          (-a + 4, -b),
          (a - 4, -b),
          (a, -b + 4),
          (a, b - 4)
        ])
          point(q.$1, q.$2, z)
      ];
  band(gearFace(wheelZ - 21, 25, 27), gearFace(wheelZ + 15, 25, 27), 13,
      capped: true);
  band(gearFace(wheelZ + 15, 26, 28), gearFace(wheelZ + 19, 26, 28), 8,
      capped: true);
  for (final x in [-19.0, 19.0]) {
    for (final y in [-21.0, 21.0]) {
      cylinder(2, wheelZ + 19, wheelZ + 22, 3.3, 3.3, 8, v: x, w: y, sides: 6);
    }
  }
  const wheelY = -VfyLg.wheelOffsetMm;
  cylinder(1, wheelY + 1, -23, 5.5, 5.5, 8, w: wheelZ);
  cylinder(1, wheelY, wheelY + 11, 10, 10, 13, w: wheelZ);
  sleeve(1, wheelY, wheelY + 5, wheelR, wheelR - 4.8, 9, w: wheelZ, sides: 48);
  for (var i = 0; i < 3; i++) {
    final a = i * 2 * math.pi / 3 + .35;
    TubeRing spoke(double r, double y) => [
          for (final q in [(-2.2, -1.6), (2.2, -1.6), (2.2, 1.6), (-2.2, 1.6)])
            point(r * math.cos(a) - q.$1 * math.sin(a), y + q.$2,
                wheelZ + r * math.sin(a) + q.$1 * math.cos(a))
        ];
    band(spoke(7, wheelY + 7), spoke(wheelR - 2, wheelY + 2.5), 9,
        capped: true);
  }
}
