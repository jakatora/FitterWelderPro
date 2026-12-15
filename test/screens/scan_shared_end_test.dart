import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import '../support/test_database.dart';

AiScanResult sharedSample({bool collision = false}) => AiScanResult(
        schemaVersion: 2,
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-P-105',
            material: 'A312 TP304L',
            schedule: '10S'),
        segments: [
          AiSegment(
              id: 'P1',
              toId: collision ? null : 'K1',
              dimensionMm: 1100,
              confidence: AiConfidence.high),
          AiSegment(
              id: 'P2',
              fromId: collision ? 'fix_P1_b' : 'K1',
              dimensionMm: 1400,
              confidence: AiConfidence.high),
        ],
        components: [
          AiComponent(
              id: collision ? 'fix_P1_b' : 'K1',
              type: 'elbow90',
              confidence: AiConfidence.high)
        ]);

Future<void> enterManual(WidgetTester t, bool pl) async {
  await hit(t, keyOf('scan-end-P2-start'));
  await hit(t,
      find.textContaining(pl ? 'Wpisz take-out' : 'Type the take-out').first);
  await t.enterText(
      find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(TextField)),
      '180');
  await t.pumpAndSettle();
  await hit(t, find.text(pl ? 'Zapisz' : 'Save'));
}

void main() {
  useTestDatabase();
  for (final collision in [false, true]) {
    testWidgets(
        collision
            ? 'do not replace an unrelated elbow with a generated ID'
            : 'changing one shared elbow updates both runs only after confirmation',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1000, 2200);
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              home:
                  ScanReviewScreen(scan: sharedSample(collision: collision)))));
      await t.pumpAndSettle();
      if (!collision) {
        await enterManual(t, true);
        expect(find.text('CUT 1220.0 mm'), findsOneWidget);
      }
      Future<void> change() async {
        await hit(t, keyOf('scan-end-P1-end'));
        await hit(t, find.text('Kolano 45°').last);
      }

      await change();
      if (!collision) {
        expect(find.byType(AlertDialog), findsOneWidget);
        await hit(t, find.text('Anuluj'));
        expect(find.text('CUT 1220.0 mm'), findsOneWidget);
        expect(find.text('CUT 948.0 mm'), findsOneWidget);
        await change();
        await hit(t, keyOf('scan-confirm-shared'));
      }
      expect(find.text('CUT 1036.0 mm'), findsOneWidget);
      expect(find.text(collision ? 'CUT 1248.0 mm' : 'CUT 1336.0 mm'),
          findsOneWidget);
    });
  }
}
