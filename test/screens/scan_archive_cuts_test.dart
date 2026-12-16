import 'dart:convert';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import 'scan_weld_spool_test.dart' show tapAndWait, jointSample;
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';

AiScanResult reviewFixture() => AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        lineNumber: 'DN100-CWS-1234',
        material: 'A312 TP304L',
        schedule: '10S',
        pipeClass: 'CL150',
      ),
      segments: [
        AiSegment(
          id: 's1',
          dimensionMm: 1500,
          rawDimension: '1500',
          fromId: 'c1',
          toId: 'c2',
          confidence: AiConfidence.high,
        ),
      ],
      components: [
        AiComponent(id: 'c1', type: 'elbow90', confidence: AiConfidence.high),
        AiComponent(id: 'c2', type: 'flange', confidence: AiConfidence.high),
      ],
    );

Future<void> openDraft(WidgetTester t, IsoScanRecord row,
    {AiScanResult? scan}) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pumpAndSettle();
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: ScanReviewScreen(
              scan: scan ?? reviewFixture(),
              scanRef: row.projectRef,
              suggestedName: row.id))));
  await settleStorage(t);
}

Future<void> editCuts(WidgetTester t) async {
  await hit(t, keyOf('scan-iso-s1'));
  await t.enterText(keyOf('scan-dimension-value'), '60"');
  await t.pumpAndSettle();
  await hit(t, keyOf('scan-save-dimension'));
  await settleStorage(t);
  await hit(t, keyOf('scan-end-s1-end'));
  await hit(t, find.text('Kolano 90°').last);
  await settleStorage(t);
  await hit(t, keyOf('scan-end-s1-start'));
  await hit(t, find.text('Wpisz take-out od osi do końca'));
  await t.enterText(find.byType(TextField).last, '155');
  await hit(t, find.text('Zapisz'));
  await settleStorage(t);
  await t.enterText(
      find.widgetWithText(TextField, 'Gap (mm na spoinę)'), '2,5');
  await settleStorage(t);
}

