import 'dart:typed_data';

import 'package:cut_list_app/features/pid_model/pid_legend_cells.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'pid_legend_layout_test.dart' show croppedLegend;

/// Known row boundaries before scaling. The seam at x=170 separates
/// the symbol from text. Erase ink only within the indicated short strips.
Uint8List wornLegend({
  int width = 550,
  bool horizontal = true,
  bool vertical = true,
  bool blank = false,
  bool skew = false,
  int turns = 0,
  bool missing = false,
  bool split = true,
}) {
  final clean = img.decodePng(croppedLegend(blank: blank, divider: split))!;
  final page = img.Image(width: 550, height: 260);
  final y = [10, 82, 174, 250];
  final paper = img.ColorRgb8(255, 255, 255);
  img.fill(page, color: paper);
  for (var i = 0; i < 3; i++) {
    final row =
        img.copyCrop(clean, x: 0, y: 10 + 80 * i, width: 550, height: 81);
    img.compositeImage(
        page,
        img.copyResize(row,
            height: y[i + 1] - y[i] + 1,
            width: 550,
            interpolation: img.Interpolation.average),
        dstY: y[i]);
  }
  void erase(int l, int t, int r, int b) =>
      img.fillRect(page, x1: l, y1: t, x2: r, y2: b, color: paper);
  if (horizontal) {
    erase(split ? 294 : 211, 78, split ? 403 : 358, 86);
    if (split) erase(68, 170, 113, 178);
  }
  if (vertical) {
    erase(165, 120, 175, 134);
    erase(10, 42, 20, 54);
    erase(530, 206, 540, 219);
  }
  if (missing) erase(176, 77, 529, 87);
  var out = page;
  if (skew) {
    out = img.Image(width: 550, height: 282);
    img.fill(out, color: paper);
    for (final p in page) {
      out.setPixel(p.x, p.y + (p.x * .04).round(), p);
    }
  }
  if (width != 550) {
    out = img.copyResize(out,
        width: width, interpolation: img.Interpolation.average);
  }
  return img
      .encodePng(turns == 0 ? out : img.copyRotate(out, angle: turns * 90));
}

void verifyRows(Uint8List data,
    {int turns = 0, bool skew = false, bool blank = false, bool split = true}) {
  final rows = readPidLegendCells((data, 4 - turns));
  final actual = rows
      .map((r) => [
            r.divider,
            for (final p in r.corners)
              '${(p.dx * 550).round()},${(p.dy * (skew ? 282 : 260)).round()}'
          ])
      .toList();
  expect(rows, hasLength(blank ? 2 : 3), reason: '$actual');
  final y = [10, 82, 174, 250];
  for (final (n, row) in rows.indexed) {
    final i = blank ? n + 1 : n;
    if (split) expect(row.divider, closeTo(155 / 520, .022), reason: '$actual');
    for (final (j, p) in row.corners.indexed) {
      final x = j == 0 || j == 3 ? 15 : 535;
      expect(p.dx * 550, closeTo(x, 5), reason: '$actual');
      expect(p.dy * (skew ? 282 : 260),
          closeTo(y[j < 2 ? i : i + 1] + (skew ? x * .04 : 0), 5),
          reason: '$actual');
    }
  }
}

void main() {
  test('irregular control grid',
      () => verifyRows(wornLegend(horizontal: false, vertical: false)));
  test('short interruptions along vertical rules',
      () => verifyRows(wornLegend(horizontal: false)));
  test('two row breaks on opposite sides of the divider',
      () => verifyRows(wornLegend(vertical: false)));
  for (final (i, width) in [340, 550, 1100, 1650].indexed) {
    test('worn legend width $width, quarter turns $i',
        () => verifyRows(wornLegend(width: width, turns: i), turns: i));
  }
  for (final width in [340, 550, 1100, 1650]) {
    test('sloping rows with gaps at $width',
        () => verifyRows(wornLegend(width: width, skew: true), skew: true));
  }
  test('an empty symbol stays empty',
      () => verifyRows(wornLegend(blank: true), blank: true));
  test(
      'a broken line in an unsplit grid',
      () =>
          verifyRows(wornLegend(split: false, vertical: false), split: false));
  test('two tables stacked across a narrow white gutter keep all six rows', () {
    final page = img.Image(width: 550, height: 510);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    final photo =
        img.decodePng(wornLegend(horizontal: false, vertical: false))!;
    img.compositeImage(page, photo);
    img.compositeImage(page, photo, dstY: 252);
    final rows = readPidLegendCells((img.encodePng(page), 0));
    expect(rows, hasLength(6));
    for (final (i, row) in rows.indexed) {
      expect(row.divider, isNotNull);
      final top = [10, 82, 174][i % 3] + (i ~/ 3) * 252;
      expect(row.corners.first.dy * 510, closeTo(top, 4));
    }
  });
  for (final side in ['caption', 'symbol', 'offset']) {
    test('orphan $side column cannot be indexed as complete legend rows', () {
      final page =
          img.decodePng(wornLegend(horizontal: false, vertical: false))!;
      final white = img.ColorRgb8(255, 255, 255);
      final start = side == 'symbol' ? 18 : 174;
      final end = side == 'symbol' ? 166 : 532;
      for (final y in [82, 174]) {
        img.fillRect(page,
            x1: start, y1: y - 4, x2: end, y2: y + 4, color: white);
        if (side == 'offset') {
          img.drawLine(page,
              x1: start,
              y1: y + 11,
              x2: end,
              y2: y + 11,
              thickness: 2,
              color: img.ColorRgb8(0, 0, 0));
        }
      }
      final rows = readPidLegendCells((img.encodePng(page), 0));
      expect(rows, isEmpty, reason: rows.map((r) => r.corners).toString());
    });
  }
  test('JPEG sloped worn grid', () {
    final raw =
        img.encodeJpg(img.decodePng(wornLegend(skew: true))!, quality: 72);
    verifyRows(raw, skew: true);
  });
  test('two tables on opposite sides of a worn page use separate captions', () {
    final joined = img.Image(width: 1070, height: 260);
    final photo = img.decodePng(wornLegend(vertical: false))!;
    img.compositeImage(joined, photo);
    img.compositeImage(joined, photo, dstX: 520);
    final result = readPidLegendCells((img.encodePng(joined), 0));
    expect(result, hasLength(6));
    for (final (i, row) in result.indexed) {
      expect(row.divider, closeTo(155 / 520, .02));
      expect(row.corners.first.dx * 1070, closeTo(15 + 520 * (i % 2), 5));
      expect(row.corners[1].dx * 1070, closeTo(535 + 520 * (i % 2), 5));
    }
  });
  test(
      'never offer a double row or loose caption if the whole right separator is missing',
      () {
    final rows = readPidLegendCells(
        (wornLegend(vertical: false, horizontal: false, missing: true), 0));
    expect(rows, hasLength(1));
    for (final row in rows) {
      expect(row.corners.first.dy * 260, greaterThan(169));
      expect(row.divider, isNotNull);
    }
  });
}
