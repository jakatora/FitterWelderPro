import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import '../support/test_database.dart';

AiScanResult comparisonSample() => AiScanResult(
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-CWS-045',
            material: 'A312 TP304L',
            schedule: '10S'),
        segments: [
          AiSegment(
              id: 's1',
              dimensionMm: 1500,
              rawDimension: '1500',
              fromId: 'c0',
              toId: 'c1',
              confidence: AiConfidence.low),
          AiSegment(
              id: 's2',
              dimensionMm: 900,
              rawDimension: '900',
              fromId: 'c1',
              confidence: AiConfidence.high),
        ],
        components: [
          for (final n in ['c0', 'c1'])
            AiComponent(
                id: n,
                type: 'elbow90',
                label: 'ELBOW 90 LR',
                confidence: AiConfidence.high)
        ]);

Finder keyOf(String s) => find.byKey(Key(s));
Future<void> hit(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> waitForImage(WidgetTester t) async {
  for (var n = 0; n < 40; n++) {
    await t.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
    if (find
        .byType(RawImage)
        .evaluate()
        .any((e) => (e.widget as RawImage).image != null)) {
      return;
    }
  }
  fail('The local comparison photo did not decode.');
}

void main() {
  useTestDatabase();
  late Directory folder;
  late File file;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('iso-comparison-');
    file = File('${folder.path}/sheet.png');
  });
  tearDown(() {
    if (file.existsSync()) file.deleteSync();
    folder.deleteSync();
  });

  Future<void> start(WidgetTester t,
      {bool broken = false, bool tall = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2400);
    addTearDown(t.view.reset);
    if (broken) {
      file.writeAsBytesSync([5, 1, 7]);
    } else {
      await t.runAsync(() async {
        final r = ui.PictureRecorder();
        Canvas(r).drawColor(Colors.white, BlendMode.src);
        final pic = r.endRecording();
        final im = await pic.toImage(tall ? 300 : 600, tall ? 2400 : 300);
        final bytes = await im.toByteData(format: ui.ImageByteFormat.png);
        file.writeAsBytesSync(bytes!.buffer.asUint8List());
        im.dispose();
        pic.dispose();
      });
    }
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: comparisonSample(),
                imagePath: file.path,
                suggestedName: 'CHECK-ISO'))));
    await t.pumpAndSettle();
  }

  testWidgets(
      'a tall scan uses the same bounded photo for review and measurement',
      (t) async {
    await start(t, tall: true);
    final panel = find.descendant(
        of: keyOf('scan-review-drawing'), matching: find.byType(Image));
    final provider = t.widget<Image>(panel).image as ResizeImage;
    expect(provider.height, 2048);
    expect(provider.policy, ResizeImagePolicy.fit);
    await waitForImage(t);
    final raster = t
        .widget<RawImage>(find.descendant(
            of: keyOf('scan-review-drawing'), matching: find.byType(RawImage)))
        .image!;
    expect((raster.width, raster.height), (256, 2048));
    await hit(t, keyOf('scan-iso-s1'));
    final full = find.descendant(
        of: keyOf('iso-source-viewport'), matching: find.byType(Image));
    expect(t.widget<Image>(full).image, provider);
  });

  testWidgets(
      'Verify corrected inches with two elbows, save and read project back locally',
      (t) async {
    await start(t);
    await hit(t, keyOf('scan-iso-s1'));
    await waitForImage(t);
    expect(find.textContaining('ELBOW 90 LR'), findsNWidgets(2));
    await t.enterText(keyOf('scan-dimension-value'), '60"');
    await t.pumpAndSettle();
    expect(find.text('ISO 1524 mm'), findsOneWidget);
    expect(find.textContaining('Poprzednio 1500 mm'), findsOneWidget);
    await hit(t, keyOf('iso-plus'));
    double scale() => t
        .widget<InteractiveViewer>(keyOf('iso-source-viewport'))
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    expect(scale(), 2);
    await hit(t, keyOf('iso-full'));
    expect(keyOf('scan-dimension-value'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(scale(), 2);
    expect(find.text('60"'), findsOneWidget);
    await hit(t, keyOf('iso-fit'));
    expect(scale(), 1);
    await hit(t, keyOf('scan-save-dimension'));
    expect(find.text('CUT 1220.0 mm'), findsOneWidget);
    expect(find.text('Suma CUT: 1968.0 mm'), findsOneWidget);
    await hit(t, keyOf('scan-iso-s1'));
    expect(find.text('60"'), findsOneWidget);
    await t.enterText(keyOf('scan-dimension-value'), '700');
    await hit(t, find.text('Anuluj'));
    expect(find.text('Suma CUT: 1968.0 mm'), findsOneWidget);
    await t.runAsync(() async {
      await t.tap(find.text('Zapisz projekt'));
    });
    for (int i = 0; i < 30; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
      if (find.text('Lista cięć').evaluate().isNotEmpty) break;
    }
    final saved = await t.runAsync(() async {
      final project = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == 'CHECK-ISO');
      return SegmentDao().listForProject(project.id);
    });
    expect(saved, hasLength(2));
    expect(saved!.first.isoMm, 1524);
    expect(saved.first.cutMm, 1220);
    expect(saved.last.cutMm, 748);
    for (var i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
    }
  });
  testWidgets('Unreadable file and invalid expression do not confirm a cut',
      (t) async {
    await start(t, broken: true);
    await hit(t, keyOf('scan-iso-s1'));
    for (var i = 0;
        i < 35 &&
            find
                .textContaining('Nie udało się otworzyć zdjęcia')
                .evaluate()
                .isEmpty;
        i++) {
      await t.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(
        find.textContaining('Nie udało się otworzyć zdjęcia'), findsOneWidget);
    await t.enterText(keyOf('scan-dimension-value'), '60"+100mm');
    await t.pumpAndSettle();
    expect(
        t.widget<FilledButton>(keyOf('scan-save-dimension')).onPressed, isNull);
    await hit(t, find.text('Anuluj'));
    expect(find.text('Suma CUT: 748.0 mm'), findsOneWidget);
  });
}