Future<void> changeRunSize(WidgetTester t, int dn) async {
  await hit(t, keyOf('scan-size-s1'));
  final tile = find.widgetWithText(ListTile, 'DN$dn');
  await t.scrollUntilVisible(tile, 120,
      scrollable: find
          .descendant(
              of: find.byType(BottomSheet), matching: find.byType(Scrollable))
          .last);
  await hit(t, tile);
  await settleStorage(t);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
      'the gap keyboard stays dismissed after confirming 60 inches or choosing an end',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2200);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'A-27-key', envelopeJson: '{"raw":"unaltered"}', createdAt: 27);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    final gap = find.widgetWithText(TextField, 'Gap (mm na spoinę)');
    await t.enterText(gap, '2.5');
    await settleStorage(t);
    await hit(t, keyOf('scan-iso-s1'));
    t.view.viewInsets = const FakeViewPadding(bottom: 250);
    await t.enterText(keyOf('scan-dimension-value'), '60');
    await t.pumpAndSettle();
    await hit(t, keyOf('scan-inch-key'));
    expect(find.text('ISO 1524 mm'), findsOneWidget);
    t.view.resetViewInsets();
    await hit(t, keyOf('scan-save-dimension'));
    await settleStorage(t);
    expect(t.testTextInput.isVisible, isFalse);
    await t.showKeyboard(gap);
    await hit(t, keyOf('scan-end-s1-end'));
    await hit(t, find.text('Kolano 90°').last);
    await settleStorage(t);
    expect(t.testTextInput.isVisible, isFalse);
    await openDraft(t, row);
    expect(find.text('CUT 1215.0 mm'), findsOneWidget);
  });
  testWidgets(
      'project title and identification survive restarting the cut review and reset together',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 2600);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'A-27-identity',
        envelopeJson: '{"raw":"unaltered"}',
        createdAt: 27);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    const labels = {
      'Nazwa / nr linii': 'A-27-Hala3',
      'Nr ISO (rysunku)': 'L-228',
      'Rewizja': 'B',
      'Klasa rurociągu': ''
    };
    await hit(t, find.text('Identyfikacja z rysunku'));
    for (final e in labels.entries) {
      await t.enterText(find.widgetWithText(TextField, e.key), e.value);
      await settleStorage(t);
    }
    await openDraft(t, row);
    await hit(t, find.text('Identyfikacja z rysunku'));
    for (final e in labels.entries) {
      expect(
          t
              .widget<TextField>(find.widgetWithText(TextField, e.key))
              .controller!
              .text,
          e.value);
    }
    await hit(t, keyOf('scan-reset-cuts'));
    await tapAndWait(
        t, keyOf('scan-reset-cuts-confirm'), find.text('ODNIESIENIE?'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(find.text('A-27-identity'), findsOneWidget);
    expect(find.text('A-27-Hala3'), findsNothing);
    expect(find.textContaining('CL150'), findsOneWidget);
    await t.runAsync(() async {
      expect((await IsoScanDao().readCuts(row.projectRef)).inputs, isNull);
    });
  });
  testWidgets(
      'confirmed inches, both ends, gap and a manual deduction survive leaving review',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 2400);
    addTearDown(t.view.reset);
    const row = IsoScanRecord(
        id: 'A-27', envelopeJson: '{"raw":"unaltered"}', createdAt: 27);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    expect(find.text('CUT 1212.0 mm'), findsOneWidget);
    await openDraft(t, row);
    expect(find.text('CUT 1212.0 mm'), findsOneWidget);
    expect(find.text('z tabeli wg DN i szeregu'), findsOneWidget);
    expect(find.text('z tabeli wg DN'), findsOneWidget);
    await hit(t, keyOf('scan-iso-s1'));
    expect(find.text('60"'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tapAndWait(t, find.text('Zapisz projekt'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      expect(project.gapMm, 2.5);
      final seg = (await SegmentDao().listForProject(project.id)).single;
      expect(seg.isoMm, 60 * 25.4);
      expect(seg.startValueMm, 155);
      expect(seg.endValueMm, 152);
      expect(seg.cutMm, 60 * 25.4 - 155 - 152 - 2 * 2.5);
      final archive = IsoScanDao();
      await archive.saveCuts(await archive.readCuts(row.projectRef), null);
      final stored = await SegmentDao().listForProject(project.id);
      for (final english in [false, true]) {
        final csv = buildCutListCsv(
          projectName: row.id,
          materialGroup: project.materialGroup,
          stockLengthMm: project.stockLengthMm,
          sawKerfMm: project.sawKerfMm,
          segments: stored,
          english: english,
          identity: project.identity,
          joinGapMm: project.gapMm,
        );
        final cells = csv.trim().split('\n').last.split(';');
        expect(double.parse(cells[4]), 114.3);
        expect(double.parse(cells[5]), 3.05);
        expect(double.parse(cells[8]), 1212);
        expect(cells[11], '"60"""');
      }
      expect(
          (await IsoScanDao().forProject(project.id, row.projectRef))!
              .envelopeJson,
          row.envelopeJson);
    });
    await settleStorage(t);
  });

  void screen(WidgetTester t) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 2400);
    addTearDown(t.view.reset);
  }

  testWidgets('a different DN requires a new decision on the measured elbow',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'dn-check', envelopeJson: '{}', createdAt: 34);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    await changeRunSize(t, 80);
    expect(find.textContaining('DN80 · OD 88.9 × 3.05'), findsOneWidget);
    expect(find.text('NIE CIĄĆ'), findsOneWidget);
    expect(find.textContaining('1250.0 mm'), findsNothing);
    await openDraft(t, row);
    expect(find.text('NIE CIĄĆ'), findsOneWidget);
    expect(find.text('CUT — brak'), findsOneWidget);
    await hit(t, keyOf('scan-recheck-s1-start'));
    expect(find.textContaining('DN100 na DN80'), findsOneWidget);
    await hit(t, find.text('Anuluj'));
    expect(find.text('NIE CIĄĆ'), findsOneWidget);
    await hit(t, keyOf('scan-recheck-s1-start'));
    await t.enterText(find.byType(TextField).last, '115');
    await hit(t, find.text('Zapisz'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(find.text('CUT 1290.0 mm'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz projekt'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      final seg = (await SegmentDao().listForProject(p.id)).single;
      expect(seg.diameterMm, 88.9);
      expect(seg.cutMm, 60 * 25.4 - 115 - 114 - 2 * 2.5);
      final csv = buildCutListCsv(
        projectName: row.id,
        materialGroup: p.materialGroup,
        stockLengthMm: p.stockLengthMm,
        sawKerfMm: p.sawKerfMm,
        segments: [seg],
        identity: p.identity,
        joinGapMm: p.gapMm,
      );
      final cells = csv.trim().split('\n').last.split(';');
      expect(double.parse(cells[4]), 88.9);
      expect(double.parse(cells[5]), 3.05);
      expect(double.parse(cells[8]), 1290);
    });
    await settleStorage(t);
  });
  testWidgets(
      'wall check rejects a closed bore, keeps the measurement on cancel and resets a local DN',
      (t) async {
    screen(t);
    const row = IsoScanRecord(id: 'wall', envelopeJson: '{}', createdAt: 35);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    await hit(t, keyOf('scan-size-s1'));
    await hit(t, keyOf('scan-set-wall'));
    await t.enterText(find.byType(TextField).last, '57,15');
    await t.pumpAndSettle();
    expect(find.textContaining('Ścianka musi być'), findsOneWidget);
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Zapisz'))
            .onPressed,
        isNull);
    await t.enterText(find.byType(TextField).last, '4');
    await hit(t, find.text('Zapisz'));
    await settleStorage(t);
    await openDraft(t, row);
    await hit(t, keyOf('scan-recheck-s1-start'));
    expect(find.textContaining('3.05 na 4 mm'), findsOneWidget);
    await hit(t, find.text('Zapisz'));
    await settleStorage(t);
    expect(find.text('CUT 1212.0 mm'), findsOneWidget);
    await changeRunSize(t, 80);
    expect(find.textContaining('DN80 · OD 88.9 × 3.05'), findsOneWidget);
    await hit(t, keyOf('scan-size-s1'));
    await hit(t, keyOf('scan-restore-dn'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(find.textContaining('DN100 · OD 114.3 × 3.05'), findsOneWidget);
    expect(keyOf('scan-recheck-s1-start'), findsOneWidget);
    await hit(t, keyOf('scan-recheck-s1-start'));
    await hit(t, keyOf('scan-remove-measurement'));
    await settleStorage(t);
    expect(find.text('CUT 1215.0 mm'), findsOneWidget);
  });
  testWidgets(
      'v1 stored corrections with no measured size require checking only the old manual values',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'legacy-cuts', envelopeJson: '{}', createdAt: 36);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    await t.runAsync(() async {
      final dao = IsoScanDao();
      final draft = await dao.readCuts(row.projectRef);
      final old = jsonDecode(draft.inputs!) as Map<String, dynamic>;
      old.remove('measuredSizes');
      old['version'] = 1;
      await dao.saveCuts(draft, jsonEncode(old));
    });
    await openDraft(t, row);
    expect(find.text('NIE CIĄĆ'), findsOneWidget);
    expect(keyOf('scan-recheck-s1-end'), findsNothing);
    await hit(t, keyOf('scan-recheck-s1-start'));
    expect(find.text('155'), findsOneWidget);
    await hit(t, find.text('Zapisz'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(find.text('CUT 1212.0 mm'), findsOneWidget);
  });
  testWidgets(
      'resume the merged A+B+C header and its weld spool then export the journal',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'header-spools', envelopeJson: '{}', createdAt: 37);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: jointSample());
    Future<void> choose(String key) async {
      await hit(t, keyOf(key));
      await hit(t, keyOf('scan-spool-choice-s2'));
      await hit(t, keyOf('scan-apply-spool'));
      await settleStorage(t);
    }

    await choose('scan-spool-A+B+C');
    await hit(t, find.text('Spoiny (2)'));
    await choose('scan-weld-spool-FW-017');
    await openDraft(t, row, scan: jointSample());
    expect(find.text('CUT 1446.0 mm'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    expect(find.textContaining('spool SP-02'), findsNWidgets(2));
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    expect(find.textContaining('FW-017 · SP-02'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      final part = (await SegmentDao().listForProject(project.id)).single;
      expect(part.cutMm, 800 + 500 + 450 - 2 * 152);
      expect(part.label, 'SP-02/1');
      final rows = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == project.id)
          .map(weldJournalRecordOf)
          .toList();
      expect(rows.map((e) => e.spool), ['SP-02', 'SP-02']);
      final csv = buildWeldJournalCsv(rows);
      expect('SP-02'.allMatches(csv).length, 2);
      expect(csv, contains('FW-017'));
      expect(csv, contains('W-018'));
    });
    await settleStorage(t);
  });
  testWidgets('a reference decision survives reopen until confirmed reset',
      (t) async {
    screen(t);
    const row = IsoScanRecord(id: 'reset', envelopeJson: '{}', createdAt: 28);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await hit(t, find.text('ODNIESIENIE?'));
    await hit(t, find.text('oś-czoło'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(find.text('oś-czoło'), findsOneWidget);
    await hit(t, keyOf('scan-reset-cuts'));
    await hit(t, find.text('Anuluj'));
    expect(find.text('oś-czoło'), findsOneWidget);
    await hit(t, keyOf('scan-reset-cuts'));
    await tapAndWait(
        t, keyOf('scan-reset-cuts-confirm'), find.text('ODNIESIENIE?'));
    await settleStorage(t);
    expect(find.text('ODNIESIENIE?'), findsOneWidget);
    await t.runAsync(() async {
      expect((await IsoScanDao().readCuts(row.projectRef)).inputs, isNull);
    });
  });
  testWidgets(
      'typing keeps focus and reopening an empty gap never suggests a zero-gap CUT',
      (t) async {
    screen(t);
    const row = IsoScanRecord(id: 'quick', envelopeJson: '{}', createdAt: 33);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    final gap = find.widgetWithText(TextField, 'Gap (mm na spoinę)');
    await t.enterText(gap, '2');
    await t.pump();
    expect(t.testTextInput.isVisible, isTrue);
    await t.enterText(gap, '2,');
    await t.enterText(gap, '2,5');
    await t.pumpWidget(const SizedBox.shrink());
    await settleStorage(t);
    await openDraft(t, row);
    expect(t.widget<TextField>(gap).controller!.text, '2,5');
    await editCuts(t);
    await t.enterText(gap, '');
    await settleStorage(t);
    await openDraft(t, row);
    expect(t.widget<TextField>(gap).controller!.text, isEmpty);
    expect(find.textContaining('CUT 1217.0 mm'), findsNothing);
    expect(find.textContaining('Suma CUT:'), findsNothing);
    expect(find.text('Gotowe do zapisu'), findsNothing);
    await hit(t, find.text('Spoole'));
    expect(find.textContaining('1217.0 mm'), findsNothing);
    await hit(t, keyOf('scan-return-to-gap'));
    await t.enterText(gap, '0');
    await settleStorage(t);
    expect(find.text('CUT 1217.0 mm'), findsOneWidget);
  });
  testWidgets('retry saves the last local value after a failed write',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'retry-cuts', envelopeJson: '{}', createdAt: 29);
    await t.runAsync(() async {
      await IsoScanDao().insert(row);
      await (await AppDatabase.get()).execute(
          "CREATE TRIGGER fail_cuts BEFORE UPDATE OF cut_review ON iso_scans WHEN OLD.id='retry-cuts' BEGIN SELECT RAISE(ABORT,'fixture'); END");
    });
    await openDraft(t, row);
    final gap = find.widgetWithText(TextField, 'Gap (mm na spoinę)');
    await t.enterText(gap, '3');
    await settleStorage(t);
    expect(find.textContaining('tylko na ekranie'), findsOneWidget);
    await t.runAsync(() async {
      await (await AppDatabase.get()).execute('DROP TRIGGER fail_cuts');
      expect((await IsoScanDao().readCuts(row.projectRef)).inputs, isNull);
    });
    await hit(t, keyOf('scan-retry-cuts'));
    await settleStorage(t);
    await openDraft(t, row);
    expect(t.widget<TextField>(gap).controller!.text, '3');
  });
  testWidgets(
      'a conflicting change blocks both autosave and the project transaction',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'conflict-cuts', envelopeJson: '{}', createdAt: 30);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    await t.runAsync(() async {
      final dao = IsoScanDao();
      final old = await dao.readCuts(row.projectRef);
      await dao.saveCuts(old, null);
      await expectLater(
          dao.saveCuts(old, old.inputs), throwsA(isA<ScanCutsChanged>()));
    });
    await tapAndWait(t, find.text('Zapisz projekt'),
        find.textContaining('Zmieniono ten skan'));
    expect(find.text('CUT 1212.0 mm'), findsNothing);
    await t.runAsync(() async {
      expect(
          (await ProjectDao().listAll())
              .where((p) => p.scanRef == row.projectRef),
          isEmpty);
    });
  });
  testWidgets(
      'malformed corrections offer explicit reset without presenting a CUT',
      (t) async {
    screen(t);
    const row =
        IsoScanRecord(id: 'bad-cuts', envelopeJson: '{}', createdAt: 31);
    await t.runAsync(() async {
      await IsoScanDao().insert(row);
      await (await AppDatabase.get()).update(
          'iso_scans', {'cut_review': 'invalid'},
          where: 'id = ?', whereArgs: [row.id]);
    });
    await openDraft(t, row);
    expect(find.textContaining('Nie można odtworzyć'), findsOneWidget);
    expect(find.text('Zapisz projekt'), findsNothing);
    await hit(t, keyOf('scan-reset-cuts'));
    await tapAndWait(
        t, keyOf('scan-reset-cuts-confirm'), find.text('ODNIESIENIE?'));
    await settleStorage(t);
    expect(find.text('ODNIESIENIE?'), findsOneWidget);
  });

  for (final modal in [false, true]) {
    testWidgets(
        'a new profile cannot apply or view restored cuts (measurement dialog: $modal)',
        (t) async {
      screen(t);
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
      expect(guest.account, isNull);
      final row = IsoScanRecord(
          id: 'owner-cuts-$modal',
          envelopeJson: '{}',
          createdAt: modal ? 38 : 32);
      await t.runAsync(() => IsoScanDao().insert(row));
      await openDraft(t, row);
      await editCuts(t);
      await openDraft(t, row);
      expect(find.text('CUT 1212.0 mm'), findsOneWidget);
      if (modal) {
        await changeRunSize(t, 80);
        await hit(t, keyOf('scan-recheck-s1-start'));
        expect(find.textContaining('DN100 na DN80'), findsOneWidget);
      }
      await t.runAsync(() async {
        final v = await IsoScanDao().readCuts(row.projectRef);
        await guest.signIn('fixture', 'fixture');
        await expectLater(IsoScanDao().readCuts(row.projectRef),
            throwsA(isA<ScanCutsChanged>()));
        await expectLater(
            IsoScanDao().saveCuts(v, null), throwsA(isA<ScanCutsChanged>()));
      });
      await t.pumpAndSettle();
      expect(find.textContaining('CUT 1212.0 mm'), findsNothing);
      expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
      expect(find.textContaining('DN100 na DN80'), findsNothing);
      expect(find.byType(TextField), findsNothing);
    });
  }
}
