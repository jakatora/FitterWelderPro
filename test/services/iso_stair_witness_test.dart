import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/services/iso_dimension_dots.dart';
import 'package:cut_list_app/services/iso_dimension_locations.dart';
import 'package:cut_list_app/services/iso_label_atlas.dart';
import 'package:cut_list_app/services/local_iso_offset.dart';
import 'package:cut_list_app/services/scan_to_project.dart';

const _size = Size(1480, 820);

// Five runs alternating between two axes. Extension lines at the elbows
// share two arrowheads. Supply known label boxes independently of OCR.
Future<List<OfflineIsoPrint>> _read(
    {bool faint = false,
    bool omitWitness = false,
    bool broken = false,
    bool omitHead = false}) async {
  final words = <double, List<Rect>>{};
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawColor(Colors.white, BlendMode.src);
  const taps = [
    Offset(105, 320),
    Offset(340, 456),
    Offset(555, 332),
    Offset(750, 445),
    Offset(945, 332),
    Offset(1380, 583)
  ];
  const numbers = ['420', '620', '420', '620', '1440'];
  Offset map(Offset p) {
    final x = p.dx, y = p.dy;
    final a = faint ? -.05 : .03;
    final f = faint ? .02 : .03;
    final project = 1 + f * (x / 1480 + y / 820 - 1);
    return Offset(740 + (x - 740 - (y - 410) * a) * .97 / project,
        410 + (y - 410 + (x - 740) * a) * .97 / project);
  }

  final ink = faint ? const Color(0xff939393) : Colors.black;
  void line(Offset p, Offset q, double w) => c.drawLine(
      map(p),
      map(q),
      Paint()
        ..color = ink
        ..strokeWidth = w);
  void dot(Offset p, double r) => c.drawCircle(map(p), r, Paint()..color = ink);
  void dim(Offset p, Offset q, Offset shift, String text) {
    final l = p + shift, r = q + shift;
    if (!omitWitness || p != taps.first) line(p, l, 1.4);
    line(q, r, 1.4);
    line(l, r, 1.7);
    final u = (r - l) / (r - l).distance, v = Offset(-u.dy, u.dx);
    for (final (start, d) in [(l, u), (r, -u)]) {
      if (omitHead && p == taps.first && start == l) continue;
      final shape = Path()..moveTo(map(start).dx, map(start).dy);
      for (final sign in [-1, 1]) {
        final next = map(start + d * 17 + v * sign.toDouble() * 4.5);
        shape.lineTo(next.dx, next.dy);
      }
      c.drawPath(shape..close(), Paint()..color = ink);
    }
    final center = map((l + r) * .5 + shift / shift.distance * 22);

    (words[double.parse(text)] ??= []).add(Rect.fromCenter(
        center: Offset(center.dx / 1480, center.dy / 820),
        width: .025,
        height: .024));
  }

  for (int i = 0; i < 5; i++) {
    if (broken && i == 0) {
      line(taps[0], Offset.lerp(taps[0], taps[1], .3)!, 10);
      line(Offset.lerp(taps[0], taps[1], .6)!, taps[1], 10);
    } else {
      line(taps[i], taps[i + 1], 10);
    }
    dim(taps[i], taps[i + 1], const Offset(0, -85), numbers[i]);
  }
  for (final at in taps) {
    dot(at, 7);
  }
  final pic = rec.endRecording();
  final img = await pic.toImage(1480, 820);
  final rgba = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  img.dispose();
  pic.dispose();

  final sheet = inspectIsoSheet((rgba: rgba, width: 1480, height: 820));
  return offlineIsoPrints(sheet, words, words, []);
}

void main() {
  testWidgets('shared arrow tips keep repeated lengths on their own pipes',
      (t) async {
    for (final faint in [false, true]) {
      final rows = (await t.runAsync(() => _read(faint: faint)))!;
      expect(rows, hasLength(5));
      final chain = LocalIsoChain.detect(rows.reversed.toList(), _size)!;
      final lengths = chain.prints.map((e) => e.readings.single).toList();
      expect(lengths, [1440, 620, 420, 620, 420]);
      expect(chain.prints.map((e) => e.box).toSet(), hasLength(5));
      final scan = chain.draft(
          directions: ['W', 'S', 'W', 'S', 'W'],
          lengths: lengths,
          dn: 50,
          hash: 'd' * 64,
          confirmedBw: true,
          gapMm: 3)!;
      final plan = planFromScan(scan, diameterMm: 60.3, wallThicknessMm: 2.77);
      // Open ends deduct one 76 mm elbow and one 3 mm gap. Inner runs deduct two.
      expect(plan.segments.map((e) => e.cutMm), [1361, 462, 262, 462, 341]);
    }
  });
  testWidgets(
      'a nearby number cannot repair a missing leader, tip or broken pipe',
      (t) async {
    for (final draw in [
      () => _read(omitWitness: true),
      () => _read(omitHead: true),
      () => _read(broken: true)
    ]) {
      final rows = (await t.runAsync(draw))!;
      expect(rows, hasLength(4));
      expect(rows.every((r) => r.box.center.dx > .22), isTrue);
      expect(rows.where((r) => r.readings.contains(420)), hasLength(1));
    }
  });
  test('the extra prefix check preserves original crops and photo coordinates',
      () {
    const span = (a: Offset(.15, .16), b: Offset(.65, .46));
    final normal = IsoLabelAtlas.layout([span], 1200, 800, below: true)!;
    final extra = IsoLabelAtlas.layout([span], 1200, 800,
        below: true, checkPrefix: {span})!;
    expect(extra.strips.take(2).map((s) => s.bounds),
        normal.strips.map((s) => s.bounds));
    expect(extra.strips, hasLength(4));
    final check = extra.strips[2];
    expect(check.retry, span);
    expect(check.zoom, greaterThan(1));
    final p = check.restore(check.origin + Offset(0, -20 * check.zoom));
    expect((p - check.mid).distance, closeTo(20, 1e-6));
    expect(check.restoreBox(check.bounds), isNull);
    final full = IsoLabelAtlas.layout(
        List.generate(
            30,
            (i) =>
                (a: Offset(.15, .16 + i * .01), b: Offset(.65, .46 + i * .01))),
        1200,
        800,
        below: true,
        checkPrefix: {span})!;
    expect(full.strips, hasLength(60));
    expect(full.strips.last.retry, isNull);
  });
}
