import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/library_component.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/screens/weld_journal_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';

import '../support/iso_sketch_fixture.dart';
import '../support/test_account.dart';
import '../support/test_database.dart';
import '../support/workshop_fonts.dart';

Widget _app(Widget home) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: home),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _seedCut() async {
  await ProjectDao().insert(Project(
    id: 'cut-h',
    name: 'Skid 27',
    materialGroup: 'CS',
    diameterMm: 114.3,
    wallThicknessMm: 6.02,
    currentDiameterMm: 114.3,
    stockLengthMm: 6000,
    sawKerfMm: 1,
    gapMm: 3,
    createdAt: 1,
    updatedAt: 1,
    lineNo: 'L-101',
    isoNo: 'ISO-42',
  ));
  for (final id in ['e1', 'e2']) {
    await ComponentLibraryDao().insert(LibraryComponent(
      id: id,
      materialGroup: 'CS',
      type: 'ELB90',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      axisMm: 152.4,
      lengthMm: null,
      measurementMode: null,
      diameterOutMm: null,
      createdAt: 0,
      updatedAt: 0,
    ));
  }
  await SegmentDao().insert({
    'id': 's1',
    'project_id': 'cut-h',
    'seq_no': 1,
    'diameter_mm': 114.3,
    'wall_thickness_mm': 6.02,
    'start_kind': 'axial',
    'start_library_id': 'e1',
    'start_value_mm': 0.0,
    'end_kind': 'axial',
    'end_library_id': 'e2',
    'end_value_mm': 0.0,
    'iso_ref': 'AXIS|AXIS',
    'iso_expr': '1690',
    'iso_mm': 1690.0,
    'cut_mm': 1690.0,
    'created_at': 1,
    'updated_at': 1,
  });
}

Map<String, Object?> _elbow(double x) => <String, Object?>{
      'kind': 'comp',
      'tool': 'elbow90',
      'pos': <double>[x, isoRow4],
      'dir': 0,
      'dir2': 4,
      'label': '',
      'dn': 100,
      'elbowSubtype': 'lr90',
      'cteMm': 152,
      'physicalLengthMm': null,
      'dnOut': null,
      'endA': null,
      'endB': null,
    };

Map<String, Object?> _sketch() => <String, Object?>{
      'format': 2,
      'name': '4"-CWS-2001',
      'gapMm': 3,
      'items': <Object?>[
        <String, Object?>{
          'kind': 'seg',
          'tool': 'pipe',
          'a': <double>[64.0, isoRow4],
          'b': <double>[192.0, isoRow4],
          'slope': '',
          'insulated': false,
          'calc': <String, Object?>{
            'iso': '2000',
            'ref': 'centreToCentre',
            'deducts': <Object?>[],
          },
        },
        _elbow(64),
        _elbow(192),
      ],
      'takeoutMemory': <String, Object?>{
        'values': <Object?>[],
        'lastDn': <String, Object?>{},
      },
    };

