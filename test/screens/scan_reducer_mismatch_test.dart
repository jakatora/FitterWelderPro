import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

AiScanResult reducerClash(
    {int? left = 100,
    int? right = 50,
    bool reverse = false,
    bool inches = false,
    bool spare = false}) {
  final runs = [
    AiSegment(
        id: 'inlet',
        dn: left,
        toId: 'R1',
        refTo: 'EOP',
        dimensionMm: 1000,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'outlet',
        dn: right,
        fromId: 'R1',
        toId: 'E',
        refFrom: 'EOP',
        dimensionMm: 700,
        confidence: AiConfidence.high),
    AiSegment(
        id: 'tail',
        fromId: 'E',
        dimensionMm: 400,
        confidence: AiConfidence.high),
    if (spare)
      AiSegment(
          id: 'spare',
          dn: 100,
          dimensionMm: 600,
          confidence: AiConfidence.high),
  ];
  return AiScanResult(
    sizeNotation: 'DN',
    titleBlock: AiTitleBlock(
        lineNumber: 'DN100-P-42', material: 'A106', schedule: '40'),
    components: [
      AiComponent(
          id: 'R1',
          type: 'reducer',
          endType: 'BW',
          label: inches ? 'RED 4"×3"' : null,
          sizeLarge: inches ? null : 'DN100',
          sizeSmall: inches ? null : 'DN80',
          confidence: AiConfidence.high),
      AiComponent(id: 'E', type: 'elbow90', confidence: AiConfidence.high),
    ],
    segments: reverse ? runs.reversed.toList() : runs,
  );
}

