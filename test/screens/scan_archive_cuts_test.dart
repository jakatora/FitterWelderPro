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
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import 'scan_weld_spool_test.dart' show tapAndWait;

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

Future<void> openDraft(WidgetTester t, IsoScanRecord row) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pumpAndSettle();
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: ScanReviewScreen(
              scan: reviewFixture(),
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

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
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

  testWidgets('a new profile cannot apply or view restored cuts', (t) async {
    screen(t);
    final old = AccountService.instance;
    final client = MockClient((_) async =>
        http.Response('{"account":{"id":"qa-other"},"token":"fixture"}', 200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    await t.runAsync(guest.load);
    const row =
        IsoScanRecord(id: 'owner-cuts', envelopeJson: '{}', createdAt: 32);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row);
    await editCuts(t);
    await openDraft(t, row);
    expect(find.text('CUT 1212.0 mm'), findsOneWidget);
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
  });
}
