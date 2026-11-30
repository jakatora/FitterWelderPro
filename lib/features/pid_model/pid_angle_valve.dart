import 'dart:math' as math;

import 'pid_info.dart';
import 'pid_catalog.dart';
import 'pid_mesh.dart';
import 'pid_reader.dart';

// Local axes: side port +X, bottom port -Z, valve stem +Z.
// Exterior profiles and drawing positions from DIM148B5035-00 and DIM148B5200-02.
// Their public STEP models confirm the shoulders, rounded bonnet and two weld ends.
// The scan supplies the placement and port directions, not a manufacturer's part number.
class AngleValveModel {
  AngleValveModel(this.part, this.place, this.solids);
  final PipeTrace part;
  final ModelPoint Function(double, double, double) place;
  final List<MeshSolid> solids;

  static const casting = 7, machined = 8, iron = 9, bore = 10;

  void band(TubeRing a, TubeRing b, int material, {bool cap = false}) {
    solids.add((line: part, a: a, b: b, material: material, capped: cap));
  }

  TubeRing ring(double height, double radius, {bool side = false, int sides = 16}) =>
      List.generate(sides, (i) {
        final angle = 2 * math.pi * i / sides;
        final a = radius * math.cos(angle), b = radius * math.sin(angle);
        return side ? place(height, a, b) : place(a, b, height);
      });

  void profile(List<(double, double)> sections, int material, {bool side = false, int sides = 16}) {
    var last = ring(sections.first.$1, sections.first.$2, side: side, sides: sides);
    for (final section in sections.skip(1)) {
      final next = ring(section.$1, section.$2, side: side, sides: sides);
      band(last, next, material);
      last = next;
    }
  }

  void socket({required bool side}) {
    final end = side ? Sva15.axisToEndMm : -Sva15.axisToEndMm, sign = side ? 1.0 : -1.0;
    const outsideRadius = Sva15.weldOdMm / 2;
    final insideRadius = outsideRadius - (part.info.sva?.wallMm ?? 2.3);
    profile([
      (end - sign * 14, outsideRadius),
      (end - sign * 1.6, outsideRadius),
      (end, outsideRadius - 1.4),
      (end, insideRadius)
    ], machined, side: side);
    profile([(end, insideRadius), (end - sign * 16, insideRadius)], bore, side: side);
  }

  void handwheel() {
    const segments = 32;
    TubeRing rim(int i) {
      final a = 2 * math.pi * i / segments;
      return List.generate(8, (j) {
        final b = 2 * math.pi * j / 8;
        final r = 27 + 3 * math.cos(b);
        return place(r * math.cos(a), r * math.sin(a), 112.3 + 3.7 * math.sin(b));
      });
    }

    for (int i = 0; i < segments; i++) {
      band(rim(i), rim(i + 1), 11);
    }
    for (int i = 0; i < 3; i++) {
      final a = 2 * math.pi * i / 3;
      TubeRing spoke(double r, double width, double h) => List.generate(8, (j) {
            final w = width * math.cos(j * math.pi / 4);
            return place(r * math.cos(a) - w * math.sin(a), r * math.sin(a) + w * math.cos(a),
                h + 1.8 * math.sin(j * math.pi / 4));
          });
      band(spoke(4, 3.7, 100), spoke(16, 3.0, 104), 11);
      band(spoke(16, 3.0, 104), spoke(27, 3.4, 112.3), 11);
    }
    band(ring(96, 6.8), ring(101.4, 7.5), iron, cap: true);
    band(ring(101.4, 4.8, sides: 6), ring(104, 4.8, sides: 6), machined, cap: true);
  }

