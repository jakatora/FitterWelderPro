import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'dart:io';
import '../support/test_database.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/services/local_iso_dimensions.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/local_iso_dimensions_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/widgets/account_session_popup.dart';
import 'package:cut_list_app/widgets/iso_reference_photo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import '../support/workshop_fonts.dart';

void main() {
  useTestDatabase();
  test(
      'map all four OCR passes back to one printed dimension, never guess duplicates',
      () {
    Map pass(int turn, List<num> box) => {
          'turns': turn,
          'notes': [
            {'text': '1500 mm', 'box': box},
            {'text': 'DN 100', 'box': box},
            {'text': '555 mm', 'box': box, 'upright': false},
          ]
        };
    final passes = [
      pass(0, [100, 80, 300, 120]),
      pass(1, [380, 100, 420, 300]),
      pass(2, [700, 380, 900, 420]),
      pass(3, [80, 700, 120, 900]),
    ];
    for (final raw in [
      ...passes,
      {'orientations': passes}
    ]) {
      final hints = localIsoHints(raw, 1000, 500);
      expect(hints.keys, [1500]);
      expect(hints[1500], const Rect.fromLTRB(.1, .16, .3, .24));
    }
    for (final other in [
      pass(0, [400, 110, 600, 150]),
      pass(0, [-5, 0, 85, 80]),
      pass(4, [100, 80, 300, 120]),
      pass(0, [])
    ]) {
      final hints = localIsoHints({
        'orientations': [...passes, other]
      }, 1000, 500);
      expect(hints.keys, [1500]);
      expect(hints[1500], isNull);
    }
  });
  late Directory folder;
  late IsoReferencePhoto photo;
  setUpAll(() async {
    await loadWorkshopFonts();
    folder = Directory.systemTemp.createTempSync('local-iso-');
    final f = File('${folder.path}/page.png')
      ..writeAsBytesSync(img.encodePng(img.Image(width: 520, height: 280)));
    photo = await IsoReferencePhoto.read(f.path);
  });
  tearDownAll(() async {
    await photo.preview.evict();
    folder.deleteSync(recursive: true);
  });
  testWidgets('a stored offline draft has no direct upload action', (t) async {
    SharedPreferences.setMockInitialValues({});
    final draft = localIsoDraft([
      (mm: 1500, dn: 100, start: LocalIsoEnd.open, end: LocalIsoEnd.elbow90)
    ]);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: IsoScannerScreen(initialScan: draft))));
    await t.pumpAndSettle();
    expect(find.textContaining('Szkic offline'), findsOneWidget);
    expect(find.textContaining('Anthropic'), findsNothing);
    expect(find.byTooltip('Analizuj AI'), findsNothing);
    expect(find.byIcon(Icons.auto_awesome), findsNothing);
  });
  for (final zoom in [false, true]) {
    testWidgets('account switch discards local photo and late OCR, zoom=$zoom',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final old = AccountService.instance;
      final client = MockClient((_) async => http.Response(
          '{"account":{"id":"qa-other"},"token":"fixture"}', 200));
      final guest = AccountService.forTesting(client);
      AccountService.instance = guest;
      addTearDown(() {
        AccountService.instance = old;
        guest.dispose();
        client.close();
      });
      await t.runAsync(guest.load);
      final read = Completer<Map<double, Rect?>>();
      AiScanResult? result;
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              home: Builder(
                  builder: (ctx) => Scaffold(
                      body: TextButton(
                          onPressed: () async {
                            result = await Navigator.push(
                                ctx,
                                ownerBoundPageRoute<AiScanResult>(
                                    builder: (_) => LocalIsoDimensionsScreen(
                                        photo: photo,
                                        reader: (_, update) {
                                          update(2);
                                          return read.future;
                                        })));
                          },
                          child: const Text('open')))))));
      await t.tap(find.text('open'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      if (zoom) {
        read.complete({1500: const Rect.fromLTRB(.1, .16, .3, .24)});
        await t.pumpAndSettle();
        await t.tap(find.text('1500 mm'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('ISO preview'));
        await t.pumpAndSettle();
        expect(find.text('ISO preview'), findsOneWidget);
      }
      await t.runAsync(() async {
        await guest.signIn('fixture', 'fixture');
      });
      await t.pump();
      if (!zoom) read.complete({1500: const Rect.fromLTRB(.1, .16, .3, .24)});
      await t.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
      expect(find.byType(LocalIsoDimensionsScreen), findsNothing);
      expect(find.text('ISO preview'), findsNothing);
      expect(find.text('1500 mm'), findsNothing);
      expect(result, isNull);
      expect(t.takeException(), isNull);
    });
  }
  for (final lang in [AppLanguage.pl, AppLanguage.en]) {
    testWidgets('choose local dimensions and review both ends in $lang',
        (t) async {
      final pl = lang == AppLanguage.pl;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(pl ? 320 : 360, 690);
      addTearDown(t.view.reset);
      final read = Completer<Map<double, Rect?>>();
      AiScanResult? draft;
      final boundary = GlobalKey();
      await t.pumpWidget(RepaintBoundary(
          key: boundary,
          child: AppLanguageScope(
              controller: AppLanguageController(lang),
              child: MaterialApp(
                  theme: buildAppTheme(),
                  builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(textScaler: TextScaler.linear(1.5)),
                      child: child!),
                  home: Builder(
                      builder: (ctx) => Scaffold(
                          body: TextButton(
                              onPressed: () async {
                                draft = await Navigator.push(
                                    ctx,
                                    ownerBoundPageRoute<AiScanResult>(
                                        builder: (_) =>
                                            LocalIsoDimensionsScreen(
                                                photo: photo,
                                                reader: (_, update) {
                                                  update(2);
                                                  return read.future;
                                                })));
                              },
                              child: const Text('open'))))))));
      Finder key(String s) => find.byKey(Key(s));
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await t.tap(find.text('open'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(
          t
              .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator))
              .value,
          .5);
      expect(find.textContaining(pl ? '2 z 4' : '2 of 4'), findsOneWidget);
      if (pl) {
        read.complete({1500: const Rect.fromLTRB(.1, .16, .3, .24), 900: null});
      } else {
        read.completeError(StateError('unavailable'));
      }
      await t.pumpAndSettle();
      expect(key('local-save'), findsNothing);
      await tap(pl ? find.text('1500 mm') : key('local-manual'));
      await t.enterText(key('local-mm'), '1,500');
      await tap(key('local-add'));
      expect(find.textContaining(pl ? 'Wpisz mm' : 'Enter mm'), findsOneWidget);
      await t.enterText(key('local-mm'), '1500');
      await t.enterText(key('local-dn'), '100');
      await tap(find.byTooltip(pl ? 'Podgląd ISO' : 'ISO preview'));
      expect(find.text(pl ? 'Podgląd ISO' : 'ISO preview'), findsOneWidget);
      final hint = key('iso-box');
      if (pl) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)));
        await t.pumpAndSettle();
        expect(hint, findsOneWidget);
        final control = t
            .widget<InteractiveViewer>(key('iso-source-viewport'))
            .transformationController!;
        expect(control.value.getMaxScaleOnAxis(), greaterThan(1));
        // The black fixture must remain visible through the focus frame.
        final center = t.getCenter(hint);
        final sample = await t.runAsync(() async {
          final render = boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
          final snapshot = await render.toImage();
          try {
            final colors =
                await snapshot.toByteData(format: ui.ImageByteFormat.rawRgba);
            return colors!.getUint8(
                4 * (snapshot.width * center.dy.floor() + center.dx.floor()));
          } finally {
            snapshot.dispose();
          }
        });
        expect(sample, 0,
            reason: 'The outline must not cover the scanned dimension.');
        await tap(key('iso-fit'));
        expect(control.value.getMaxScaleOnAxis(), 1);
        await tap(key('iso-preview-turn'));
        expect(control.value.getMaxScaleOnAxis(), 1);
        await tap(key('iso-locate'));
        for (var i = 0; i < 4; i++) {
          expect(control.value.getMaxScaleOnAxis(), greaterThan(1));
          expect(
              t.getRect(key('iso-source-viewport')).contains(t.getCenter(hint)),
              isTrue);
          // Check the raw control, without scrolling the viewer for the test.
          await t.tap(key('iso-preview-turn'));
          await t.pumpAndSettle();
        }
        expect(hint, findsOneWidget);
      } else {
        expect(hint, findsNothing);
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.widget<TextFormField>(key('local-dn')).controller!.text, '100');
      await tap(key('local-add'));
      expect(find.textContaining(pl ? 'Wskaż zakończenie' : 'Choose an end'),
          findsNWidgets(2));
      for (final k in ['local-start', 'local-end']) {
        await tap(key(k));
        await tap(find.text(pl ? 'Kolano 90° LR' : '90° LR elbow').last);
      }
      await tap(key('local-add'));
      await tap(find.byTooltip(pl ? 'Usuń odcinek' : 'Remove run'));
      expect(key('local-save'), findsNothing);
      await tap(find.text(pl ? 'Cofnij' : 'Undo'));
      await tap(find.textContaining('1. 1500 mm'));
      expect(t.widget<TextFormField>(key('local-dn')).controller!.text, '100');
      await tap(key('local-add'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(find.text(pl ? 'Wróć' : 'Keep editing'));
      await tap(key('local-save'));
      expect(draft!.segments.single.dimensionMm, 1500);
      expect(draft!.components, hasLength(2));
      final plan = planFromScan(draft!);
      expect(
          plan.gaps
              .any((g) => g.code == ScanIssueCode.lowConfidence && g.blocking),
          isTrue);
      expect(t.takeException(), isNull);
    });
  }
}
