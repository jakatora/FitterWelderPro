import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
// ISO notebook → "Utwórz projekt CUT" and "Szczelina spoiny", driven through
// the real screen and real SQLite: the CUT the notebook shows, the CUT it
// writes into the project and the gap it keeps with the sketch.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:cut_list_app/widgets/iso_expression_keys.dart';

import '../support/iso_sketch_fixture.dart';
import '../support/test_account.dart';

const _openButton = 'Otwórz zeszyt';

Widget _launcher() => AppLanguageScope(
      controller: AppLanguageController(),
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

/// One DN100 pipe between two 90° LR elbows, ISO 2000 centre–centre, with a
/// 3 mm weld gap on the sketch: CUT = 2000 − 2×152 − 2×3 = 1690 mm.
Map<String, Object?> _sketch({double gap = 3}) => <String, Object?>{
      'format': gap > 0 ? 2 : 1,
      'name': '4"-CWS-2001',
      if (gap > 0) 'gapMm': gap,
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

void main() {
  setUpAll(() async {
    // Resolve the guest identity outside the widget fake-async clock.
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
    await db.delete('cut_marks');
    await db.delete('segments');
    await db.delete('projects');
  });

  Future<void> boot(WidgetTester tester, Map<String, Object?> sketch) async {
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'sketch-1',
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

  Future<void> openSketchMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.folder_open_outlined));
    await tester.pumpAndSettle();
  }

  testWidgets('linked ISO sketch shows only the correct parts after reopening and editing',
      (tester) async {
    final doc = _sketch();
    final items=doc['items'] as List;
    final template=items.first as Map;
    items.clear();
    for(var i=0;i<2;i++) {
      final x=100.0+i*146.0,y=220.0-i*72.0;
      items.add({...template,'a':[x,y],'b':[x+146.0,y-72.0],
          'calc':{...(template['calc'] as Map),'iso':'7000'}});
    }
    await boot(tester,doc);
    await openSketchMenu(tester);
    await tester.tap(find.text('Utwórz projekt CUT…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sketch-project-od')), '114.3');
    await tester.enterText(find.byKey(const ValueKey('sketch-project-wall')), '6.02');
    await tester.tap(find.byKey(const ValueKey('sketch-project-create')));
    await tester.pumpAndSettle();
    final project = (await ProjectDao().listAll()).single;
    final segs = await SegmentDao().listForProject(project.id);
    for(final s in segs){
      for(final part in [1, if(s.label=='R2') 2]) {
        await CutMarkDao().mark(projectId:project.id,segmentId:s.id,part:part,cutMm:7000);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(_launcher());
    await tester.pumpAndSettle();
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ucięto 1/2'), findsOneWidget);
    expect(find.textContaining('Ucięto 2/2'), findsOneWidget);
    await tester.tap(find.textContaining('Otwórz projekt ·'));
    await tester.pumpAndSettle();
    expect(find.byType(FitterScreen),findsOneWidget);
    expect(await ProjectDao().listAll(),hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pokaż R2 na szkicu'));
    await tester.pumpAndSettle();
    expect(find.text('R2\nUcięto 2/2'),findsOneWidget);
    await tester.tap(find.byTooltip('Edytuj wymiar R2'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first,'7100');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds:700));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ucięto 2/2'),findsNothing);
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Szkic i projekt różnią się'),findsOneWidget);
    expect(find.textContaining('Ucięto 1/2'),findsOneWidget);
    expect(find.textContaining('Ucięto 2/2'),findsNothing);
    expect((await SegmentDao().listForProject(project.id)).last.cutMm,7000);
  });

  testWidgets('szczelina ze szkicu odejmuje się raz na każdy spawany koniec',
      (tester) async {
    await boot(tester, _sketch());
    expect(find.text('Suma CUT: 1690.0 mm'), findsOneWidget);

    // Change the gap to 0 → the pre-gap number, 2000 − 304.
    await openSketchMenu(tester);
    await tester.tap(find.text('Szczelina spoiny: 3 mm…'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('sketch-gap-field')), '0');
    await tester.tap(find.byKey(const ValueKey('sketch-gap-save')));
    await tester.pumpAndSettle();
    expect(find.text('Suma CUT: 1696.0 mm'), findsOneWidget);

    // …and 2,5 with the Polish comma → 2000 − 304 − 5.
    await openSketchMenu(tester);
    await tester.tap(find.text('Szczelina spoiny: 0 mm…'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('sketch-gap-field')), '2,5');
    await tester.tap(find.byKey(const ValueKey('sketch-gap-save')));
    await tester.pumpAndSettle();
    expect(find.text('Suma CUT: 1691.0 mm'), findsOneWidget);

    // The gap is part of the sketch: autosaved with it.
    await tester.pump(const Duration(milliseconds: 600));
    final stored = await IsoDrawingDao().getById('sketch-1');
    final doc = jsonDecode(stored!.json) as Map;
    expect(doc['gapMm'], 2.5);
    expect(doc['format'], 2);

    await tester.pageBack();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'utwórz projekt CUT: segment w bazie ma CUT zeszytu i gap szkicu, '
      'po utworzeniu otwiera się projekt', (tester) async {
    await boot(tester, _sketch());
    expect(find.text('Suma CUT: 1690.0 mm'), findsOneWidget);

    await openSketchMenu(tester);
    await tester.tap(find.text('Utwórz projekt CUT…'));
    await tester.pumpAndSettle();
    expect(find.text('Utwórz projekt CUT ze szkicu'), findsOneWidget);
    expect(find.textContaining('S01 · R1'), findsOneWidget);
    expect(find.textContaining('CUT 1690.0 mm'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('sketch-project-create')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    final projects = await ProjectDao().listAll();
    expect(projects, hasLength(1));
    final project = projects.single;
    expect(project.name, '4"-CWS-2001');
    expect(project.gapMm, 3);
    expect(project.diameterMm, 114.3, reason: 'DN100 read off the elbows');
    final segs = await SegmentDao().listForProject(project.id);
    expect(segs, hasLength(1));
    expect(segs.single.cutMm, 1690);
    expect(segs.single.isoExpr, '2000');
    expect(find.byType(FitterScreen), findsOneWidget);
  });

  testWidgets('Szczelina 2,25 mm nie zmienia się po otwarciu i zatwierdzeniu',
      (tester) async {
    await boot(tester, _sketch());
    await openSketchMenu(tester);
    await tester.tap(find.text('Szczelina spoiny: 3 mm…'));
    await tester.pumpAndSettle();
    final gap = find.byKey(const ValueKey('sketch-gap-field'));
    final save = find.byKey(const ValueKey('sketch-gap-save'));
    await tester.enterText(gap, '2,25');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Suma CUT: 1691.5 mm'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
    await openSketchMenu(tester);
    await tester.tap(find.textContaining('Szczelina spoiny:'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(gap).controller!.text, '2.25');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Suma CUT: 1691.5 mm'), findsOneWidget);

    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Do cięcia 1691.5 mm'), findsOneWidget);
    await tester.tap(find.text('Utwórz projekt CUT'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Szczelina spoiny: 2.25 mm'), findsOneWidget);
    tester.view.physicalSize = const Size(360, 710);
    await tester.pumpAndSettle();
    final wall = find.byKey(const ValueKey('sketch-project-wall'));
    await tester.ensureVisible(wall);
    final create = find.byKey(const ValueKey('sketch-project-create'));
    await tester.enterText(wall, '60');
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(await ProjectDao().listAll(), isEmpty);
    expect(find.textContaining('Podaj grubość ścianki').hitTestable(), findsOneWidget);
    await tester.enterText(wall, '6,02');
    await tester.tap(create);
    await tester.pumpAndSettle();
    final project = (await ProjectDao().listAll()).single;
    expect(project.gapMm, 2.25);
    final segment = (await SegmentDao().listForProject(project.id)).single;
    expect(segment.wallThicknessMm, 6.02);
    expect(segment.diameterMm, 114.3);
    expect(segment.cutMm, 2000 - 2 * 152 - 2 * 2.25);
    expect(segment.label, 'R1');
    expect(find.byType(FitterScreen), findsOneWidget);
  });

  testWidgets('pomiar do sprawdzenia nie trafia do CUT przed potwierdzeniem',
      (tester) async {
    final sketch = _sketch()..['format'] = 7;
    final calc = ((sketch['items'] as List).first as Map)['calc'] as Map;
    calc['needsCheck'] = true;
    await boot(tester, sketch);
    expect(find.text('Suma CUT: 1690.0 mm'), findsNothing);
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('pomiar do sprawdzenia'), findsWidgets);
    expect(find.textContaining('1690'), findsNothing);
    String? summary;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        summary = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.byTooltip('Kopiuj'));
    await tester.pumpAndSettle();
    expect(summary, contains('ISO: 2000'));
    expect(summary, contains('pomiar do sprawdzenia'));
    expect(summary, isNot(contains('1690')));
    await tester.tap(find.byKey(const ValueKey('iso-check-R1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('iso-needs-check')), findsOneWidget);
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zamknij'));
    await tester.pumpAndSettle();
    final canvas = find.byWidgetPredicate((w) =>
        w is Semantics &&
        (w.properties.label?.startsWith('Płótno szkicu izometrycznego') ??
            false));
    final flag = find.byKey(const ValueKey('iso-needs-check'));
    Future<void> edit() async {
      await tester.tapAt(tester.getCenter(canvas));
      await tester.pumpAndSettle();
      await tester.ensureVisible(flag);
      await tester.pumpAndSettle();
    }

    Future<void> ok() async {
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
    }

    await edit();
    expect(tester.widget<CheckboxListTile>(flag).value, isTrue);
    expect(find.byKey(const ValueKey('iso-preview-cut-value')), findsNothing);
    await tester.tap(flag);
    await tester.pumpAndSettle();
    expect(find.text('1690.0 mm'), findsOneWidget);
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    await edit();
    expect(tester.widget<CheckboxListTile>(flag).value, isTrue);
    await tester.enterText(find.byType(TextField).first, '2010');
    await ok();
    final saved = await IsoDrawingDao().getById('sketch-1');
    final json = jsonDecode(saved!.json) as Map;
    expect(json['format'], 7);
    expect(json['items'][0]['calc']['iso'], '2010');
    expect(json['items'][0]['calc']['needsCheck'], isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(_launcher());
    await tester.pumpAndSettle();
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
    await edit();
    expect(tester.widget<CheckboxListTile>(flag).value, isTrue);
    await tester.tap(flag);
    await tester.pumpAndSettle();
    await ok();
    expect(find.text('Suma CUT: 1700.0 mm'), findsOneWidget);
    final checked = jsonDecode((await IsoDrawingDao().getById('sketch-1'))!.json);
    expect(checked['format'], 2);
    expect(checked['items'][0]['calc']['needsCheck'], isNull);
    await edit();
    await tester.tap(flag);
    await tester.pumpAndSettle();
    await ok();
    expect(find.textContaining('1700.0 mm'), findsNothing);
    expect(find.text('Odcinki: 0/1'), findsOneWidget);
    await tester.tap(find.byTooltip('Wprowadź wymiary'));
    await tester.pumpAndSettle();
    expect(find.text('Do sprawdzenia · bez CUT'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '2200');
    await tester.tap(find.text('Oblicz cut list'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 700));
    final batch = jsonDecode((await IsoDrawingDao().getById('sketch-1'))!.json);
    expect(batch['items'][0]['calc']['iso'], '2200');
    expect(batch['items'][0]['calc']['needsCheck'], isTrue);
    expect(find.textContaining('1890.0 mm'), findsNothing);
    expect(await ProjectDao().listAll(), isEmpty);
  });

  testWidgets('wylogowanie ukrywa otwarty pomiar i nie zatwierdza wpisu',
      (tester) async {
    await tester.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    final sketch = _sketch()..['format'] = 7;
    (((sketch['items'] as List).first as Map)['calc'] as Map)['needsCheck'] = true;
    await boot(tester, sketch);
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('iso-check-R1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '2185');
    await tester.pumpAndSettle();
    await tester.runAsync(AccountService.instance.signOut);
    await tester.pumpAndSettle();
    expect(find.text('2185'), findsNothing);
    expect(find.byKey(const ValueKey('iso-needs-check')), findsNothing);
    expect(find.textContaining('4"-CWS-2001'), findsNothing);
    final rows = await (await AppDatabase.get()).query(IsoDrawingDao.table);
    expect(rows.single['json'], isNot(contains('2185')));
    expect(await IsoDrawingDao().getById('sketch-1'), isNull);
  });

  testWidgets('pole ISO zeszytu: klawiatura liczbowa + pasek operatorów',
      (tester) async {
    await boot(tester, _sketch(gap: 0));
    // The saved, symmetric pipe is centred when the drawing is opened.
    final canvas = find.byWidgetPredicate((w) =>
        w is Semantics &&
        (w.properties.label?.startsWith('Płótno szkicu izometrycznego') ??
            false));
    await tester.tapAt(tester.getCenter(canvas));
    await tester.pumpAndSettle();
    expect(find.text('Wymiar / cięcie odcinka'), findsOneWidget);

    final isoField = find.byWidgetPredicate((w) =>
        w is TextField && w.controller?.text == '2000');
    expect(isoField, findsOneWidget);
    final tf = tester.widget<TextField>(isoField);
    expect(tf.keyboardType,
        const TextInputType.numberWithOptions(decimal: true));
    expect(find.byType(IsoExpressionKeyBar), findsOneWidget);

    // The + key edits the ISO field; the live CUT follows.
    final ctrl = tf.controller!;
    final field = find.byWidgetPredicate(
        (w) => w is TextField && identical(w.controller, ctrl));
    await tester.tap(find.byKey(const ValueKey('iso-key-+')));
    await tester.pumpAndSettle();
    expect(ctrl.text, '2000+');
    await tester.enterText(field, '2000+100');
    await tester.pumpAndSettle();
    expect(find.text('1796.0 mm'), findsOneWidget);
  });
}
