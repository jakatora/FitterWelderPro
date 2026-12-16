import 'dart:convert';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;

Future<IsoScanRecord> storeRevision(String id, String? revision,
    {bool corrupt = false, String? sheet}) async {
  final original = IsoScanRecord(
      id: id,
      name: 'CW-42',
      createdAt: 1797405960000,
      envelopeJson: jsonEncode({
        'result': {
          'sizeNotation': 'DN',
          'titleBlock': {
            'drawingNumber': 'ISO-04',
            'sheet': '1/2',
            'revision': 'A',
            'lineNumber': 'CW-42'
          },
          'segments': [
            {'id': 's1', 'dn': 100, 'dimensionMm': 1200, 'confidence': 'high'}
          ],
          'components': []
        }
      }));
  final dao = IsoScanDao();
  await dao.insert(original);
  if (revision != null) {
    final scan = AiScanResult.fromEnvelope(original.envelope!);
    final draft = ScanCutEdits(
        scan: scan,
        diameter: '114.3',
        wall: '3.6',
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
        identification: {
          if (sheet != null) 'sheet': sheet,
          'revision': revision,
          'iso': 'ISO-14',
          'line': 'CW-42',
          'client': 'HIDDEN'
        });
    await dao.saveCuts(
        await dao.readCuts(original.projectRef), draft.encode(scan));
  }
  if (corrupt) {
    await (await AppDatabase.get()).update('iso_scans', {'cut_review': 'bad'},
        where: 'id=?', whereArgs: [id]);
  }
  return original;
}

Future<void> showArchive(WidgetTester t) async {
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: IsoScannerScreen())));
  await settleStorage(t);
  await t.tap(find.byTooltip('Zapisane skany'));
  await settleStorage(t);
}

void main() {
  useTestDatabase();
  testWidgets(
      'a fitter changes revision during review and returns to a current scanner header',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 2600);
    addTearDown(t.view.reset);
    await t.runAsync(() => storeRevision('live-correction', null));
    await showArchive(t);
    await t.tap(find.byKey(const ValueKey('live-correction')));
    await settleStorage(t);
    await t.tap(find.byKey(const ValueKey('scan-open-review')));
    await settleStorage(t);
    await t.tap(find.text('Identyfikacja z rysunku'));
    await settleStorage(t);
    await t.enterText(find.widgetWithText(TextField, 'Rewizja'), 'C');
    await settleStorage(t);
    await t.enterText(find.byKey(const Key('iso-edit-sheet')), '2/2');
    await settleStorage(t);
    await t.pageBack();
    await settleStorage(t);
    expect(find.text('Rewizja: C', findRichText: true), findsOneWidget);
    expect(find.text('Arkusz: 2/2', findRichText: true), findsOneWidget);
    expect(find.text('Arkusz: 1/2', findRichText: true), findsNothing);
    await t.tap(find.byTooltip('Zapisane skany'));
    await settleStorage(t);
    final input = find.byType(TextField);
    await t.enterText(input, 'arkusz 1/2');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('live-correction')), findsNothing);
    await t.enterText(input, 'sheet 2 / 04');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('live-correction')), findsNothing);
    await t.enterText(input, 'arkusz 2 / 2');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('live-correction')), findsOneWidget);
    expect(find.text('Rewizja: A', findRichText: true), findsNothing);
    await t.runAsync(() => IsoScanDao().deleteById('live-correction'));
  });
  testWidgets(
      'a concurrent review change prevents linking a photo to a different revision',
      (t) async {
    await t.runAsync(() async {
      final row = await storeRevision('changed-rev', 'B');
      final dao = IsoScanDao();
      final draft = await dao.readCuts(row.projectRef);
      await dao.saveCuts(draft, null);
      expect(await dao.restorePhoto(row, 'unused.jpg', review: draft), isFalse);
      expect(
          (await dao.listRecent()).singleWhere((r) => r.id == row.id).imagePath,
          isNull);
      await dao.deleteById(row.id);
    });
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
      'a corrected ISO number and revision select only the right sheet and reopen without changing the original',
      (t) async {
    t.view.physicalSize = const Size(440, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final original = await t.runAsync(() async {
      await storeRevision('a-original', null);
      return storeRevision('b-edited', 'B');
    });
    await showArchive(t);
    await t.enterText(find.byType(TextField), 'CW42 ISO14 rew B arkusz 1');
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.textContaining('Rew. B'), findsOneWidget);
    expect(find.textContaining('HIDDEN'), findsNothing);
    await t.tap(find.byKey(const ValueKey('b-edited')));
    await settleStorage(t);
    expect(find.text('Rewizja: B', findRichText: true), findsOneWidget);
    expect(find.text('Rysunek: ISO-14', findRichText: true), findsOneWidget);
    expect(find.text('Rewizja: A', findRichText: true), findsNothing);
    final rows = await t.runAsync(() => IsoScanDao().listRecent());
    expect(rows!.singleWhere((r) => r.id == original!.id).envelopeJson,
        original!.envelopeJson);
  });
  testWidgets(
      'clearing a mistaken revision prevents a false match and malformed drafts do not remove other sheets',
      (t) async {
    await t.runAsync(() async {
      await storeRevision('clear', '');
      await storeRevision('broken', 'B', corrupt: true);
    });
    await showArchive(t);
    expect(find.byKey(const ValueKey('clear')), findsOneWidget);
    expect(find.byKey(const ValueKey('broken')), findsOneWidget);
    expect(find.text('Po korekcie • brak rewizji'), findsOneWidget);
    expect(find.textContaining('błąd odczytu poprawek'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'sheet 1/2');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('broken')), findsNothing);
    expect(find.byKey(const ValueKey('clear')), findsOneWidget);
    await t.enterText(find.byType(TextField), 'rew A');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('broken')), findsNothing);
    await t.enterText(find.byType(TextField), 'ISO-14 rew A');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('clear')), findsNothing);
    await t.enterText(find.byType(TextField), 'ISO14');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('clear')), findsOneWidget);
    expect(find.byKey(const ValueKey('broken')), findsNothing);
  });
}
