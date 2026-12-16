import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/services/scan_quote_import.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_weld_numbers.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/models/scan_sheet.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';

import '../../support/test_database.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

WeldEntry _weld(
  String id, {
  required String project,
  required String package,
  String type = 'BW',
  String od = '114.3',
  String t = '6.02',
  String position = '',
  String shopField = '',
}) =>
    WeldEntry(
      id: id,
      weldNo: id.toUpperCase(),
      projectName: project,
      pipeName: '',
      material: '',
      od: od,
      t: t,
      method: '',
      welder: '',
      date: '',
      notes: '',
      status: WeldStatus.pending,
      testPackage: package,
      jointType: type,
      position: position,
      shopField: shopField,
    );

WeldQuote _quote(QuoteSite site) => WeldQuote(
      id: 'q-import',
      number: 'WYC/2026/010',
      title: 'Dokończenie instalacji',
      site: site,
      createdAt: DateTime(2026, 10, 17).millisecondsSinceEpoch,
      updatedAt: DateTime(2026, 10, 17).millisecondsSinceEpoch,
    );

Future<void> _clean() async {
  final db = await AppDatabase.get();
  for (final t in [
    'weld_quotes',
    'weld_journal',
    'weld_journal_history',
    'weld_repairs',
    'iso_scans',
  ]) {
    await db.delete(t);
  }
}

