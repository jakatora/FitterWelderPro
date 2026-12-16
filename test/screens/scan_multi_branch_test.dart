import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/models/iso_fitting.dart';
import 'package:cut_list_app/services/material_list_builder.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/services/prefab_engine.dart' show SideStop;
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_header_review_test.dart' show headerSample;
import 'scan_photo_comparison_test.dart' show hit, keyOf;
import 'scan_weld_spool_test.dart' show tapAndWait;

AiScanResult twoBranches({bool detached = false, bool reverse = false}) {
  final base = headerSample(three: true, reversed: reverse);
  return AiScanResult(
    schemaVersion: 2,
    sizeNotation: 'DN',
    titleBlock: base.titleBlock,
    segments: [
      ...base.segments,
      for (final n in [1, 2])
        AiSegment(
            id: 'P$n',
            fromId: detached && n == 1 ? null : 'O$n',
            dimensionMm: n == 1 ? 300 : 500,
            rawDimension: n == 1 ? '300' : '500',
            dn: n == 1 ? 25 : 50,
            confidence: AiConfidence.high),
    ],
    components: [
      for (final n in reverse ? [2, 1] : [1, 2])
        AiComponent(
            id: 'O$n',
            type: 'weldolet',
            runIds: n == 1 ? ['A', 'B'] : ['B', 'C'],
            branchId: 'P$n',
            sizeLarge: 'DN100',
            sizeSmall: n == 1 ? 'DN25' : 'DN50',
            confidence: AiConfidence.high),
      base.components[2],
      AiComponent(
          id: 'E2',
          type: 'valve',
          valveType: 'ball',
          label: 'V-34',
          confidence: AiConfidence.high),
    ],
    weldMarks: [
      for (final n in [1, 2])
        AiWeld(
            id: 'F$n',
            number: 'BR-0$n',
            jointType: 'BR',
            location: 'shop',
            betweenIds: ['O$n', 'P$n'],
            confidence: AiConfidence.high),
    ],
  );
}

Future<void> mount(WidgetTester t,
    {double width = 1050, double height = 2460}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, height);
  addTearDown(t.view.reset);
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: ScanReviewScreen(
              scan: twoBranches(), suggestedName: 'V34-ISO'))));
  await t.pumpAndSettle();
}

Future<void> enterMm(WidgetTester t, String end, String value,
    {bool body = false}) async {
  await hit(t, keyOf('scan-end-$end'));
  await hit(t,
      find.textContaining(body ? 'Wpisz długość korpusu' : 'Wpisz take-out'));
  await t.enterText(
      find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(TextField)),
      value);
  await t.pumpAndSettle();
  await hit(t, find.text('Zapisz'));
}

