import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/services/material_list_builder.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_cuts_test.dart' show openDraft;
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show keyOf, hit;

AiScanResult chain({
  int? inlet = 100,
  int? outlet = 50,
  int? mid,
  String? large = 'DN80',
  String? small = 'DN50',
  bool reverse = false,
  bool spare = false,
}) {
  final runs = [
    AiSegment(
        id: 'in',
        toId: 'R1',
        dn: inlet,
        refTo: 'EOP',
        dimensionMm: 1000,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'mid',
        fromId: 'R1',
        toId: 'R2',
        dn: mid,
        refFrom: 'EOP',
        refTo: 'EOP',
        dimensionMm: 320,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'out',
        fromId: 'R2',
        dn: outlet,
        refFrom: 'EOP',
        dimensionMm: 600,
        confidence: AiConfidence.high),
    if (spare)
      AiSegment(
          id: 'spare',
          dn: 100,
          dimensionMm: 400,
          confidence: AiConfidence.high),
  ];
  final parts = [
    AiComponent(
        id: 'R1',
        type: 'reducer',
        endType: 'BW',
        sizeLarge: 'DN100',
        sizeSmall: 'DN80',
        confidence: AiConfidence.high),
    AiComponent(
        id: 'R2',
        type: 'reducer',
        endType: 'BW',
        sizeLarge: large,
        sizeSmall: small,
        confidence: AiConfidence.high),
  ];
  return AiScanResult(
      sizeNotation: 'DN',
      titleBlock:
          AiTitleBlock(lineNumber: 'L-44', material: 'A106', schedule: '40'),
      components: reverse ? parts.reversed.toList() : parts,
      segments: reverse ? runs.reversed.toList() : runs);
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
      'switching accounts while choosing the middle pipe hides both readings',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2200);
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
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
    const row = IsoScanRecord(
        id: 'QA-chain-owner', envelopeJson: '{}', createdAt: 9131);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: chain(large: 'DN65'));
    await hit(t, keyOf('scan-between-mid'));
    expect(find.text('Redukcja R1'), findsOneWidget);
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
      await expectLater(IsoScanDao().readCuts(row.projectRef),
          throwsA(isA<ScanCutsChanged>()));
    });
    await t.pumpAndSettle();
    expect(find.text('Redukcja R1'), findsNothing);
    expect(find.textContaining('DN100'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });

  test('three consecutive reducers agree with exhaustive pipe assignments', () {
    const dns = [100, 80, 65, 50];
    const pairs = [(100, 80), (80, 65), (65, 50), (100, 50)];
    // Independently enumerate all 256 possible pipe tuples.
    bool fits(int a, int b, (int, int) pair) =>
        (a, b) == pair || (b, a) == pair;
    for (final x in pairs) {
      for (final y in pairs) {
        for (final z in pairs) {
          final solutions = [
            for (final a in dns)
              for (final b in dns)
                for (final c in dns)
                  for (final d in dns)
                    if (fits(a, b, x) && fits(b, c, y) && fits(c, d, z))
                      [a, b, c, d]
          ];
          final fittings = [
            for (final (i, (a, b)) in [x, y, z].indexed)
              AiComponent(
                  id: 'R$i',
                  type: 'reducer',
                  sizeLarge: 'DN$a',
                  sizeSmall: 'DN$b',
                  endType: 'BW',
                  confidence: AiConfidence.high)
          ];
          final runs = [
            for (int i = 0; i < 4; i++)
              AiSegment(
                  id: 'P$i',
                  fromId: i == 0 ? null : 'R${i - 1}',
                  toId: i == 3 ? null : 'R$i',
                  refFrom: 'EOP',
                  refTo: 'EOP',
                  dimensionMm: 500,
                  confidence: AiConfidence.high)
          ];
          for (final reversed in [true, false]) {
            final plan = planFromScan(
                chain().copyWith(
                    components:
                        reversed ? fittings.reversed.toList() : fittings,
                    segments: reversed ? runs.reversed.toList() : runs),
                diameterMm: 114.3,
                wallThicknessMm: 6.02);
            expect(plan.segments, hasLength(4));
            for (final pipe in plan.segments) {
              final i = int.parse(pipe.sourceId.substring(1));
              final expected = solutions.singleOrNull?[i];
              expect(pipe.dn, expected, reason: '$x $y $z, P$i');
              expect(pipe.withStops(pipe.proposedStops).cutMm,
                  expected == null ? null : 500);
              expect(pipe.cutMm, expected == null ? null : 500);
            }
          }
        }
      }
    }
  });
  test('equal pipe sizes never validate an unlabelled reduction', () {
    final plan =
        planFromScan(chain(large: null, small: null, mid: 80, outlet: 80));
    expect(
        plan.segments
            .where((s) => s.sourceId != 'in')
            .every((s) => s.cutMm == null && s.dnConflict?.reducer?.id == 'R2'),
        isTrue);
  });
  for (final partial in [true, false]) {
    testWidgets(
        'compare both readings, correct R2 and reopen draft, partial=$partial',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(840, 3800);
      addTearDown(t.view.reset);
      final row = IsoScanRecord(
          id: 'QA-chain-$partial',
          envelopeJson: '{"partial":$partial}',
          createdAt: 9121);
      await t.runAsync(() => IsoScanDao().insert(row));
      final scan = chain(
          large: partial ? 'DN80' : 'DN65', small: partial ? null : 'DN50');
      await openDraft(t, row, scan: scan);
      final review = keyOf('scan-reducer-review-R2');
      expect(find.textContaining('CUT 320.0'), findsNothing);
      if (!partial) {
        final check = keyOf('scan-between-mid');
        expect(check, findsOneWidget);
        await hit(t, check);
        expect(find.text('Redukcja R1'), findsOneWidget);
        expect(find.text('Redukcja R2'), findsOneWidget);
        await hit(t, find.text('DN80'));
        await settleStorage(t);
        await openDraft(t, row, scan: scan);
        expect(check, findsNothing);
        expect(find.textContaining('CUT 320.0'), findsNothing);
      }
      await hit(t, review);
      expect(find.text(partial ? 'DN80 × DN?' : 'DN65 × DN50'), findsOneWidget);
      await hit(t, keyOf('scan-reducer-confirm'));
      await settleStorage(t);
      await openDraft(t, row, scan: scan);
      expect(review, findsNothing);
      expect(find.textContaining('CUT 320.0'), findsWidgets);
      await t.runAsync(() async {
        await t.tap(find.text('Zapisz projekt'));
      });
      for (int i = 0; i < 30; i++) {
        await flushTestDatabase(t);
        await t.pump(const Duration(milliseconds: 100));
        if (find.text('Lista cięć').evaluate().isNotEmpty) break;
      }
      expect(find.byKey(const Key('iso-prior-projects')), findsNothing);
      expect(find.text('Lista cięć'), findsOneWidget);
      await t.runAsync(() async {
        final p =
            (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
        final rows = await SegmentDao().listForProject(p.id);
        expect(rows.map((s) => s.cutMm), unorderedEquals([1000, 320, 600]));
        final bom = await MaterialListBuilder(
                SegmentDao(), ComponentLibraryDao(), ProjectDao())
            .buildForProject(p.id);
        final reducers = bom.where((item) => item.category == 'RED');
        expect(reducers.map((item) => item.quantity), [1, 1]);
        for (final en in [true, false]) {
          expect(
              reducers.map((r) => r.fitting!.describe(en)),
              unorderedEquals(
                  [contains('DN100 × DN80'), contains('DN80 × DN50')]));
          final csv = buildCutListCsv(
              projectName: row.id,
              materialGroup: p.materialGroup,
              stockLengthMm: p.stockLengthMm,
              sawKerfMm: p.sawKerfMm,
              english: en,
              segments: rows,
              identity: p.identity);
          final data = csv
              .split(String.fromCharCode(10))
              .where((l) => l.trim().isNotEmpty && !l.startsWith('#'))
              .skip(1)
              .map((l) => l.split(';'));
          expect(
              data.map((r) =>
                  (double.parse(r[4]), double.parse(r[5]), double.parse(r[8]))),
              unorderedEquals([
                (114.3, 6.02, 1000.0),
                (88.9, 5.49, 320.0),
                (60.3, 3.91, 600.0)
              ]));
        }
      });
      await settleStorage(t);
    });
  }
  for (final reverse in [true, false]) {
    test(
        'branches cannot assign competing DN to an unmarked middle, reversed=$reverse',
        () {
      for (final (inlet, outlet) in [
        (100, 50),
        (null, 50),
        (100, null),
        (null, null)
      ]) {
        final plan = planFromScan(chain(
            inlet: inlet,
            outlet: outlet,
            large: 'DN65',
            reverse: reverse,
            spare: true));
        expect(
            plan.segments.singleWhere((s) => s.sourceId == 'spare').cutMm, 400);
        for (final run in plan.segments.where((s) => s.sourceId != 'spare')) {
          expect(run.cutMm, isNull, reason: '${run.sourceId} $inlet $outlet');
          expect(run.withStops(run.proposedStops).cutMm, isNull);
          expect(run.dn, isNull);
          expect(run.dnConflict?.reducer, isNotNull);
        }
      }
    });
    test('two printed pairs have just one common diameter, reversed=$reverse',
        () {
      for (final (inlet, outlet) in [
        (100, 50),
        (null, 50),
        (100, null),
        (null, null)
      ]) {
        final plan =
            planFromScan(chain(inlet: inlet, outlet: outlet, reverse: reverse));
        if (inlet == null && outlet == null) {
          expect(
              plan.gaps.map((g) => g.code),
              unorderedEquals([
                ScanIssueCode.missingDiameter,
                ScanIssueCode.missingWallThickness
              ]));
          expect(
              planFromScan(chain(inlet: null, outlet: null, reverse: reverse),
                      diameterMm: 114.3, wallThicknessMm: 6.02)
                  .gaps,
              isEmpty);
        } else {
          expect(plan.gaps, isEmpty, reason: '$inlet $outlet');
        }
        expect(
            plan.segments.map((s) => (s.sourceId, s.dn, s.cutMm)),
            unorderedEquals(
                [('in', 100, 1000), ('mid', 80, 320), ('out', 50, 600)]));
        final note =
            plan.segments.singleWhere((s) => s.sourceId == 'mid').dnNote;
        expect(note, contains('R1'));
        expect(note, contains('R2'));
      }
    });
    test(
        'same pair twice with neither side known stays ambiguous, reversed=$reverse',
        () {
      final plan = planFromScan(chain(
          inlet: null,
          outlet: null,
          large: 'DN100',
          small: 'DN80',
          reverse: reverse));
      expect(
          plan.segments.every((s) => s.dn == null && s.cutMm == null), isTrue);
      final fixed = planFromScan(
          chain(
              inlet: null,
              outlet: null,
              large: 'DN100',
              small: 'DN80',
              reverse: reverse),
          fitter: const ScanFitterInput(segmentDn: {'mid': 80}));
      expect(fixed.segments.map((s) => s.dn), unorderedEquals([100, 80, 100]));
    });
  }
  test('partial or identical port reading never goes straight to the cut list',
      () {
    for (final (large, small) in [
      ('DN80', null),
      (null, 'DN50'),
      ('DN65', null),
      ('DN80', 'DN80'),
      ('DN80', '???')
    ]) {
      final plan = planFromScan(chain(large: large, small: small, mid: 80));
      expect(plan.segments.singleWhere((s) => s.sourceId == 'in').cutMm, 1000);
      for (final run in plan.segments.where((s) => s.sourceId != 'in')) {
        expect(run.cutMm, isNull, reason: '$large $small');
        expect(run.dnConflict?.reducer?.id, 'R2');
      }
    }
  });
}