Future<void> _openEditor(WidgetTester tester, WeldQuote quote) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(
      home: QuoteEditPage(
        quote: quote,
        settings: const QuoteSettings(),
        saveDelay: const Duration(milliseconds: 100),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<List<QuoteJoint>> _savedJoints(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await _settle(tester);
  final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
  return rows.single.joints;
}

IsoScanRecord repeatedScan() {
  final doc = jsonDecode(File('test/golden_iso/17-spoole-spoiny-montazowe.json')
      .readAsStringSync());
  final marks = doc['envelope']['result']['welds'];
  marks.last['number'] = ' fw1 ';
  return IsoScanRecord(
      id: 'sheet',
      name: 'Spool 17',
      envelopeJson: jsonEncode(doc['envelope']),
      createdAt: DateTime(2026, 12, 16, 7, 30).millisecondsSinceEpoch);
}

Future<void> fixSheetMarks({String? second = 'FW-018'}) async {
  final row = repeatedScan();
  final dao = IsoScanDao();
  final scan = AiScanResult.fromEnvelope(row.envelope!);
  final group = ScanWeldNumbers(weldMapOfScan(scan).welds, {}).groups.single;
  await dao.saveNumbers(await dao.readNumbers(row.projectRef), {
    group.id: ['FW1', second],
  });
}

Future<void> seedQuoteScan() async {
  await _clean();
  final db = await AppDatabase.get();
  await db.delete('segments');
  await db.delete('projects');
  final scan = repeatedScan();
  await IsoScanDao().insert(scan);
  final dao = WeldJournalDao();
  for (final id in ['cut', 'other']) {
    await ProjectDao().insert(Project(
        id: id,
        name: 'R-12',
        materialGroup: 'SS',
        diameterMm: 114.3,
        wallThicknessMm: 6.02,
        currentDiameterMm: 114.3,
        stockLengthMm: 6000,
        sawKerfMm: 1.5,
        gapMm: 0,
        createdAt: scan.createdAt + 100000,
        updatedAt: scan.createdAt + 100000,
        scanRef: id == 'cut' ? scan.projectRef : 'other-scan'));
    for (final ref in ['FW-017', 'W-018', 'GONE']) {
      await dao.insert(_weld('$id-$ref',
              project: 'R-12',
              package: '',
              od: id == 'cut' ? '88.9' : '168.3',
              t: '5.49',
              shopField:
                  ref == 'FW-017' ? WeldLocation.field : WeldLocation.shop)
          .copyWith(
              projectId: id,
              weldNo: ref,
              isoDrawing: 'ISO-P-3001',
              isoRev: 'A',
              spool: 'SP-02'));
    }
    await dao.softDelete('$id-GONE');
  }
  await db.update('weld_journal', {'owner_scope': 'account:other'},
      where: 'id = ?', whereArgs: ['cut-GONE']);
  await db.update('weld_journal', {'deleted_at': null},
      where: 'id = ?', whereArgs: ['cut-GONE']);
  await dao.softDelete('other-FW-017');
}

Future<void> changeArchivedSheet(String sheet) async {
  final record = repeatedScan();
  final dao = IsoScanDao();
  final scan = scanWithSegmentIds(AiScanResult.fromEnvelope(record.envelope!));
  final inputs = ScanCutEdits(
    scan: scan,
    identification: {'sheet': sheet},
    diameter: '114.3',
    wall: '6.02',
    gap: '0',
    material: 'SS',
    dn: {},
    thickness: {},
    takeouts: {},
    measuredSizes: {},
    spools: {},
    weldSpools: {},
    weldSizes: {},
    headers: {},
    stops: {},
  );
  await dao.saveCuts(
    await dao.readCuts(record.projectRef),
    inputs.encode(scan),
  );
}

Future<void> changeProjectSheet(String sheet) async {
  final db = await AppDatabase.get();
  final ref = repeatedScan().projectRef;
  await db.update(
    'projects',
    {'scan_sheet': scanSheetSnapshot(ref, null, correction: sheet)},
    where: 'id=?',
    whereArgs: ['cut'],
  );
}

Future<void> seedSheetQuote() async {
  await seedQuoteScan();
  await changeProjectSheet('02/09');
  await changeArchivedSheet('03/09');
  final db = await AppDatabase.get();
  await db.insert('segments', {
    'id': 'seg-1',
    'project_id': 'cut',
    'seq_no': 1,
    'diameter_mm': 88.9,
    'wall_thickness_mm': 5.49,
    'start_kind': 'logical',
    'start_value_mm': 0.0,
    'end_kind': 'axial',
    'end_value_mm': 114.0,
    'iso_ref': 'OPEN|AXIS',
    'iso_expr': '1300',
    'iso_mm': 1300.0,
    'cut_mm': 1186.0,
    'created_at': 10,
    'updated_at': 12,
  });
}

Future<void> seedSeparateSheets() async {
  await seedSheetQuote();
  final first = repeatedScan();
  final data = first.envelope!;
  data['result']['titleBlock']['sheet'] = '03/09';
  final other = IsoScanRecord(
    id: 'alternate',
    name: first.name,
    createdAt: first.createdAt + 500,
    envelopeJson: jsonEncode(data),
  );
  await IsoScanDao().insert(other);
  final db = await AppDatabase.get();
  await db.update(
    'projects',
    {
      'scan_ref': other.projectRef,
      'scan_sheet': scanSheetSnapshot(other.projectRef, other.envelope),
    },
    where: 'id=?',
    whereArgs: ['other'],
  );
  await WeldJournalDao().restore('other-FW-017');
}

Finder qKey(String key) => find.byKey(ValueKey(key));
Future<void> pressQuote(WidgetTester t, String key) async {
  final f = qKey(key);
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await _settle(t);
  await t.pumpAndSettle();
}

Future<void> _scanList(WidgetTester t) async {
  await t.runAsync(seedQuoteScan);
  await _openEditor(t, _quote(QuoteSite.shop));
  await pressQuote(t, 'import-joints');
  await pressQuote(t, 'import-source-scan');
}

void main() {
  useTestDatabase();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final route in ['journal', 'cut', 'linked', 'raw']) {
    testWidgets(
      'quote distinguishes the saved CUT from the current sheet via $route',
      (t) async {
        await t.runAsync(seedSheetQuote);
        await _openEditor(t, _quote(QuoteSite.shop));
        await pressQuote(t, 'import-joints');
        final scan = route == 'linked' || route == 'raw';
        await pressQuote(
          t,
          scan ? 'import-source-scan' : 'import-source-$route',
        );
        final saved = find.textContaining('Arkusz po korekcie · 02/09');
        final current = find.textContaining('Arkusz po korekcie · 03/09');
        expect(saved, findsOneWidget);
        if (scan) expect(current, findsOneWidget);
        await pressQuote(t, switch (route) {
          'linked' => 'import-linked-cut',
          'raw' => 'import-scan-sheet',
          'cut' => 'import-cut-cut',
          _ => 'journal-choice-cut',
        });
        if (route != 'raw') expect(saved, findsOneWidget);
        if (scan) expect(current, findsOneWidget);
        if (route == 'raw') {
          expect(find.textContaining('Arkusz wg skanu · 1/1'), findsOneWidget);
        }
        await t.runAsync(
          () => scan ? changeArchivedSheet('') : changeProjectSheet('04/09'),
        );
        await pressQuote(t, 'import-confirm');
        expect(qKey('import-confirm'), findsNothing);
        expect(find.text('Spróbuj ponownie'), findsOneWidget);
        await t.tap(find.text('Spróbuj ponownie'));
        await _settle(t);
        await t.pumpAndSettle();
        expect(current, findsNothing);
        expect(
          find.textContaining(
            scan ? 'Usunięto numer arkusza' : 'Arkusz po korekcie · 04/09',
          ),
          findsOneWidget,
        );
        if (scan) {
          await pressQuote(t, 'import-linked-cut');
          expect(saved, findsOneWidget);
          await pressQuote(t, 'import-confirm');
          final joint = (await _savedJoints(t)).single;
          expect((joint.count, joint.odMm, joint.wallMm), (2, 88.9, 5.49));
          expect(joint.scanOrigin!.marks, unorderedEquals(['FW-017', 'W-018']));
          expect(joint.label, 'R-12');
          await t.pump(const Duration(seconds: 5));
        }
      },
    );
  }

  testWidgets(
    'a linked journal uses every pricing field when checking a fresh or outdated preview',
    (t) async {
      await t.runAsync(() async {
        await seedSheetQuote();
        final db = await AppDatabase.get();
        await db.update(
          'weld_journal',
          {
            'pipe_name': 'CW-42',
            'material': 'P235GH',
            'test_package': 'T1',
            'method': '141',
          },
          where: 'project_id=?',
          whereArgs: ['cut'],
        );
      });
      await _openEditor(t, _quote(QuoteSite.shop));
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-scan');
      await pressQuote(t, 'import-linked-cut');
      await t.runAsync(() async {
        final db = await AppDatabase.get();
        await db.update(
          'weld_journal',
          {'test_package': 'T2'},
          where: 'project_id=?',
          whereArgs: ['cut'],
        );
      });
      await pressQuote(t, 'import-confirm');
      expect(
        find.textContaining('Skan lub spoiny zmieniły się'),
        findsOneWidget,
      );
      await t.tap(find.text('Spróbuj ponownie'));
      await _settle(t);
      await t.pumpAndSettle();
      await pressQuote(t, 'import-linked-cut');
      await pressQuote(t, 'import-confirm');
      final joint = (await _savedJoints(t)).single;
      final refs = joint.journalRows;
      final live = await t.runAsync(
        () => readJournalRevisions(refs.map((r) => r.key).toSet()),
      );
      expect(live, {for (final row in refs) row.key: row.revision});
      await t.pump(const Duration(seconds: 5));
      await _settle(t);
      expect(qKey('quote-cut-outdated'), findsNothing);
    },
  );

  test('untrusted sheet text cannot enter a quote snapshot', () {
    for (final value in ['someone@private.test', 'IMG01.png', '03;=99']) {
      final origin = ScanOrigin(
        'source',
        'raw',
        ['W-1'],
        page: (label: value, edited: true),
      );
      expect(origin.toJson().containsKey('printedPage'), isFalse);
      final row = {
        ...origin.toJson(),
        'printedPage': [value, true],
      };
      expect(ScanOrigin.read(row)!.page, isNull);
    }
    const empty = CutOrigin(
      'id',
      'r',
      ['1:end'],
      page: (label: null, edited: true),
    );
    expect(CutOrigin.read(empty.toJson())!.page, empty.page);
  });

  for (final linked in [false, true]) {
    testWidgets(
        'review uses selected journal material and site, not archived values (linked=$linked)',
        (t) async {
      await t.runAsync(() async {
        await seedSeparateSheets();
        final db = await AppDatabase.get();
        await db.update('weld_journal', {'material': 'A312 TP304L'},
            where: 'project_id=?', whereArgs: ['cut']);
        await db.update('weld_journal', {'material': 'unrelated grade'},
            where: 'project_id=?', whereArgs: ['other']);
        await db.update('weld_journal', {'material': 'hidden row'},
            where: 'id=?', whereArgs: ['cut-GONE']);
      });
      await _openEditor(t, _quote(QuoteSite.shop));
      await pressQuote(t, 'import-joints');
      await pressQuote(
          t, linked ? 'import-source-scan' : 'import-source-journal');
      await pressQuote(t, linked ? 'import-linked-cut' : 'journal-choice-cut');
      final warning = qKey('import-journal-settings');
      expect(warning, findsOneWidget);
      expect(find.textContaining('A312 TP304L'), findsOneWidget);
      expect(find.textContaining('Stal węglowa'), findsOneWidget);
      expect(find.textContaining('Na obiekcie · 1'), findsOneWidget);
      expect(find.textContaining('unrelated grade'), findsNothing);
      expect(find.textContaining('hidden row'), findsNothing);
      final boxes = find.byType(Checkbox);
      expect(boxes, findsWidgets);
      for (var i = 0; i < boxes.evaluate().length; i++) {
        await t.ensureVisible(boxes.at(i));
        await t.pumpAndSettle();
        await t.tap(boxes.at(i));
        await t.pumpAndSettle();
      }
      expect(warning, findsNothing);
    });
  }

  for (final linked in [false, true]) {
    testWidgets('separate a workshop grade before grouping equal sizes · linked=$linked',
        (t) async {
      await t.runAsync(() async {
        await seedQuoteScan();
        final dao = WeldJournalDao();
        for (final id in ['cut-W-018', 'cut-FW-017']) {
          final row = (await dao.getById(id))!;
          await dao.update(row.copyWith(material: ' 1.4404 '));
        }
        final row = (await dao.getById('cut-W-018'))!;
        await dao.insert(_weld('other-grade',
            project: row.projectName, package: '', od: row.od, t: row.t,
            shopField: WeldLocation.shop).copyWith(
                projectId: 'cut', weldNo: 'W-019', material: '1.4301'));
        await dao.insert(_weld('unknown',
            project: row.projectName, package: '', od: row.od, t: row.t)
            .copyWith(projectId: 'cut', weldNo: 'W-020'));
      });
      await _openEditor(t, _quote(QuoteSite.shop));
      Future<void> start(bool scan) async {
        await pressQuote(t, 'import-joints');
        await pressQuote(t, scan ? 'import-source-scan' : 'import-source-journal');
        await pressQuote(t, scan ? 'import-linked-cut' : 'journal-choice-cut');
      }

      await start(linked);
      expect(find.text('4×'), findsOneWidget);
      await pressQuote(t, 'import-batch');
      expect(find.descendant(of: qKey('batch-option-1'),
          matching: find.text('Warsztat · 1.4404')), findsOneWidget);
      expect(qKey('batch-option-3'), findsOneWidget);
      expect(qKey('batch-option-4'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('4×'), findsOneWidget);
      await pressQuote(t, 'import-batch');
      await pressQuote(t, 'batch-option-1');
      expect(find.text('1×'), findsOneWidget);
      final group = find.byWidgetPredicate(
          (w) => w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value.startsWith('import-group-'));
      expect(find.descendant(of: group, matching: find.textContaining('W-018')), findsOneWidget);
      expect(find.descendant(of: group, matching: find.textContaining('FW-017')), findsNothing);
      await pressQuote(t, 'import-confirm');
      final first = (await _savedJoints(t)).single;
      expect(first.count, 1);
      expect(first.journalRows.single.label, contains('W-018'));
      expect(first.scanOrigin!.marks, ['W-018']);
      expect(jsonEncode(first.toJson()), isNot(contains('1.4404')));
      await start(!linked);
      expect(find.text('3×'), findsOneWidget);
      await pressQuote(t, 'import-batch');
      await pressQuote(t, 'batch-option-2');
      expect(find.textContaining('W-020'), findsWidgets);
      expect(find.textContaining('Nie podano miejsca · 1'), findsOneWidget);
      await pressQuote(t, 'import-confirm');
      final next = await _savedJoints(t);
      expect(next, hasLength(2));
      expect(next.last.journalRows.single.label, contains('W-020'));
      expect(next.first.journalRows.single.key, first.journalRows.single.key);
    });
  }

  testWidgets('a position override must not move to different welds of the same size', (t) async {
    await _scanList(t);
    await pressQuote(t, 'import-linked-cut');
    Future<void> choose(String key) async {
      await pressQuote(t, 'import-batch');
      await pressQuote(t, key);
    }

    Future<void> incline() async {
      final menu = find.byTooltip('Pozycja spawania');
      await t.ensureVisible(menu);
      await t.pumpAndSettle();
      await t.tap(menu);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(
          CheckedPopupMenuItem<WeldPosition>, WeldPosition.hl045.labelPl));
      await t.pumpAndSettle();
      expect(find.textContaining('zmieniona ręcznie'), findsOneWidget);
    }

    await incline();
    await choose('batch-option-0');
    expect(find.textContaining('zmieniona ręcznie'), findsOneWidget);
    await choose('batch-option-1');
    expect(find.textContaining('zmieniona ręcznie'), findsNothing);
    await incline();
    await choose('batch-all');
    expect(find.textContaining('zmieniona ręcznie'), findsNothing);
    await pressQuote(t, 'import-confirm');
    final saved = (await _savedJoints(t)).single;
    expect((saved.count, saved.position), (2, WeldPosition.pa));
    await t.pump(const Duration(seconds: 5));
  });

  test('duplicate checks and missing sizes survive selecting just the workshop', () {
    final welds = uniqueScanWelds([
      for (final (id, number, location, od) in [
        ('one', 'W1', WeldLocation.shop, '60.3'),
        ('two', 'w1', WeldLocation.field, '60.3'),
        ('bad', 'W3', WeldLocation.shop, ''),
        ('ok', 'W4', WeldLocation.shop, '60.3'),
        ('other', 'W5', WeldLocation.field, '60.3'),
      ])
        importWeldFromJournal(_weld(id, project: 'P', package: '',
                od: od, t: '3.2', shopField: location)
            .copyWith(weldNo: number), linkedScan: true)
    ]);
    final batches = JournalImportBatches(welds,
        defaultPosition: defaultImportPosition(QuoteSite.shop), stainless: false);
    expect(batches.choices, hasLength(2));
    final workshop = batches.planFor(batches.choices.first);
    expect(workshop.weldCount, 1);
    expect(workshop.groups.single.refs, ['W4']);
    expect(workshop.skippedFor(ImportSkipReason.repeatedNumber), 2);
    expect(workshop.skippedFor(ImportSkipReason.noSize), 1);
    expect(batches.planFor(null).weldCount, 2);
  });

  for (final linked in [false, true]) {
    testWidgets('changed grade invalidates the narrowed preview · linked=$linked', (t) async {
      await t.runAsync(seedQuoteScan);
      await _openEditor(t, _quote(QuoteSite.shop));
      await pressQuote(t, 'import-joints');
      await pressQuote(t, linked ? 'import-source-scan' : 'import-source-journal');
      await pressQuote(t, linked ? 'import-linked-cut' : 'journal-choice-cut');
      await pressQuote(t, 'import-batch');
      await pressQuote(t, 'batch-option-0');
      await t.runAsync(() async {
        final dao = WeldJournalDao();
        final row = (await dao.getById('cut-W-018'))!;
        await dao.update(row.copyWith(material: 'P235GH'));
      });
      await pressQuote(t, 'import-confirm');
      expect(find.textContaining(linked ? 'Skan lub spoiny zmieniły się' : 'Dziennik zmienił się'),
          findsOneWidget);
      expect(qKey('import-confirm'), findsNothing);
      expect(qKey('import-batch'), findsNothing);
    });
  }

  testWidgets('switching open welds must not silently broaden a selected site', (t) async {
    await t.runAsync(() async {
      await seedQuoteScan();
      final dao = WeldJournalDao();
      final row = (await dao.getById('cut-W-018'))!;
      await dao.update(row.copyWith(date: '2026-12-16'));
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-journal');
    await pressQuote(t, 'journal-choice-cut');
    await pressQuote(t, 'import-batch');
    await pressQuote(t, 'batch-option-0');
    await pressQuote(t, 'import-only-open');
    expect(qKey('import-confirm'), findsNothing);
    expect(qKey('import-batch-empty'), findsOneWidget);
    await pressQuote(t, 'import-batch');
    await pressQuote(t, 'batch-all');
    expect(find.textContaining('FW-017'), findsWidgets);
    expect(qKey('import-confirm'), findsOneWidget);
  });

  testWidgets('compare only the picked shop welds across sheets with different marks',
      (t) async {
    await t.runAsync(() async {
      await seedSeparateSheets();
      final dao = WeldJournalDao();
      final row = (await dao.getById('other-W-018'))!;
      await dao.update(row.copyWith(weldNo: 'W-019'));
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    for (final id in ['cut', 'other']) {
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-scan');
      await pressQuote(t, 'import-linked-$id');
      await pressQuote(t, 'import-batch');
      await pressQuote(t, 'batch-option-0');
      await pressQuote(t, 'import-confirm');
      if (id == 'cut') {
        expect((await _savedJoints(t)).single.count, 1);
      }
    }
    final review = find.byType(BottomSheet).last;
    expect(find.descendant(of: review, matching: find.text('Ten sam rysunek ISO')), findsOneWidget);
    expect(find.descendant(of: review, matching: find.text('Spoiny: W-018.')), findsOneWidget);
    expect(find.descendant(of: review, matching: find.text('Spoiny: W-019.')), findsOneWidget);
    expect(find.textContaining('Te same oznaczenia'), findsNothing);
    expect(find.textContaining('FW-017'), findsNothing);
    await pressQuote(t, 'iso-review-cancel');
    expect((await _savedJoints(t)).single.count, 1);
    await pressQuote(t, 'import-confirm');
    await pressQuote(t, 'iso-review-add');
    final joints = await _savedJoints(t);
    expect(joints.expand((j) => j.scanOrigin!.marks), ['W-018', 'W-019']);
  });

  testWidgets(
    'FW-017 on two sheets of one revision needs a separate pricing decision',
    (t) async {
      await t.runAsync(seedSeparateSheets);
      await _openEditor(t, _quote(QuoteSite.shop));
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-journal');
      await pressQuote(t, 'journal-choice-cut');
      await pressQuote(t, 'import-confirm');
      final first = (await _savedJoints(t)).single;
      expect(first.scanOrigin!.page, (label: '02/09', edited: true));
      await t.pump(const Duration(seconds: 5));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      final saved = await t.runAsync(() async {
        await IsoScanDao().deleteById('sheet');
        return (await WeldQuoteDao().listAll()).single;
      });
      await _openEditor(t, saved!);
      expect(find.text('Arkusz po korekcie · 02/09'), findsOneWidget);
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-scan');
      await pressQuote(t, 'import-linked-other');
      await pressQuote(t, 'import-confirm');
      expect(
        find.textContaining('W wycenie · Dziennik · Rew. A · Arkusz 02/09'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Do dodania · Dziennik · Rew. A · Arkusz 03/09'),
        findsOneWidget,
      );
      expect(find.text('FW-017, W-018'), findsOneWidget);
      await pressQuote(t, 'iso-review-cancel');
      expect((await _savedJoints(t)).single.id, first.id);
      await pressQuote(t, 'import-confirm');
      await pressQuote(t, 'iso-review-add');
      final both = await _savedJoints(t);
      expect(both.map((j) => j.scanOrigin!.page!.label), ['02/09', '03/09']);
      expect(both.map((j) => j.odMm), [88.9, 168.3]);
      expect(both.map((j) => j.count), [2, 2]);
      expect(both.map((j) => j.scanOrigin!.sheet).toSet(), hasLength(2));
      await t.pump(const Duration(seconds: 5));
      await _settle(t);
      expect(qKey('quote-cut-outdated'), findsNothing);
      final refs = both.expand((j) => j.journalRows);
      final live = await t.runAsync(
        () => readJournalRevisions(refs.map((r) => r.key).toSet()),
      );
      expect(live, {for (final row in refs) row.key: row.revision});
      await t.runAsync(() async {
        final db = await AppDatabase.get();
        await db.update(
          'weld_journal',
          {'method': '135'},
          where: 'id=?',
          whereArgs: ['other-FW-017'],
        );
      });
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      final again = (await t.runAsync(() => WeldQuoteDao().listAll()))!.single;
      await _openEditor(t, again);
      await _settle(t);
      expect(qKey('quote-cut-outdated'), findsOneWidget);
      expect(
        find.textContaining('FW-017 (Arkusz wg skanu · 03/09)'),
        findsOneWidget,
      );
      expect(
        find.textContaining('FW-017 (Arkusz po korekcie · 02/09)'),
        findsNothing,
      );
    },
  );

  test(
    'manual rows distinguish blanks, drawings, packages and edited work', () async {
    await _clean();
    final dao = WeldJournalDao();
    for (final (id, drawing, no) in [
      ('a', 'ISO-A', 'W1'), ('b', ' iso-A ', ' w1 '),
      ('c', 'ISO-B', 'W1'), ('d', '', ''), ('e', '', ''),
    ]) {
      await dao.insert(_weld(id, project: '', package: id)
          .copyWith(isoDrawing: drawing, weldNo: no));
    }
    final source = (await dao.pricingSources()).single;
    List<ImportWeld> select(String? package) => journalPricingWelds(
        source, JournalImportFilter(testPackage: package));
    expect(select('a').single.skip, ImportSkipReason.repeatedNumber);
    expect(select('b').single.skip, ImportSkipReason.repeatedNumber);
    expect(select('c').single.skip, isNull);
    final rows = select(null);
    final plan = planQuoteImport(rows, defaultPosition: WeldPosition.pa);
    expect(plan.weldCount, 3);
    final priced = quoteJointsFromImport(plan,
        selected: {plan.groups.single.key}, newId: () => 'id');
    final joint = priced.single;
    expect(joint.journalRows.map((e) => e.key).toSet().length, 3);
    final quote = _quote(QuoteSite.shop).copyWith(joints: [
      joint.copyWith(count: 4, label: 'New name')
    ]);
    expect(JournalReview(rows, quote).excluded, 3);
    expect(JournalReview(rows, quote.copyWith(joints: [])).excluded, 0);
    final blank = (await dao.getById('e'))!;
    await dao.update(blank.copyWith(weldNo: 'FW-002', t: '4', projectName: 'A'));
    final renamed = (await dao.pricingSources()).singleWhere((s) => s.name == 'A');
    expect(JournalReview(journalPricingWelds(renamed, const JournalImportFilter()),
        quote).remaining, isEmpty);
    final latest = await readJournalRevisions(joint.journalRows.map((r) => r.key).toSet());
    expect(joint.journalRows.where((r) => latest[r.key] != r.revision), hasLength(1));
  });

  testWidgets('manual journal reopens without billing previously priced rows',
      (t) async {
    await t.runAsync(() async {
      await _clean();
      final dao = WeldJournalDao();
      for (final drawing in ['A', 'B']) {
        await dao.insert(_weld('private-row-$drawing', project: '', package: '')
            .copyWith(weldNo: 'W1', isoDrawing: 'ISO-$drawing',
              date: drawing == 'A' ? '' : '2026-12-16'));
      }
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    Future<void> start() async {
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-journal');
    }
    await start();
    await pressQuote(t, 'import-only-open');
    expect(find.text('1×'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    final joints = await _savedJoints(t);
    expect(joints.single.count, 1);
    expect(jsonEncode(joints.single.toJson()), isNot(contains('private-row-')));
    await t.pumpWidget(const SizedBox.shrink());
    await _openEditor(t, _quote(QuoteSite.shop).copyWith(joints: joints));
    await start();
    expect(find.text('2×'), findsNothing);
    expect(find.textContaining('ISO-B'), findsWidgets);
    await pressQuote(t, 'import-confirm');
    final all = await _savedJoints(t);
    expect(all.fold<int>(0, (n, j) => n + j.count), 2);
    // Two independent 114.3 × 6.02 BW joints. Each groove with its cap and
    // penetration contributes 14,088.64 mm³ at 7.85 g/cm³.
    final total = computeQuote(_quote(QuoteSite.shop).copyWith(joints: all));
    expect(total.weldCount, 2);
    expect(total.depositedKg, closeTo(0.221191645, 1e-8));
    await start();
    expect(qKey('import-confirm'), findsNothing);
    expect(qKey('import-journal-used'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  for (final skip in [true, false]) {
    testWidgets('quote reviewed numbers without a CUT, omit=$skip', (t) async {
      await t.runAsync(() async {
        await _clean();
        await IsoScanDao().insert(repeatedScan());
        await fixSheetMarks(second: skip ? null : 'FW-018');
      });
      await _openEditor(t, _quote(QuoteSite.shop));
      await pressQuote(t, 'import-joints');
      await pressQuote(t, 'import-source-scan');
      expect(qKey('import-reviewed-sheet'), findsOneWidget);
      await pressQuote(t, 'import-scan-sheet');
      expect(find.text('4×'), findsOneWidget);
      await pressQuote(t, 'import-back');
      await pressQuote(t, 'import-reviewed-sheet');
      expect(qKey('import-duplicate-number'), findsNothing);
      expect(find.text(skip ? '5×' : '6×'), findsOneWidget);
      expect(qKey('import-scan-material'), findsOneWidget);
      expect(find.textContaining('A312 TP316L'), findsOneWidget);
      expect(find.textContaining('Stal węglowa'), findsOneWidget);
      expect(find.textContaining('FW-018'), skip ? findsNothing : findsWidgets);
      await pressQuote(t, 'import-confirm');
      final joint = (await _savedJoints(t)).single;
      expect(
          (joint.count, joint.odMm, joint.wallMm), (skip ? 5 : 6, 114.3, 6.02));
      await t.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('a changed duplicate decision invalidates a reviewed preview',
      (t) async {
    await t.runAsync(() async {
      await seedQuoteScan();
      await fixSheetMarks();
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    await pressQuote(t, 'import-reviewed-sheet');
    expect(find.text('6×'), findsOneWidget);
    await t.runAsync(() => fixSheetMarks(second: null));
    await pressQuote(t, 'import-confirm');
    expect(find.textContaining('Skan lub spoiny zmieniły się'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await t.tap(find.text('Spróbuj ponownie'));
    await _settle(t);
    await t.pumpAndSettle();
    await pressQuote(t, 'import-reviewed-sheet');
    expect(find.text('5×'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    final joint = (await _savedJoints(t)).single;
    expect(joint.count, 5);
    expect(joint.scanOrigin!.marks, ['1', '2', 'FW1', '3', '4']);
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    await pressQuote(t, 'import-reviewed-sheet');
    expect(qKey('import-scan-used'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    for (final source in ['import-linked-cut', 'import-scan-sheet']) {
      await pressQuote(t, 'import-back');
      await pressQuote(t, source);
      expect(qKey('import-scan-conflict'), findsOneWidget);
      expect(qKey('import-confirm'), findsNothing);
    }
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('invalid edits leave the raw scan and project journal available',
      (t) async {
    await t.runAsync(() async {
      await seedQuoteScan();
      await (await AppDatabase.get())
          .update('iso_scans', {'weld_numbers': 'broken'});
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    expect(qKey('import-invalid-sheet'), findsOneWidget);
    expect(qKey('import-reviewed-sheet'), findsNothing);
    await pressQuote(t, 'import-scan-sheet');
    expect(find.text('4×'), findsOneWidget);
    await pressQuote(t, 'import-back');
    await pressQuote(t, 'import-linked-cut');
    expect(find.text('2×'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  test('partial quote reload keeps refs independent of labels and quantities',
      () async {
    await seedQuoteScan();
    await fixSheetMarks();
    final numbers = (await IsoScanDao().quoteSources()).single.numbers;
    final original = scanPricingRevision(numbers, reviewed: true);
    final plan = planQuoteImport([
      const ImportWeld(ref: 'F-1', odMm: 114.3, wallMm: 6.02),
      const ImportWeld(ref: 'F-2', odMm: 88.9, wallMm: 5.49),
    ], defaultPosition: WeldPosition.pa);
    final selected = plan.groups.singleWhere((g) => g.odMm == 88.9);
    final joint = quoteJointsFromImport(plan,
        selected: {selected.key},
        newId: () => 'a',
        scan: (sheet: numbers.sheet, revision: original)).single;
    final restored =
        QuoteJoint.fromJson(joint.copyWith(count: 5, label: 'Other').toJson());
    expect(restored.scanOrigin!.marks, ['F-2']);
    expect(restored.scanOrigin!.sheet, numbers.sheet);
    expect(restored.scanOrigin!.revision, original);
    expect(
        QuoteJoint.fromJson({
          'scanOrigin': {
            'marks': [null]
          }
        }).scanOrigin,
        isNull);
    expect(await readScanPricingRevisions({numbers.sheet}),
        contains((numbers.sheet, original)));
    await fixSheetMarks(second: null);
    expect(await readScanPricingRevisions({numbers.sheet}),
        isNot(contains((numbers.sheet, original))));
  });

  test(
      'ISO labels preserve printed Sch 40 on stainless and hide conflicting series',
      () {
    final scan = AiScanResult.fromEnvelope(repeatedScan().envelope!);
    expect(
        planQuoteImport(importWeldsFromScan(scan),
                stainless: true, defaultPosition: WeldPosition.pa)
            .groups
            .single
            .sizeLabel,
        'DN100 Sch 40');
    for (final s in ['40S', '', '80']) {
      final result = planQuoteImport([
        for (final schedule in ['40', s])
          ImportWeld(odMm: 114.3, wallMm: 6.02, sourceSchedule: schedule)
      ], defaultPosition: WeldPosition.pa);
      expect(result.groups.single.sizeLabel, 'DN100');
    }
    expect(pipeSizeLabel(114.3, 6.02, sourceSchedule: '80'), 'DN100');
    expect(pipeSizeLabel(114.3, 6.02, sourceSchedule: '40S'), 'DN100 Sch 40S');
  });

  testWidgets(
      'same-name projects require a choice and never combine pipe sizes',
      (t) async {
    await t.runAsync(seedQuoteScan);
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-journal');
    expect(qKey('import-confirm'), findsNothing);
    expect(qKey('journal-choice-cut'), findsOneWidget);
    expect(qKey('journal-choice-other'), findsOneWidget);
    await pressQuote(t, 'journal-choice-other');
    expect(find.textContaining('DN150 · Ø168,3 × 5,49'), findsOneWidget);
    expect(find.textContaining('DN80 · Ø88,9 × 5,49'), findsNothing);
    await pressQuote(t, 'journal-choice-cut');
    expect(find.textContaining('DN80 · Ø88,9 × 5,49'), findsOneWidget);
    expect(find.textContaining('DN150'), findsNothing);
    await pressQuote(t, 'import-confirm');
    final joint = (await _savedJoints(t)).single;
    expect((joint.count, joint.odMm, joint.wallMm), (2, 88.9, 5.49));
    expect(joint.scanOrigin!.marks, unorderedEquals(['W-018', 'FW-017']));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    await pressQuote(t, 'import-linked-cut');
    expect(qKey('import-scan-used'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await pressQuote(t, 'import-back');
    await pressQuote(t, 'import-scan-sheet');
    expect(qKey('import-scan-conflict'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('a linked journal cannot reprice through the standalone picker',
      (t) async {
    await _scanList(t);
    await pressQuote(t, 'import-linked-cut');
    await pressQuote(t, 'import-confirm');
    expect((await _savedJoints(t)).single.count, 2);
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-journal');
    await pressQuote(t, 'journal-choice-cut');
    expect(qKey('import-scan-used'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await pressQuote(t, 'journal-choice-other');
    expect(qKey('import-scan-used'), findsNothing);
    expect(qKey('import-confirm'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'recheck unfinished work and package membership before adding joints',
      (t) async {
    await t.runAsync(seedQuoteScan);
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-journal');
    await pressQuote(t, 'journal-choice-cut');
    await pressQuote(t, 'import-only-open');
    expect(find.text('2×'), findsOneWidget);
    await t.runAsync(() async {
      final dao = WeldJournalDao();
      final row = (await dao.getById('cut-W-018'))!;
      await dao.update(row.copyWith(date: '2026-12-16'));
    });
    await pressQuote(t, 'import-confirm');
    expect(find.textContaining('Dziennik zmienił się'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await t.tap(find.text('Spróbuj ponownie'));
    await _settle(t);
    await t.pumpAndSettle();
    expect(qKey('import-confirm'), findsNothing);
    await pressQuote(t, 'journal-choice-cut');
    expect(find.text('1×'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    final joint = (await _savedJoints(t)).single;
    expect(joint.scanOrigin!.marks, ['FW-017']);
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    await pressQuote(t, 'import-linked-cut');
    expect(qKey('import-scan-used'), findsOneWidget);
    expect(find.text('1×'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    final joints = await _savedJoints(t);
    expect(joints.expand((j) => j.scanOrigin!.marks),
        unorderedEquals(['W-018', 'FW-017']));
    expect(joints.fold<int>(0, (n, j) => n + j.count), 2);
    await t.pump(const Duration(seconds: 5));
  });

  test('a duplicated ISO mark is still ambiguous across test packages',
      () async {
    await seedQuoteScan();
    final dao = WeldJournalDao();
    final a = (await dao.getById('cut-FW-017'))!;
    final b = (await dao.getById('cut-W-018'))!;
    await dao.update(a.copyWith(testPackage: 'QA-01'));
    await dao.update(b.copyWith(testPackage: 'QA-02', weldNo: ' fw-017 '));
    final src =
        (await dao.pricingSources()).singleWhere((s) => s.projectId == 'cut');
    for (final pkg in ['QA-01', 'QA-02']) {
      final rows =
          journalPricingWelds(src, JournalImportFilter(testPackage: pkg));
      expect(rows.single.skip, ImportSkipReason.repeatedNumber);
    }
    expect(
        (await dao.pricingSources()).expand((p) => p.entries).map((w) => w.id),
        unorderedEquals(['cut-W-018', 'cut-FW-017', 'other-W-018']));
  });

  test('two readings of one weld number are not two billable welds', () {
    final scan = AiScanResult.fromEnvelope(repeatedScan().envelope!);
    final plan = planQuoteImport(importWeldsFromScan(scan),
        defaultPosition: WeldPosition.pa);
    expect(plan.weldCount, 4);
    expect(plan.skippedCount, 2);
  });

  test(
      'separate sizes keep their OD and wall, an unmarked run stays unresolved',
      () {
    for (final order in [
      [25, 50, 100],
      [100, 50, 25]
    ]) {
      final scan = AiScanResult(
          schemaVersion: 2,
          sizeNotation: 'DN',
          titleBlock: AiTitleBlock(schedule: 'Sch 40', material: 'A312 TP316L'),
          segments: [
            for (final n in order)
              AiSegment(
                  id: 'S$n',
                  dn: n,
                  dimensionMm: 500,
                  confidence: AiConfidence.high),
            AiSegment(id: 'X', dimensionMm: 300, confidence: AiConfidence.high)
          ]);
      final plan = planFromScan(scan);
      expect({
        for (final s in plan.segments)
          s.sourceId: (s.dn, s.diameterMm, s.wallThicknessMm)
      }, {
        'S25': (25, 33.4, 3.38),
        'S50': (50, 60.3, 3.91),
        'S100': (100, 114.3, 6.02),
        'X': (null, null, null)
      });
      expect(plan.gapsFor('X'), isNotEmpty);
    }
  });

  test('BR does not select the smallest and largest pipe from three diameters',
      () {
    final scan = AiScanResult(
        schemaVersion: 2,
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(schedule: 'Sch 40', material: 'A312 TP316L'),
        segments: [
          for (final n in [25, 50, 100])
            AiSegment(
                id: 'S$n',
                dn: n,
                dimensionMm: 500,
                confidence: AiConfidence.high)
        ],
        weldMarks: [
          AiWeld(
              id: 'F1',
              number: 'BR-21',
              jointType: 'BR',
              betweenIds: ['S25', 'S50', 'S100'],
              confidence: AiConfidence.high)
        ]);
    final plan = planQuoteImport(importWeldsFromScan(scan),
        defaultPosition: WeldPosition.pa);
    expect(plan.weldCount, 0);
    expect(plan.skipped.single.reason, ImportSkipReason.ambiguousBranch);
  });

  test('same OD with competing branch walls stays unresolved', () {
    final scan = AiScanResult(
        schemaVersion: 2,
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(schedule: 'Sch 40', material: 'A312 TP316L'),
        segments: [
          for (final n in [40, 80])
            AiSegment(
                id: 'S$n',
                dn: 50,
                schedule: 'Sch $n',
                dimensionMm: 500,
                confidence: AiConfidence.high)
        ],
        weldMarks: [
          AiWeld(
              id: 'F1',
              number: 'BR-21',
              jointType: 'BR',
              betweenIds: ['S40', 'S80'],
              confidence: AiConfidence.high)
        ]);
    expect(importWeldsFromScan(scan).single.skip,
        ImportSkipReason.ambiguousBranch);
  });

  test(
      'a journal is linked by owner, project ID and original scan, even after rename',
      () async {
    await seedQuoteScan();
    final dao = IsoScanDao();
    await dao.rename('sheet', 'New label');
    final source = (await dao.quoteSources()).single;
    expect(source.journals.single.entries.map((e) => e.weldNo),
        ['FW-017', 'W-018']);
    expect(source.journals.single.projectId, 'cut');
    await WeldJournalDao().softDelete('cut-FW-017');
    expect(
        (await dao.quoteSources()).single.journals.single.entries.single.weldNo,
        'W-018');
    final db = await AppDatabase.get();
    await db.update('iso_scans', {'envelope_json': '{}'},
        where: 'id=?', whereArgs: ['sheet']);
    expect((await dao.quoteSources()).single.journals, isEmpty);
  });

  testWidgets(
      'compare raw scan and saved corrections, select just the linked journal, reload quote',
      (t) async {
    await _scanList(t);
    expect(qKey('import-linked-other'), findsNothing);
    await pressQuote(t, 'import-scan-sheet');
    expect(qKey('import-duplicate-number'), findsOneWidget);
    expect(find.text('4×'), findsOneWidget);
    await pressQuote(t, 'import-back');
    await pressQuote(t, 'import-linked-cut');
    expect(qKey('import-duplicate-number'), findsNothing);
    expect(find.text('2×'), findsOneWidget);
    expect(find.textContaining('FW-017, W-018'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    final joint = (await _savedJoints(t)).single;
    expect((joint.label, joint.count, joint.odMm, joint.wallMm),
        ('R-12', 2, 88.9, 5.49));
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('a changed header alone forces a new preview before pricing BR',
      (t) async {
    await t.runAsync(() async {
      await seedQuoteScan();
      final db = await AppDatabase.get();
      await db.update(
          'weld_journal', {'joint_type': 'BR', 'header_od': '114.3'},
          where: 'project_id = ?', whereArgs: ['cut']);
    });
    await _openEditor(t, _quote(QuoteSite.shop));
    await pressQuote(t, 'import-joints');
    await pressQuote(t, 'import-source-scan');
    await pressQuote(t, 'import-linked-cut');
    await t.runAsync(() async {
      final db = await AppDatabase.get();
      await db.update('weld_journal', {'header_od': '168.3'},
          where: 'project_id = ?', whereArgs: ['cut']);
    });
    await pressQuote(t, 'import-confirm');
    expect(find.textContaining('Skan lub spoiny zmieniły się'), findsOneWidget);
    expect(qKey('import-confirm'), findsNothing);
    await t.tap(find.text('Spróbuj ponownie'));
    await _settle(t);
    await t.pumpAndSettle();
    await pressQuote(t, 'import-linked-cut');
    await pressQuote(t, 'import-confirm');
    final joint = (await _savedJoints(t)).single;
    expect((joint.count, joint.odMm, joint.wallMm, joint.headerOdMm),
        (2, 88.9, 5.49, 168.3));
    await t.pump(const Duration(seconds: 5));
  });

  for (final linked in [false, true]) {
    testWidgets(
        'do not add outdated ${linked ? 'journal' : 'scan'} data, retry with fresh preview',
        (t) async {
      await _scanList(t);
      await pressQuote(t, linked ? 'import-linked-cut' : 'import-scan-sheet');
      await t.runAsync(() async {
        if (linked) {
          await WeldJournalDao().softDelete('cut-W-018');
        } else {
          await IsoScanDao().rename('sheet', 'Changed');
        }
      });
      await pressQuote(t, 'import-confirm');
      expect(
          find.textContaining('Skan lub spoiny zmieniły się'), findsOneWidget);
      expect(qKey('import-confirm'), findsNothing);
      await t.tap(find.text('Spróbuj ponownie'));
      await _settle(t);
      await t.pumpAndSettle();
      await pressQuote(t, 'import-linked-cut');
      expect(find.text(linked ? '1×' : '2×'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
    });
  }

  for (final direct in [true, false]) {
    testWidgets('switching accounts closes private journal, direct=$direct',
        (t) async {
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
      if (direct) {
        await t.runAsync(seedQuoteScan);
        await _openEditor(t, _quote(QuoteSite.shop));
        await pressQuote(t, 'import-joints');
        await pressQuote(t, 'import-source-journal');
        await pressQuote(t, 'journal-choice-cut');
      } else {
        await _scanList(t);
        await pressQuote(t, 'import-linked-cut');
      }
      expect(find.textContaining('FW-017, W-018'), findsWidgets);
      await pressQuote(t, 'import-batch');
      expect(qKey('batch-all'), findsOneWidget);
      await t.runAsync(() async {
        await guest.signIn('fixture', 'fixture');
      });
      await _settle(t);
      await t.pumpAndSettle();
      expect(find.textContaining('FW-017'), findsNothing);
      expect(qKey('batch-all'), findsNothing);
      expect(qKey('import-confirm'), findsNothing);
    });
  }
}
