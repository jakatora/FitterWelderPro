import 'dart:convert';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _openButton = 'Otwórz zeszyt';

Widget _launcher() => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                      builder: (_) => const IsoNotebookScreen()),
                ),
                child: const Text(_openButton),
              ),
            ),
          ),
        ),
      ),
    );

Map<String, Object?> _comp(String tool, double x, double y, {int? dn}) =>
    <String, Object?>{
      'kind': 'comp',
      'tool': tool,
      'pos': <double>[x, y],
      'dir': 0,
      'dir2': tool.startsWith('elbow') ? 4 : null,
      'label': '',
      'dn': dn,
      'elbowSubtype': tool == 'elbow90' ? 'lr90' : null,
      'cteMm': tool == 'elbow90' ? 152 : null,
      'physicalLengthMm': tool == 'flange' ? 24 : null,
      'dnOut': null,
      'endA': null,
      'endB': null,
    };

Map<String, Object?> _splitSketch({bool brokenLength = false}) =>
    <String, Object?>{
      'format': 1,
      'name': 'Spool demo',
      'items': <Object?>[
        <String, Object?>{
          'kind': 'seg',
          'tool': 'pipe',
          'a': <double>[0.0, 0.0],
          'b': <double>[128.0, 0.0],
          'slope': '',
          'insulated': false,
          'calc': <String, Object?>{
            'iso': brokenLength ? '' : '2000',
            'ref': 'centreToCentre',
            'deducts': <Object?>[],
          },
        },
        <String, Object?>{
          'kind': 'seg',
          'tool': 'pipe',
          'a': <double>[128.0, 0.0],
          'b': <double>[256.0, 0.0],
          'slope': '',
          'insulated': false,
          'calc': <String, Object?>{
            'iso': '1500',
            'ref': 'centreToCentre',
            'deducts': <Object?>[],
          },
        },
        _comp('elbow90', 0, 0, dn: 100),
        _comp('spoolBreak', 128, 0),
        _comp('elbow90', 128, 0, dn: 100),
        _comp('flange', 256, 0, dn: 100),
      ],
      'takeoutMemory': <String, Object?>{
        'values': <Object?>[],
        'lastDn': <String, Object?>{},
      },
    };

void main() {
  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await AccountService.instance.load();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
  });
  tearDownAll(AppDatabase.clearTestingConfiguration);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'iso_notebook_hint_hidden': true});
    final db = await AppDatabase.get();
    await db.delete(IsoDrawingDao.table);
  });

  Future<void> boot(WidgetTester tester, Map<String, Object?> sketch) async {
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'sketch-spool',
      name: sketch['name']! as String,
      json: jsonEncode(sketch),
      createdAt: 1000,
      updatedAt: 1000,
    ));
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_launcher());
    await tester.pumpAndSettle();
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
  }

  testWidgets('lista cięć pokazuje SP-01 i SP-02, BOM otwiera spoole',
      (tester) async {
    await boot(tester, _splitSketch());
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('SP-01', skipOffstage: false), findsWidgets);
    expect(find.textContaining('SP-02', skipOffstage: false), findsWidgets);
    expect(find.textContaining('R1', skipOffstage: false), findsWidgets);
    await tester.tap(find.text('Zamknij'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('iso-bom-sheet')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('iso-bom-panel')), findsOneWidget);
    expect(find.byKey(const Key('iso-bom-spool-SP-01')), findsOneWidget);
    expect(find.byKey(const Key('iso-bom-spool-SP-02')), findsOneWidget);
    expect(find.byKey(const Key('iso-bom-text')), findsOneWidget);
    expect(find.textContaining('Kolano 90°'), findsWidgets);
  });

  testWidgets('baner walidacji pojawia się tylko przy realnym braku długości',
      (tester) async {
    await boot(tester, _splitSketch());
    expect(find.byKey(const Key('iso-route-issues')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await boot(tester, _splitSketch(brokenLength: true));
    expect(find.byKey(const Key('iso-route-issues')), findsOneWidget);
    expect(find.textContaining('Uwagi montażowe'), findsOneWidget);
    await tester.tap(find.byKey(const Key('iso-route-issues')));
    await tester.pumpAndSettle();
    expect(find.textContaining('R1'), findsWidgets);
    expect(find.textContaining('brak długości'), findsOneWidget);
  });

  testWidgets('stary szkic bez podziału spoola otwiera się i nie wymaga nowych pól',
      (tester) async {
    await boot(tester, _splitSketch()
      ..['items'] = [
        for (final item in _splitSketch()['items']! as List)
          if (item is! Map || item['tool'] != 'spoolBreak') item,
      ]);
    expect(find.text('Lista cięć'), findsOneWidget);
    await tester.tap(find.byKey(const Key('iso-bom-sheet')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('iso-bom-spool-SP-01')), findsOneWidget);
    expect(find.byKey(const Key('iso-bom-spool-SP-02')), findsNothing);
  });
}