  void build() {
    final paint = switch (part.info.sva) {
      Sva15.ansiCap => 17,
      Sva15.dinWheel => 11,
      null => casting,
    };
    profile([
      (-34, 10.65),
      (-33, 12),
      (-29, 18),
      (-21, 18),
      (-18, 20.7),
      (-15, 21),
      (13, 21),
      (17, 22),
      (20, 24.5),
      (26, 24.5),
      (29, 27)
    ], paint);
    profile([(12, 19), (27, 18.2), (29, 18.2), (33, 11.3), (34, 10.65)], paint, side: true);
    socket(side: true);
    socket(side: false);
    // The cast nameplate is a raised flat pad on each side of the central body.
    for (final side in [-1.0, 1.0]) {
      TubeRing pad(double depth, double radius) => [
            for (var i = 0; i < 32; i++)
              place(
                  radius *
                      math.cos(i * math.pi / 16).sign *
                      math.pow(math.cos(i * math.pi / 16).abs(), .43),
                  side * depth,
                  radius *
                      math.sin(i * math.pi / 16).sign *
                      math.pow(math.sin(i * math.pi / 16).abs(), .43))
          ];
      band(pad(15.5, 16), pad(21.5, 14), paint, cap: true);
    }
    TubeRing bonnet(double height, double halfX, double halfY) => [
          for (var corner = 0; corner < 4; corner++)
            for (var i = 0; i <= 4; i++)
              place(
                  (corner == 0 || corner == 3 ? 1 : -1) * (halfX - 5) +
                      5 * math.cos((corner + i / 4) * math.pi / 2),
                  (corner < 2 ? 1 : -1) * (halfY - 5) +
                      5 * math.sin((corner + i / 4) * math.pi / 2),
                  height)
        ];
    band(bonnet(28.5, 29.5, 28), bonnet(31, 31.5, 30), paint);
    band(bonnet(31, 31.5, 30), bonnet(43, 31.5, 30), paint, cap: true);
    band(bonnet(43.3, 28.5, 28.5), bonnet(44.8, 28.5, 28.5), iron);
    band(bonnet(44.8, 30, 30), bonnet(55, 30, 30), paint, cap: true);
    for (final x in [-22.5, 22.5]) {
      for (final y in [-22.5, 22.5]) {
        TubeRing bolt(double height, double radius) => List.generate(
            6,
            (i) => place(x + radius * math.cos(i * math.pi / 3),
                y + radius * math.sin(i * math.pi / 3), height));
        band(bolt(55, 6.2), bolt(59.2, 6.2), machined);
        band(bolt(59.2, 6.2), bolt(60, 5.4), machined, cap: true);
      }
    }
    profile([(55, 17), (58.5, 17), (59.5, 15), (61, 15)], machined);
    switch (part.info.displayedDrive) {
      case ValveDrive.unknown:
        // The guide shows the capped industrial variant when the operator is unconfirmed.
        profile([
          (60, 18),
          (62, 19),
          (81.5, 19),
          (83.5, 17),
          (87, 15.8),
          (124.5, 11.3),
          (127.4, 10.3),
          (128, 8.5)
        ], 11);
        // The top is a square drive with a recessed square, visible in the STEP.
        TubeRing square(double z, double half) => [
              place(-half, -half, z),
              place(half, -half, z),
              place(half, half, z),
              place(-half, half, z)
            ];
        band(square(127.5, 8.5), square(143, 8.5), 11);
        band(square(143, 8.5), square(143, 4.1), 11);
        band(square(143, 4.1), square(134, 4.1), iron, cap: false);
        band(square(134, 4.1), square(133.8, 4.1), iron, cap: true);
        break;
      case ValveDrive.wheel:
        profile([
          (59.5, 15.5),
          (61, 15),
          (75, 15),
          (76.5, 13.8),
          (77.5, 10.4),
          (81.5, 10.4),
          (82, 8.6),
          (87, 8.6),
          (88, 7.4),
          (92, 7.4)
        ], machined);
        band(ring(92, 5), ring(98.5, 5), machined, cap: true);
        handwheel();
      case ValveDrive.actuator:
        band(ring(58, 5), ring(74, 5), machined, cap: true);
        band(ring(74, 14), ring(96, 14), 1, cap: true);
        profile([(95, 14), (99, 11), (100, .5)], iron);
      case ValveDrive.lever:
        band(ring(58, 5), ring(82, 5), machined, cap: true);
        TubeRing grip(double x) => List.generate(
            8, (j) => place(x, 3 * math.cos(j * math.pi / 4), 82 + 2 * math.sin(j * math.pi / 4)));
        band(grip(-4), grip(36), iron, cap: true);
    }
  }
}
