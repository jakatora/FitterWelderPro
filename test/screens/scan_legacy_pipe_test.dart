import 'dart:convert';
import 'package:cut_list_app/services/account_service.dart';
import '../support/test_account.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_cuts_test.dart' show openDraft;
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult oldSheet() => AiScanResult(
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(lineNumber: 'CW-212'),
        billOfMaterials: [
          AiBomItem(
              item: '1',
              description: 'PIPE SUPPORT',
              size: 'DN50',
              material: 'A106',
              schedule: '80'),
          AiBomItem(
              item: '2',
              description: 'PIPE',
              size: 'DN100',
              material: 'A312 TP316L',
              schedule: '40')
        ],
        components: [
          for (final id in ['e1', 'e2'])
            AiComponent(id: id, type: 'elbow90', confidence: AiConfidence.high)
        ],
        segments: [
          AiSegment(
              id: 's',
              dimensionMm: 1200,
              dn: 100,
              fromId: 'e1',
              toId: 'e2',
              confidence: AiConfidence.high)
        ]);

Future<IsoScanRecord> oldRow(String id,
    {String dia = '60.3',
    String wall = '5.54',
    String material = 'CS',
    int version = 2}) async {
  final row = IsoScanRecord(id: id, createdAt: 1700, envelopeJson: '{}');
  final dao = IsoScanDao();
  await dao.insert(row);
  final scan = oldSheet();
  final draft = ScanCutEdits(
      scan: scan,
      diameter: dia,
      wall: wall,
      gap: '1.5',
      material: material,
      dn: {},
      thickness: {},
      takeouts: {},
      measuredSizes: {},
      spools: {},
      weldSpools: {},
      weldSizes: {},
      headers: {},
      stops: {},
      identification: {'revision': 'D'});
  final json = jsonDecode(draft.encode(scan)) as Map<String, dynamic>;
  json.remove('pipeBasis');
  json['version'] = version;
  if (version == 1) json.remove('measuredSizes');
  await dao.saveCuts(await dao.readCuts(row.projectRef), jsonEncode(json));
  return row;
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  void screen(WidgetTester t) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2200);
    addTearDown(t.view.reset);
  }

  testWidgets('a stale confirmation cannot overwrite a newer archive decision',
      (t) async {
    screen(t);
    final row = (await t.runAsync(() => oldRow('legacy-stale')))!;
    await openDraft(t, row, scan: oldSheet());
    await t.runAsync(() async {
      final dao = IsoScanDao();
      await dao.saveCuts(await dao.readCuts(row.projectRef), null);
    });
    await hit(t, keyOf('scan-confirm-pipe'));
    await settleStorage(t);
    expect(find.textContaining('Zmieniono ten skan'), findsOneWidget);
    expect(find.text('Zapisz projekt'), findsNothing);
    final fresh =
        (await t.runAsync(() => IsoScanDao().readCuts(row.projectRef)))!;
    expect(fresh.inputs, isNull);
  });
  testWidgets('sign out while checking the old pipe closes the fields',
      (t) async {
    screen(t);
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    final row = (await t.runAsync(() => oldRow('legacy-signout')))!;
    await openDraft(t, row, scan: oldSheet());
    final oldButton = t.widget<FilledButton>(keyOf('scan-confirm-pipe'));
    await t.runAsync(() => AccountService.instance.signOut());
    oldButton.onPressed!();
    await settleStorage(t);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
    expect(find.textContaining('CUT '), findsNothing);
  });
  for (final version in [1, 2]) {
    testWidgets(
        'a v$version draft with an old support size needs an explicit check before showing any cuts',
        (t) async {
      screen(t);
      final row = (await t
          .runAsync(() => oldRow('legacy-$version', version: version)))!;
      Future<String?> stored() async =>
          (await IsoScanDao().readCuts(row.projectRef)).inputs;
      final initial = await t.runAsync(stored);
      await openDraft(t, row, scan: oldSheet());
      expect(find.textContaining('CUT 1045'), findsNothing);
      expect(find.text('Zapisz projekt'), findsNothing);
      expect(keyOf('scan-confirm-pipe'), findsOneWidget);
      expect(find.textContaining('114.3'), findsWidgets);
      await t.enterText(keyOf('scan-old-wall'), '30,15');
      await t.pumpAndSettle();
      expect(
          t.widget<FilledButton>(keyOf('scan-confirm-pipe')).onPressed, isNull);
      expect(find.textContaining('połowa średnicy'), findsOneWidget);
      await t.enterText(keyOf('scan-old-od'), '114,3');
      await settleStorage(t);
      expect(await t.runAsync(stored), initial);
      await openDraft(t, row, scan: oldSheet());
      expect(
          t.widget<TextField>(keyOf('scan-old-od')).controller!.text, '60.3');
      await t.enterText(keyOf('scan-old-od'), '114,3');
      await t.enterText(keyOf('scan-old-wall'), '6,02');
      await hit(t, find.textContaining('SS —'));
      await hit(t, keyOf('scan-confirm-pipe'));
      await settleStorage(t);
      await openDraft(t, row, scan: oldSheet());
      expect(keyOf('scan-confirm-pipe'), findsNothing);
      expect(find.text('CUT 893.0 mm'), findsOneWidget);
      final next = jsonDecode((await t.runAsync<String?>(stored))!);
      expect(next['pipe'], ['114,3', '6,02', '1.5', 'SS']);
      expect(next['identification']['revision'], 'D');
    });
  }
  testWidgets(
      'unchanged legacy values reopen directly and measured wall can be retained once',
      (t) async {
    screen(t);
    for (final wall in ['6.02', '4.2']) {
      final row = (await t.runAsync(() =>
          oldRow('test-$wall', dia: '114.3', wall: wall, material: 'SS')))!;
      await openDraft(t, row, scan: oldSheet());
      if (wall == '4.2') {
        await hit(t, keyOf('scan-confirm-pipe'));
        await settleStorage(t);
        await openDraft(t, row, scan: oldSheet());
      }
      expect(keyOf('scan-confirm-pipe'), findsNothing);
      expect(find.text(wall), findsWidgets);
    }
  });
}
