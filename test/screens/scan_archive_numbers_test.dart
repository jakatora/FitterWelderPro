import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import 'scan_weld_spool_test.dart' show tapAndWait;
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import 'scan_weld_numbers_test.dart' show duplicateSample;

Future<void> settleStorage(WidgetTester t) async {
  for (int n = 0; n < 6; n++) {
    await flushTestDatabase(t);
    await t.pump(const Duration(milliseconds: 80));
  }
  await t.pumpAndSettle();
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final edit = keyOf('scan-weld-numbers-FW-017');
  final apply = keyOf('scan-apply-numbers');
  final field = keyOf('scan-number-1');
  Future<void> start(WidgetTester t, IsoScanRecord row, {int count = 2}) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    t.view.physicalSize = const Size(1000, 2200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: duplicateSample(),
                scanRef: row.projectRef,
                suggestedName: 'ISO-archive-${row.id}'))));
    await settleStorage(t);
    await hit(t, find.text('Spoiny ($count)'));
  }

  testWidgets(
      'a confirmed correction returns with the same scan, reaches CSV, and preserves the original reference',
      (t) async {
    const row = IsoScanRecord(
        id: 'numbers', envelopeJson: '{"raw":"FW-017"}', createdAt: 27);
    await t.runAsync(() => IsoScanDao().insert(row));
    await start(t, row);
    await hit(t, edit);
    await t.enterText(field, 'W-018');
    await hit(t, apply);
    await settleStorage(t);
    await start(t, row);
    expect(find.textContaining('FW-017 / W-018'), findsOneWidget);
    await hit(t, edit);
    expect(t.widget<TextField>(field).controller!.text, 'W-018');
    await hit(t, apply);
    await settleStorage(t);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    expect(find.textContaining('W-018 (odczyt fw-017)'), findsOneWidget);
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p = (await ProjectDao().listAll())
          .singleWhere((e) => e.name == 'ISO-archive-numbers');
      final original = await IsoScanDao().forProject(p.id, row.projectRef);
      expect(original!.envelopeJson, row.envelopeJson);
      final welds = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .toList();
      expect(welds.map((w) => w.weldNo), unorderedEquals(['W-018', 'FW-017']));
      expect(buildWeldJournalCsv(welds.map(weldJournalRecordOf).toList()),
          contains('W-018'));
    });
    await settleStorage(t);
  });

  final retry = keyOf('scan-number-recover');
  Future<void> correct(WidgetTester t, String label) async {
    await hit(t, edit);
    await t.enterText(field, label);
    await hit(t, apply);
    await settleStorage(t);
  }

  testWidgets(
      'a skipped reading stays skipped until explicitly reset, cancel leaves the archive alone',
      (t) async {
    const row = IsoScanRecord(id: 'omit', envelopeJson: '{}', createdAt: 28);
    await t.runAsync(() => IsoScanDao().insert(row));
    await start(t, row);
    await hit(t, edit);
    await hit(t, keyOf('scan-omit-1'));
    await hit(t, apply);
    await settleStorage(t);
    await start(t, row, count: 1);
    expect(find.textContaining('pominięto'), findsOneWidget);
    await hit(t, edit);
    await hit(t, keyOf('scan-omit-1'));
    await t.enterText(field, 'CANCEL-1');
    await hit(t, find.text('Anuluj'));
    await start(t, row, count: 1);
    await hit(t, edit);
    await hit(t, keyOf('scan-reset-numbers'));
    await settleStorage(t);
    await start(t, row);
    expect(find.text('Spoiny do sprawdzenia · 2'), findsOneWidget);
    await t.runAsync(() async {
      expect((await IsoScanDao().readNumbers(row.projectRef)).choices, isEmpty);
    });
  });

  testWidgets(
      'stale editor reloads the winning numbers and cannot overwrite a replaced revision',
      (t) async {
    const row = IsoScanRecord(id: 'stale', envelopeJson: '{}', createdAt: 29);
    final dao = IsoScanDao();
    await t.runAsync(() => dao.insert(row));
    await start(t, row);
    await correct(t, 'C-123');
    await t.runAsync(() async {
      final v = await dao.readNumbers(row.projectRef);
      await dao.saveNumbers(v, {
        v.choices.keys.single: ['FW-017', 'D-456']
      });
    });
    await correct(t, 'E-789');
    expect(find.text('Wczytaj zapisane numery'), findsOneWidget);
    await hit(t, retry);
    await settleStorage(t);
    expect(find.textContaining('FW-017 / D-456'), findsOneWidget);
    await t.runAsync(() async {
      final v = await dao.readNumbers(row.projectRef);
      await (await AppDatabase.get()).update(
          'iso_scans', {'envelope_json': '{"rev":"B"}'},
          where: 'id = ?', whereArgs: [row.id]);
      await expectLater(
          dao.saveNumbers(v, {}), throwsA(isA<ScanNumbersChanged>()));
    });
    await correct(t, 'E-789');
    await hit(t, retry);
    await settleStorage(t);
    expect(find.textContaining('Brak tej wersji'), findsOneWidget);
    const rev =
        IsoScanRecord(id: 'stale', envelopeJson: '{"rev":"B"}', createdAt: 29);
    await start(t, rev);
    expect(find.textContaining('D-456'), findsNothing);
    expect(find.text('Przywróć numery ze skanu'), findsOneWidget);
    await hit(t, retry);
    await settleStorage(t);
    await start(t, rev);
    expect(find.text('Spoiny do sprawdzenia · 2'), findsOneWidget);
  });

  testWidgets(
      'a competing correction during preview rolls back cuts and journal together',
      (t) async {
    const row = IsoScanRecord(id: 'preview', envelopeJson: '{}', createdAt: 30);
    final dao = IsoScanDao();
    await t.runAsync(() => dao.insert(row));
    await start(t, row);
    await correct(t, 'P-19');
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await t.runAsync(() async {
      final v = await dao.readNumbers(row.projectRef);
      await dao.saveNumbers(v, {});
    });
    await tapAndWait(t, find.text('Zapisz'), retry);
    await t.runAsync(() async {
      expect(
          (await ProjectDao().listAll())
              .where((e) => e.scanRef == row.projectRef),
          isEmpty);
      expect(
          (await WeldJournalDao().listAll()).where((e) => e.weldNo == 'P-19'),
          isEmpty);
    });
    await hit(t, retry);
    await settleStorage(t);
    expect(find.textContaining('P-19'), findsNothing);
    expect(find.text('Spoiny do sprawdzenia · 2'), findsOneWidget);
  });

  testWidgets('failed write retains on-screen edit and allows retry',
      (t) async {
    const row = IsoScanRecord(id: 'retry', envelopeJson: '{}', createdAt: 31);
    await t.runAsync(() async {
      await IsoScanDao().insert(row);
      await (await AppDatabase.get()).execute(
          "CREATE TRIGGER fail_numbers BEFORE UPDATE OF weld_numbers ON iso_scans WHEN OLD.id='retry' BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    });
    await start(t, row);
    await correct(t, 'T-10');
    expect(find.textContaining('tylko na ekranie'), findsOneWidget);
    expect(find.textContaining('FW-017 / T-10'), findsOneWidget);
    await t.runAsync(() async {
      await (await AppDatabase.get()).execute('DROP TRIGGER fail_numbers');
      expect((await IsoScanDao().readNumbers(row.projectRef)).choices, isEmpty);
    });
    await hit(t, retry);
    await settleStorage(t);
    await start(t, row);
    expect(find.textContaining('FW-017 / T-10'), findsOneWidget);
  });

  testWidgets(
      'a restored correction disappears on login and is not readable under a new profile',
      (t) async {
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
    const row = IsoScanRecord(id: 'owner', envelopeJson: '{}', createdAt: 32);
    await t.runAsync(() => IsoScanDao().insert(row));
    await start(t, row);
    await correct(t, 'PRIVATE-99');
    await start(t, row);
    expect(find.text('PRIVATE-99'), findsOneWidget);
    await t.runAsync(() async {
      final v = await IsoScanDao().readNumbers(row.projectRef);
      await guest.signIn('fixture', 'fixture');
      await expectLater(IsoScanDao().readNumbers(row.projectRef),
          throwsA(isA<ScanNumbersChanged>()));
      await expectLater(
          IsoScanDao().saveNumbers(v, {}), throwsA(isA<ScanNumbersChanged>()));
    });
    await t.pumpAndSettle();
    expect(find.textContaining('PRIVATE-99'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
}
