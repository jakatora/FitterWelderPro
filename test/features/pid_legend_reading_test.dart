import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:cut_list_app/features/pid_model/pid_legend_index.dart';
import 'package:cut_list_app/features/pid_model/pid_legend_reading.dart';
import 'package:cut_list_app/features/pid_model/pid_legend_cells.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import '../support/test_account.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/account_session_popup.dart';

Uint8List sampleLegend() {
  final sheet = img.Image(width: 640, height: 540);
  final ink = img.ColorRgb8(0, 0, 0);
  img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
  void line(int x, int y, int a, int b) =>
      img.drawLine(sheet, x1: x, y1: y, x2: a, y2: b, color: ink, thickness: 2);
  for (final x in [60, 580]) {
    line(x, 30, x, 510);
  }
  for (var i = 0; i < 7; i++) {
    line(60, 30 + i * 80, 580, 30 + i * 80);
  }
  for (final (n, name) in [
    'Kugelhahn',
    'Kogelkraan',
    'Ball valve',
    'Kugelhahn',
    'Kogelkraan',
    'Ball valve'
  ].indexed) {
    final y = 70 + 80 * n;
    line(98, y - 20, 98, y + 20);
    line(182, y - 20, 182, y + 20);
    line(98, y - 20, 120, y - 6);
    line(98, y + 20, 120, y + 6);
    line(182, y - 20, 160, y - 6);
    line(182, y + 20, 160, y + 6);
    img.drawCircle(sheet, x: 140, y: y, radius: 20, color: ink);
    img.drawString(sheet, name,
        font: img.arial48, x: 250, y: y - 29, color: ink);
  }
  return img.encodePng(sheet);
}

Future<List<List<String>>> conflictingSource(List<Uint8List> cells) async => [
      for (var i = 0; i < cells.length; i++)
        if (i == 0)
          ['Kugelhahn', 'Rückschlagventil']
        else if (i == 1)
          ['Kogelkraan']
        else if (i == 2)
          ['Ball valve']
        else
          <String>[],
    ];
Finder row(int n) => find.byKey(Key('legend-row-$n'));
Future<void> waitForLegend(WidgetTester t) async {
  for (var n = 0; n < 150 && row(0).evaluate().isEmpty; n++) {
    await t.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 35)));
    await t.pump(const Duration(milliseconds: 50));
  }
  expect(row(0), findsOneWidget);
  await t.pumpAndSettle();
}

Future<void> tapRow(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  useGuestAccount();
  late Uint8List sample;
  setUpAll(() {
    sample = sampleLegend();
  });
  test('Unseen table is segmented locally and keeps row order after rotation',
      () {
    expect(readPidLegendCells((sample, 0)), hasLength(6));
    final sideways =
        img.encodePng(img.copyRotate(img.decodePng(sample)!, angle: 90));
    final rows = readPidLegendCells((sideways, 3));
    expect(rows, hasLength(6));
    expect(rows.first.corners.first.dy, lessThan(rows.last.corners.first.dy));
  });
  test(
      'Exact translations may agree, OCR guesses and mixed alternatives cannot identify a valve',
      () {
    expect(LegendReading(['Kogelkraan', 'Ball valve']).valve, ValveType.ball);
    for (final choices in [
      ['Kugelhahn', 'Rückschlagventil'],
      ['Kugelhahn', 'X123'],
      ['Rückschlagventi'],
      ['P'],
      ['P-101'],
      <String>[]
    ]) {
      final reading = LegendReading(choices);
      expect(reading.valve, isNull, reason: '$choices');
      expect(reading.title(true), isEmpty);
    }
    expect(LegendReading(['Kappenventil Eck ohne\nSpindelverlängerung']).valve,
        ValveType.angle);
    expect(
        LegendReading(['Kappenventil, Durchgang mit Spindelverlängerung'])
            .valve,
        isNull);
    expect(
        LegendReading(['Kappenventil, Eck', 'mit Spindelverlängerung'],
                reviewed: true)
            .title(true),
        'Zawór kołpakowy kątowy · Z przedłużeniem trzpienia');
    expect(LegendReading(['Kogelkraan']).searchTerms, contains('Kugelhahn'));
  });
  testWidgets(
      'No assignment from conflicting OCR until the fitter explicitly types a match',
      (t) async {
    LegendValveChoice? choice;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Builder(
                builder: (ctx) => Scaffold(
                    body: TextButton(
                        onPressed: () async {
                          choice = await showDialog<LegendValveChoice>(
                              context: ctx,
                              builder: (_) => PidLegendIndex(
                                  bytes: sample,
                                  turns: 0,
                                  canIdentify: true,
                                  readText: conflictingSource));
                        },
                        child: const Text('Start')))))));
    await t.tap(find.text('Start'));
    await t.pump();
    await waitForLegend(t);
    await tapRow(t, row(0));
    final field = find.byKey(const Key('legend-caption'));
    final choose = find.byKey(const Key('legend-use'));
    expect(choose, findsNothing);
    await t.enterText(field, 'P-101');
    await t.pumpAndSettle();
    expect(choose, findsNothing);
    await t.enterText(field, 'Kugelhahn');
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.byKey(const Key('legend-meaning'))).data,
        'Zawór kulowy');
    expect(choice, isNull);
    await tapRow(t, find.byKey(const Key('legend-apply-caption')));
    expect(choice, isNull);
    await t.enterText(find.byKey(const Key('legend-search')), 'kogelKRAAN');
    await t.pumpAndSettle();
    expect(row(0), findsOneWidget);
    await tapRow(t, row(0));
    await tapRow(t, choose);
    expect(choice?.type, ValveType.ball);
    expect(choice?.original, 'Kugelhahn');
  });
  testWidgets(
      'Local OCR failure leaves row photos usable without guessed labels',
      (t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: PidLegendIndex(
                bytes: sample,
                turns: 0,
                readText: (_) async => throw const FormatException()))));
    await waitForLegend(t);
    await tapRow(t, row(0));
    expect(find.byKey(const Key('legend-caption')), findsOneWidget);
    expect(find.byKey(const Key('legend-use')), findsNothing);
    await t.enterText(find.byKey(const Key('legend-caption')), 'Kugelhahn');
    await t.pumpAndSettle();
    expect(find.text('Ball valve'), findsOneWidget);
    expect(find.byKey(const Key('legend-use')), findsNothing);
  });

  testWidgets(
      'Switching account closes both legend layers and drops the typed caption',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await seedSignedInAccount();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Builder(
                builder: (ctx) => Scaffold(
                    body: TextButton(
                        onPressed: () => showOwnerBoundDialog<void>(
                            context: ctx,
                            builder: (_) => PidLegendIndex(
                                bytes: sample,
                                turns: 0,
                                readText: conflictingSource)),
                        child: const Text('Start')))))));
    await t.tap(find.text('Start'));
    await t.pump();
    await waitForLegend(t);
    await tapRow(t, row(0));
    await t.enterText(
        find.byKey(const Key('legend-caption')), 'Private fixture');
    await t.pumpAndSettle();
    expect(find.text('Private fixture'), findsOneWidget);
    await AccountService.instance.signOut();
    await t.pumpAndSettle();
    expect(find.text('Private fixture'), findsNothing);
    expect(find.byType(PidLegendIndex), findsNothing);
    expect(find.text('Start'), findsOneWidget);
  });
}
