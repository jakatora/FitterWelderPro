import 'dart:typed_data';

import 'package:cut_list_app/features/pid_model/pid_legend_cells.dart';
import 'package:cut_list_app/features/pid_model/pid_legend_index.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/test_account.dart';
import 'package:image/image.dart' as img;
import 'pid_legend_reading_test.dart'
    show sampleLegend, conflictingSource, waitForLegend, tapRow, row;

Uint8List croppedLegend(
    {int rows = 3,
    bool divider = true,
    int width = 550,
    bool blank = false,
    int turns = 0,
    bool columns = false}) {
  final page = img.decodePng(sampleLegend())!;
  final h = rows * 80 + 20;
  var crop = img.copyCrop(page, x: 45, y: 20, width: 550, height: h);
  if (divider) {
    img.drawLine(crop,
        x1: 170,
        y1: 10,
        x2: 170,
        y2: h - 10,
        thickness: 2,
        color: img.ColorRgb8(0, 0, 0));
    if (blank) {
      img.fillRect(crop,
          x1: 22, y1: 16, x2: 161, y2: 83, color: img.ColorRgb8(255, 255, 255));
    }
  }
  if (columns) {
    final both = img.Image(width: 1070, height: h);
    img.fill(both, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(both, crop);
    img.compositeImage(both, crop, dstX: 520);
    crop = both;
  }
  if (width != crop.width) {
    crop = img.copyResize(crop,
        width: width, interpolation: img.Interpolation.average);
  }
  return img
      .encodePng(turns == 0 ? crop : img.copyRotate(crop, angle: turns * 90));
}

void main() {
  useGuestAccount();
  testWidgets('explain competing captions in Polish without selecting a valve',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(640, 340);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: PidLegendIndex(
                bytes: croppedLegend(),
                turns: 0,
                canIdentify: true,
                readText: conflictingSource))));
    await waitForLegend(t);
    await tapRow(t, row(0));
    final enlarge = find.byKey(const Key('legend-enlarge'));
    await tapRow(t, enlarge);
    final photo = t.getRect(find.byType(InteractiveViewer).last);
    expect(photo.top, greaterThanOrEqualTo(kToolbarHeight - 1));
    expect(photo.bottom, lessThanOrEqualTo(341));
    await tapRow(t, enlarge);
    expect(find.text('Możliwe odczyty'), findsOneWidget);
    final alternatives = find.byKey(const Key('legend-alternatives'));
    expect(
        find.descendant(of: alternatives, matching: find.text('Zawór kulowy')),
        findsOneWidget);
    expect(
        find.descendant(of: alternatives, matching: find.text('Zawór zwrotny')),
        findsOneWidget);
    expect(find.byKey(const Key('legend-use')), findsNothing);
    final input = find.byKey(const Key('legend-caption'));
    await t.enterText(input, 'P-101');
    await t.pumpAndSettle();
    expect(find.byKey(const Key('legend-use')), findsNothing);
    await t.enterText(input, 'Kugelhahn');
    await t.pumpAndSettle();
    expect(find.byKey(const Key('legend-use')), findsOneWidget);
    await tapRow(t, find.byTooltip('Wyczyść'));
    expect(find.byKey(const Key('legend-use')), findsNothing);
  });

  test(
      'JPEG compression preserves separate cells and excludes an isolated frame',
      () {
    final jpg = img.encodeJpg(img.decodePng(croppedLegend())!, quality: 74);
    final rows = readPidLegendCells((jpg, 0));
    expect(rows, hasLength(3));
    for (final cell in rows) {
      expect(cell.divider, closeTo(155 / 520, .02));
    }
    expect(readPidLegendCells((croppedLegend(rows: 1), 0)), isEmpty);
  });
  for (final width in [340, 550, 1100, 1650]) {
    test(
        'three close-up rows include the symbol, divider and caption at width $width',
        () {
      final rows = readPidLegendCells((croppedLegend(width: width), 0));
      expect(rows, hasLength(3));
      for (final (i, row) in rows.indexed) {
        expect(row.corners.first.dx, closeTo(15 / 550, .015));
        expect(row.corners[1].dx, closeTo(535 / 550, .015));
        expect(row.corners.first.dy, closeTo((10 + 80 * i) / 260, .022));
        final icon = img.decodePng(row.symbol)!;
        expect(icon.width / icon.height, inInclusiveRange(1.7, 2.2));
      }
    });
  }
  test('two unsplit rows fit a tightly cropped photo even when rotated', () {
    for (final n in [0, 1, 2, 3]) {
      final rows = readPidLegendCells(
          (croppedLegend(rows: 2, turns: n, divider: false), 4 - n));
      expect(rows, hasLength(2));
      expect(rows.first.corners.first.dy, lessThan(rows.last.corners.first.dy));
    }
  });
  test('a blank symbol must never inherit the previous or next caption', () {
    final rows = readPidLegendCells((croppedLegend(blank: true), 0));
    expect(rows, hasLength(2));
    expect(rows.first.corners.first.dy, closeTo(90 / 260, .015));
  });
  test('two neighbouring legend tables keep independent symbols and captions',
      () {
    final rows =
        readPidLegendCells((croppedLegend(columns: true, width: 1070), 0));
    expect(rows, hasLength(6));
    for (final i in [0, 1, 2]) {
      expect(rows[i * 2].corners.first.dx, closeTo(15 / 1070, .008));
      expect(rows[i * 2 + 1].corners.first.dx, closeTo(535 / 1070, .008));
    }
  });
}