AiScanResult _scan() => AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        lineNumber: 'DN100-CWS-1234',
        drawingNumber: 'ISO-9',
        material: 'P235GH',
        schedule: '40',
      ),
      segments: [
        AiSegment(
          id: 's1',
          dimensionMm: 1000,
          rawDimension: '1000',
          fromId: 'e1',
          toId: 'e2',
          refFrom: 'CL',
          refTo: 'CL',
          confidence: AiConfidence.high,
        ),
      ],
      components: [
        AiComponent(id: 'e1', type: 'elbow90', confidence: AiConfidence.high),
        AiComponent(id: 'e2', type: 'elbow90', confidence: AiConfidence.high),
      ],
    );

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
    await AppDatabase.get();
    await loadWorkshopFonts();
  });
  tearDownAll(AppDatabase.clearTestingConfiguration);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'iso_notebook_hint_hidden': true});
    final db = await AppDatabase.get();
    for (final table in [
      'weld_quotes',
      'weld_journal',
      'cut_marks',
      'segments',
      'projects',
      'component_library',
      IsoDrawingDao.table,
    ]) {
      await db.delete(table);
    }
  });

  testWidgets('lista cięć: Do wyceny otwiera wycenę z policzonymi spoinami',
      (tester) async {
    await _seedCut();
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const CutListSummaryScreen(projectId: 'cut-h')));
    await _settle(tester);
    expect(find.text('Do wyceny'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fitter-to-quote')));
    await _settle(tester);
    expect(find.byType(QuoteEditPage), findsOneWidget);
    expect(find.textContaining('Do wyceny przekazano'), findsOneWidget);
    expect((await WeldQuoteDao().listAll()).single.joints, isNotEmpty);

    await tester.pageBack();
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('fitter-to-quote')));
    await _settle(tester);
    expect(find.textContaining('już w wycenie'), findsOneWidget);
    expect((await WeldQuoteDao().listAll()), hasLength(1));
  });

  testWidgets('lista cięć: Do dziennika dodaje spoiny i nie dubluje ich',
      (tester) async {
    await _seedCut();
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const CutListSummaryScreen(projectId: 'cut-h')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('fitter-to-journal')));
    await _settle(tester);
    expect(find.byType(WeldJournalScreen), findsOneWidget);
    expect(find.textContaining('Do dziennika spoin dodano'), findsOneWidget);
    final first = (await WeldJournalDao().listAll()).where((e) => !e.isDeleted);
    expect(first, isNotEmpty);
    expect(first.first.weldNo, 'W-001');
    expect(first.first.pipeName, 'L-101');
    expect(first.first.notes, contains('DN100'));

    await tester.pageBack();
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('fitter-to-journal')));
    await _settle(tester);
    expect(find.textContaining('już ma spoiny'), findsOneWidget);
    expect(
        (await WeldJournalDao().listAll()).where((e) => !e.isDeleted).length,
        first.length);
  });

  testWidgets('pusta lista cięć nie otwiera wyceny', (tester) async {
    await ProjectDao().insert(Project(
      id: 'empty',
      name: 'Pusty',
      materialGroup: 'CS',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: 3,
      createdAt: 1,
      updatedAt: 1,
    ));
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const CutListSummaryScreen(projectId: 'empty')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('fitter-to-quote')), findsNothing);
  });

  testWidgets('zeszyt ISO: Do wyceny tworzy projekt CUT i wycenę',
      (tester) async {
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'sketch-1',
      name: '4"-CWS-2001',
      json: jsonEncode(_sketch()),
      createdAt: 1000,
      updatedAt: 1000,
    ));
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const IsoNotebookScreen()));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.folder_open_outlined));
    await _settle(tester);
    expect(find.text('Do wyceny'), findsOneWidget);
    await tester.tap(find.text('Do wyceny'));
    await _settle(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sketch-project-od')), '114.3');
    await tester.enterText(
        find.byKey(const ValueKey('sketch-project-wall')), '6.02');
    await tester.tap(find.byKey(const ValueKey('sketch-project-create')));
    await _settle(tester);
    expect(find.byType(QuoteEditPage), findsOneWidget);
    expect((await ProjectDao().listAll()), hasLength(1));
    expect((await WeldQuoteDao().listAll()).single.joints, isNotEmpty);
  });

  testWidgets('zeszyt ISO: Do dziennika spoin tworzy wpisy W-001…',
      (tester) async {
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'sketch-1',
      name: '4"-CWS-2001',
      json: jsonEncode(_sketch()),
      createdAt: 1000,
      updatedAt: 1000,
    ));
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const IsoNotebookScreen()));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.folder_open_outlined));
    await _settle(tester);
    expect(find.text('Do dziennika spoin'), findsOneWidget);
    await tester.tap(find.text('Do dziennika spoin'));
    await _settle(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sketch-project-od')), '114.3');
    await tester.enterText(
        find.byKey(const ValueKey('sketch-project-wall')), '6.02');
    await tester.tap(find.byKey(const ValueKey('sketch-project-create')));
    await _settle(tester);
    expect(find.byType(WeldJournalScreen), findsOneWidget);
    final rows =
        (await WeldJournalDao().listAll()).where((e) => !e.isDeleted).toList();
    expect(rows, isNotEmpty);
    expect(rows.first.weldNo, 'W-001');
  });

  testWidgets('skaner ISO: Do wyceny z podsumowania skanu', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(ScanReviewScreen(
      scan: _scan(),
      suggestedName: 'Skan DN100',
      initialDiameterMm: 114.3,
      initialWallThicknessMm: 6.02,
    )));
    await _settle(tester);
    expect(find.byKey(const ValueKey('fitter-to-quote')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fitter-to-quote')));
    await _settle(tester);
    expect(find.byType(QuoteEditPage), findsOneWidget);
    expect((await WeldQuoteDao().listAll()).single.joints, isNotEmpty);
  });

  testWidgets('skaner ISO: Do dziennika spoin zapisuje projekt i wpisy',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(ScanReviewScreen(
      scan: _scan(),
      suggestedName: 'Skan DN100',
      initialDiameterMm: 114.3,
      initialWallThicknessMm: 6.02,
    )));
    await _settle(tester);
    final journalBtn = find.byKey(const ValueKey('fitter-to-journal'));
    expect(journalBtn, findsOneWidget);
    await tester.tap(journalBtn);
    await _settle(tester);
    // Zapis skanu może wymagać potwierdzenia pominiętych cięć.
    final save = find.textContaining('Zapisz');
    if (save.evaluate().isNotEmpty) {
      await tester.tap(save.last);
      await _settle(tester);
    }
    expect(find.byType(WeldJournalScreen), findsOneWidget);
    expect(
        (await WeldJournalDao().listAll()).where((e) => !e.isDeleted),
        isNotEmpty);
  });
}
