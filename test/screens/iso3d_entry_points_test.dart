import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';

AiScanResult _directedScan() => AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        lineNumber: 'DN100-3D',
        material: 'A312 TP316L',
        schedule: 'Sch 40',
      ),
      segments: [
        AiSegment(
          id: 's1',
          fromId: null,
          toId: 'c1',
          dimensionMm: 1500,
          rawDimension: '1500',
          direction: 'E',
          confidence: AiConfidence.high,
        ),
        AiSegment(
          id: 's2',
          fromId: 'c1',
          toId: null,
          dimensionMm: 900,
          rawDimension: '900',
          direction: 'N',
          confidence: AiConfidence.high,
        ),
      ],
      components: [
        AiComponent(
          id: 'c1',
          type: 'elbow90',
          label: '90° LR',
          confidence: AiConfidence.high,
        ),
      ],
    );

Widget _app(Widget home) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: home),
    );

void main() {
  useTestDatabase();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('skaner ISO otwiera podgląd 3D po odczycie', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(IsoScannerScreen(initialScan: _directedScan())));
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(tester);
      await tester.pump(const Duration(milliseconds: 120));
    }
    final button = find.byKey(const Key('iso-scanner-3d'));
    expect(button, findsOneWidget);
    expect(tester.widget<IconButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Podgląd 3D rurociągu'), findsOneWidget);
    expect(find.byKey(const Key('iso3d-reset')), findsOneWidget);
  });

  testWidgets('przegląd skanu otwiera podgląd 3D z odcinkami cięcia',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(ScanReviewScreen(scan: _directedScan())));
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(tester);
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(find.byKey(const Key('scan-review-3d')));
    await tester.pumpAndSettle();
    expect(find.text('Podgląd 3D rurociągu'), findsOneWidget);
  });

  testWidgets('zeszyt ISO ma pozycję podglądu 3D w menu Widok', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const IsoNotebookScreen()));
    await tester.pumpAndSettle();
    final view = find.byTooltip('Widok');
    if (view.evaluate().isEmpty) {
      await tester.tap(find.byTooltip('Więcej'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Widok'));
    } else {
      await tester.tap(view);
    }
    await tester.pumpAndSettle();
    expect(find.text('Podgląd 3D rurociągu'), findsOneWidget);
  });
}