Future<void> pair(WidgetTester t, int n) async {
  await hit(t, keyOf('scan-weld-size-BR-0$n'));
  expect(keyOf('scan-pair-P$n'), findsOneWidget);
  expect(keyOf('scan-pair-A+B+C'), findsOneWidget);
  await hit(t, keyOf('scan-apply-size'));
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('each available reference has the stated physical stop on each side',
      () {
    final scan = twoBranches();
    final segment = planFromScan(scan,
            fitter: const ScanFitterInput(takeoutMm: {'E2@A+B+C': 260}))
        .segments
        .singleWhere((s) => s.sourceId == 'A+B+C');
    const axis = SideStop.centre, face = SideStop.face, end = SideStop.end;
    expect({
      for (final ref in referenceOptions(segment))
        ref: cutMmForStops(segment, ref)
    }, {
      const ScanStops(axis, face): 1352,
      const ScanStops(axis, end): 1092,
      const ScanStops(face, face): 1504,
      const ScanStops(face, end): 1244,
    });
    final bodies = scan.copyWith(components: [
      ...scan.components.where((c) => c.id != 'E1'),
      AiComponent(
          id: 'E1',
          type: 'valve',
          valveType: 'ball',
          label: 'V-33',
          confidence: AiConfidence.high),
    ]);
    final spool = planFromScan(bodies,
            fitter: const ScanFitterInput(
                takeoutMm: {'E1@A+B+C': 180, 'E2@A+B+C': 260}))
        .segments
        .singleWhere((s) => s.sourceId == 'A+B+C');
    expect(referenceOptions(spool).map((r) => r.label(polish: true)).toSet(),
        {'czoło-czoło', 'koniec-czoło', 'czoło-koniec', 'koniec-koniec'});
    expect({
      for (final ref in referenceOptions(spool)) ref: cutMmForStops(spool, ref)
    }, {
      const ScanStops(face, face): 1504,
      const ScanStops(end, face): 1324,
      const ScanStops(face, end): 1244,
      const ScanStops(end, end): 1064,
    });
  });
  test('manual valve and outlet deductions keep tenths in both languages', () {
    final pipes = planFromScan(twoBranches(),
        fitter: const ScanFitterInput(
            takeoutMm: {'E2@A+B+C': 260.5, 'O1@P1': 75.4})).segments;
    final header = pipes
        .singleWhere((s) => s.sourceId == 'A+B+C')
        .withStops(const ScanStops(SideStop.face, SideStop.end));
    final branch = pipes.singleWhere((s) => s.sourceId == 'P1');
    expect(header.cutMm, 1243.5);
    expect(branch.cutMm, closeTo(224.6, .0001));
    for (final pl in [true, false]) {
      final valveText = endpointDeductionText(header, start: false, polish: pl);
      final outletText = endpointDeductionText(branch, start: true, polish: pl);
      expect(valveText, contains('260.5 mm'));
      expect(outletText, contains('75.4 mm'));
      for (final line in [valveText, outletText]) {
        expect(
            line, contains(pl ? 'wpisane przez montera' : 'entered manually'));
      }
    }
  });
  for (final reverse in [false, true]) {
    test('a printed BR cannot pair an orphan with the header, reverse=$reverse',
        () {
      final scan = twoBranches(detached: true, reverse: reverse);
      final plan = planFromScan(scan);
      final welds = buildWeldMap(scan, plan.segments);
      expect(plan.segments, hasLength(3));
      expect(welds.last.segmentIds, unorderedEquals(['P2', 'A+B+C']));
      expect(welds.first.segmentIds, isNot(contains('P1')));
      final key = welds.first.sizeReviewKey!;
      final reviewed = buildWeldMap(scan, plan.segments,
          sizeChoices: {key: 'P1'}, headerChoices: {key: 'A+B+C'}).first;
      expect(reviewed.needsSizeCheck, isTrue);
    });
  }

  testWidgets('replacing one outlet never silently splits the continuous pipe',
      (t) async {
    await mount(t);
    for (final type in ['Otwarty koniec', 'Zawór zwrotny']) {
      await hit(t, keyOf('scan-end-P1-start'));
      await hit(t, find.text(type).last);
      expect(keyOf('scan-confirm-detach'), findsOneWidget);
      await hit(t, find.text('Anuluj'));
      expect(keyOf('scan-end-A+B+C-end'), findsOneWidget);
    }
    await hit(t, keyOf('scan-end-P1-start'));
    await hit(t, find.text('Zawór zwrotny').last);
    await hit(t, keyOf('scan-confirm-detach'));
    expect(keyOf('scan-end-A+B+C-end'), findsOneWidget);
    expect(find.text('Cięcia (3)'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    expect(keyOf('scan-weld-size-BR-01'), findsNothing);
    await pair(t, 2);
  });

  testWidgets(
      'two outlets, corrected valve, measurements, journal and saved cuts',
      (t) async {
    await mount(t);
    await enterMm(t, 'P1-start', '75');
    await enterMm(t, 'P2-start', '91');
    await enterMm(t, 'A+B+C-end', '220', body: true);
    await hit(t, find.text('ODNIESIENIE?'));
    await hit(t, find.text('oś-koniec'));
    expect(find.text('CUT 1132.0 mm'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    await pair(t, 1);
    await pair(t, 2);
    await hit(t, find.text('Cięcia (3)'));
    await hit(t, keyOf('scan-end-A+B+C-end'));
    await hit(t, find.text('Zawór zwrotny').last);
    expect(find.text('CUT 1132.0 mm'), findsNothing);
    expect(find.text('ODNIESIENIE?'), findsOneWidget);
    await enterMm(t, 'A+B+C-end', '260', body: true);
    await hit(t, find.text('ODNIESIENIE?'));
    await hit(t, find.text('oś-koniec'));
    expect(find.text('CUT 1092.0 mm'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    expect(find.text('Sprawdź parę rur'), findsNWidgets(2));
    await pair(t, 2);
    await pair(t, 1);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == 'V34-ISO');
      final rows = await SegmentDao().listForProject(p.id);
      // 800 + 10 inches + 450 - 152 - 260. Branches 300 - 75 and 500 - 91.
      expect(rows.map((s) => s.cutMm), unorderedEquals([1092, 225, 409]));
      final header = rows.singleWhere((s) => s.cutMm == 1092);
      expect(header.isoExpr, '800+254+450');
      expect(header.fittingsAt(IsoSide.start).single.tool, 'elbow90');
      expect(header.fittingsAt(IsoSide.end).single.tool, 'checkValve');
      final materials =
          await MaterialListBuilder(SegmentDao(), ComponentLibraryDao())
              .buildForProject(p.id);
      expect(materials.where((e) => e.category == 'VALVE').single.quantity, 1);
      expect(
          materials
              .where((e) => e.category == 'OLET')
              .map((e) => e.fitting!.dnOut),
          unorderedEquals([25, 50]));
      expect((header.isoRef, header.startValueMm, header.endValueMm),
          ('AXIS|FACE_FAR', 152, 260));
      final journal = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .toList();
      expect(journal.map((e) => (e.od, e.headerOd)),
          unorderedEquals([('33.4', '114.3'), ('60.3', '114.3')]));
      final csv =
          buildWeldJournalCsv(journal.map(weldJournalRecordOf).toList());
      for (final n in [1, 2]) {
        expect(csv, contains('BR-0$n'));
      }
      for (final english in [true, false]) {
        final cuts = buildCutListCsv(
            projectName: p.name!,
            materialGroup: 'SS',
            stockLengthMm: 6000,
            sawKerfMm: 3,
            segments: rows,
            english: english);
        for (final mm in [1092, 225, 409]) {
          expect(cuts, contains(';$mm;'));
        }
      }
    });
    for (int i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });
  testWidgets('small phone can reach centre to far end', (t) async {
    await mount(t, width: 320, height: 680);
    final list = find
        .descendant(
            of: find.byType(ListView).first, matching: find.byType(Scrollable))
        .first;
    final pos = t.state<ScrollableState>(list).position;
    for (int i = 0;
        i < 60 && find.text('ODNIESIENIE?').evaluate().isEmpty;
        i++) {
      pos.jumpTo((pos.pixels + 160).clamp(0, pos.maxScrollExtent));
      await t.pumpAndSettle();
    }
    await hit(t, find.text('ODNIESIENIE?'));
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.text('oś-koniec'));
    await t.pumpAndSettle();
    expect(find.text('oś-koniec').hitTestable(), findsOneWidget);
  });
}