void main() {
  useTestDatabase();
  test('an unresolved elbow cannot bypass the other incompatible reducer port',
      () {
    final base = reducerClash(left: 50, right: 80);
    final scan = base.copyWith(segments: [
      ...base.segments.take(2),
      AiSegment(
          id: 'tail',
          fromId: 'E',
          dimensionMm: 400,
          dn: 100,
          confidence: AiConfidence.high),
    ]);
    final plan = planFromScan(scan);
    expect(plan.segments.every((s) => s.cutMm == null), isTrue);
    expect(
        plan.segments.singleWhere((s) => s.sourceId == 'tail').dnConflict?.runs,
        containsAll([80, 100]));
    final chosen = planFromScan(scan,
        fitter: const ScanFitterInput(segmentDn: {'tail': 80, 'inlet': 100}));
    expect(
        chosen.segments.map((s) => s.cutMm), unorderedEquals([1000, 586, 286]));
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('a new account cannot see or confirm the previous reducer pair',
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
        id: 'QA-reducer-owner', envelopeJson: '{}', createdAt: 9131);
    await t.runAsync(() => IsoScanDao().insert(row));
    await openDraft(t, row, scan: reducerClash());
    await hit(t, keyOf('scan-reducer-review-R1'));
    expect(keyOf('scan-reducer-confirm'), findsOneWidget);
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
      await expectLater(IsoScanDao().readCuts(row.projectRef),
          throwsA(isA<ScanCutsChanged>()));
    });
    await t.pumpAndSettle();
    expect(keyOf('scan-reducer-confirm'), findsNothing);
    expect(find.textContaining('DN100'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
  for (final fixPipe in [true, false]) {
    testWidgets(
        'review the pair, cancel, correct pipe=$fixPipe, reopen and save',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1000, 3800);
      addTearDown(t.view.reset);
      final row = IsoScanRecord(
          id: 'QA-reducer-$fixPipe',
          envelopeJson: '{"fixPipe":$fixPipe}',
          createdAt: 9130);
      await t.runAsync(() => IsoScanDao().insert(row));
      final scan = reducerClash(inches: !fixPipe);
      await openDraft(t, row, scan: scan);
      final problem = keyOf('scan-reducer-review-R1');
      expect(problem, findsOneWidget);
      expect(find.textContaining('Wybierz wspólne DN'), findsNothing);
      await hit(t, problem);
      await hit(t, find.text('Anuluj'));
      expect(problem, findsOneWidget);
      Future<void> fix() async {
        await hit(t, problem);
        if (fixPipe) {
          await hit(t, keyOf('scan-reducer-side-outlet'));
          await hit(t, find.text('DN80'));
        } else {
          await hit(t, keyOf('scan-reducer-confirm'));
        }
        await settleStorage(t);
        await openDraft(t, row, scan: scan);
        expect(problem, findsNothing);
        expect(find.textContaining(fixPipe ? 'CUT 586.0' : 'CUT 624.0'),
            findsWidgets);
      }

      await fix();
      if (!fixPipe) {
        expect(find.textContaining('RED 4"'), findsNothing);
        expect(find.textContaining('R1 · DN100 × DN50'), findsWidgets);
        await t.runAsync(() async {
          final draft = await IsoScanDao().readCuts(row.projectRef);
          final raw = jsonDecode(draft.inputs!) as Map<String, dynamic>;
          expect(raw['reducers'], {
            'R1': [100, 50]
          });
          for (final bad in [
            {
              'E': [100, 50]
            },
            {
              'gone': [100, 50]
            },
            {
              'R1': [50, 100]
            },
            {
              'R1': [50, 50]
            },
            {
              'R1': [100, 49]
            }
          ]) {
            expect(
                () => ScanCutEdits.decode(
                    jsonEncode({...raw, 'reducers': bad}), scan,
                    validFitting: (_, __) => true),
                throwsFormatException);
          }
        });
      }
      if (fixPipe) {
        await hit(t, keyOf('scan-size-tail'));
        await hit(t, keyOf('scan-restore-dn'));
      } else {
        await hit(t, keyOf('scan-reducer-reset-R1'));
      }
      await settleStorage(t);
      await openDraft(t, row, scan: scan);
      expect(problem, findsOneWidget);
      await fix();
      await t.runAsync(() async {
        await t.tap(find.text('Zapisz projekt'));
      });
      for (int i = 0; i < 30; i++) {
        await flushTestDatabase(t);
        await t.pump(const Duration(milliseconds: 100));
        if (find.text('Lista cięć').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const Key('iso-prior-projects')), findsNothing);
      expect(find.text('Lista cięć'), findsOneWidget);
      await t.runAsync(() async {
        final p =
            (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
        final rows = await SegmentDao().listForProject(p.id);
        expect(rows.map((s) => s.cutMm),
            unorderedEquals(fixPipe ? [1000, 586, 286] : [1000, 624, 324]));
        final reducers =
            rows.expand((s) => s.isoFittings).where((f) => f.tool == 'reducer');
        expect(reducers, hasLength(2));
        final bom = await MaterialListBuilder(
                SegmentDao(), ComponentLibraryDao(), ProjectDao())
            .buildForProject(p.id);
        final single = bom.singleWhere((item) => item.category == 'RED');
        expect(single.quantity, 1);
        for (final en in [false, true]) {
          final name = single.fitting!.describe(en);
          expect(name, contains(fixPipe ? 'DN100 × DN80' : 'DN100 × DN50'));
          final csv = buildCutListCsv(
              projectName: row.id,
              materialGroup: p.materialGroup,
              stockLengthMm: p.stockLengthMm,
              sawKerfMm: p.sawKerfMm,
              english: en,
              segments: rows,
              identity: p.identity);
          final data = const LineSplitter()
              .convert(csv)
              .where((l) => l.isNotEmpty && !l.startsWith('#'))
              .skip(1)
              .map((l) => l.split(';'));
          expect(
              data.map((r) =>
                  (double.parse(r[4]), double.parse(r[5]), double.parse(r[8]))),
              unorderedEquals([
                (114.3, 6.02, 1000.0),
                if (fixPipe) ...[
                  (88.9, 5.49, 586.0),
                  (88.9, 5.49, 286.0)
                ] else ...[
                  (60.3, 3.91, 624.0),
                  (60.3, 3.91, 324.0)
                ],
              ]));
        }
        for (final f in reducers) {
          expect(
              (f.dn, f.dnOut, f.connectionA), (100, fixPipe ? 80 : 50, 'BW'));
        }
      });
      await settleStorage(t);
    });
  }

  test(
      'a mismatched reducer holds both connected runs, including the next elbow',
      () {
    for (final reverse in [true, false]) {
      for (final (left, right) in [
        (100, 50),
        (50, 80),
        (80, 80),
        (100, 100),
        (50, 40),
        (50, null),
        (null, 50)
      ]) {
        for (final inches in [true, false]) {
          final plan = planFromScan(reducerClash(
              left: left,
              right: right,
              reverse: reverse,
              inches: inches,
              spare: true));
          expect(plan.segments.singleWhere((s) => s.sourceId == 'spare').cutMm,
              600);
          for (final s in plan.segments.where((s) => s.sourceId != 'spare')) {
            expect(s.cutMm, isNull,
                reason: '$left / $right / $reverse / $inches');
            expect(s.withStops(s.proposedStops).cutMm, isNull);
            expect(
                plan.gaps.any((g) =>
                    g.segmentId == s.sourceId &&
                    g.code == ScanIssueCode.diameterConflict &&
                    g.blocking),
                isTrue);
          }
        }
      }
    }
  });
  test('the two printed sizes may be reversed and can fix an unknown leg', () {
    for (final (left, right) in [
      (100, 80),
      (80, 100),
      (100, null),
      (null, 100)
    ]) {
      final plan = planFromScan(reducerClash(left: left, right: right));
      expect(plan.gaps, isEmpty);
      expect(plan.segments.singleWhere((s) => s.sourceId == 'outlet').cutMm,
          right == 100 ? 548 : 586);
    }
    final fixed = planFromScan(reducerClash(),
        fitter: const ScanFitterInput(segmentDn: {'tail': 80}));
    expect(fixed.gaps, isEmpty);
    expect(
        fixed.segments.map((s) => s.cutMm), unorderedEquals([1000, 586, 286]));
    final wrong = planFromScan(reducerClash(right: 80),
        fitter: const ScanFitterInput(segmentDn: {'outlet': 100}));
    expect(wrong.segments.every((s) => s.cutMm == null), isTrue);
  });
}
