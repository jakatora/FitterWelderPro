import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_outputs.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_archive_cuts_test.dart' show openDraft;
import 'scan_header_review_test.dart' show headerSample;
import 'scan_multi_branch_test.dart' show enterMm;
import 'scan_photo_comparison_test.dart' show hit, keyOf;
import 'scan_weld_spool_test.dart' show tapAndWait;

AiScanResult nested(
    {List<String>? outerIds,
    bool detach = false,
    bool named = false,
    bool equal = false,
    bool swap = false,
    bool derived = false,
    bool noHint = false}) {
  final base = headerSample();
  final dn = equal ? 100 : 50;
  final outlets = [
    AiComponent(
        id: 'O1',
        type: 'weldolet',
        runIds: ['A', 'B'],
        branchId: noHint ? null : 'P',
        sizeLarge: 'DN100',
        sizeSmall: 'DN$dn',
        confidence: AiConfidence.high),
    AiComponent(
        id: 'O2',
        type: 'weldolet',
        runIds: ['P', 'Q'],
        branchId: noHint ? null : 'R',
        sizeLarge: 'DN$dn',
        sizeSmall: 'DN25',
        confidence: AiConfidence.high),
  ];
  return AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: base.titleBlock,
      segments: [
        ...base.segments,
        AiSegment(
            id: 'P',
            dn: dn,
            fromId: 'O2',
            toId: detach ? null : 'O1',
            dimensionMm: 400,
            rawDimension: '400',
            confidence: AiConfidence.high),
        AiSegment(
            id: 'Q',
            dn: dn,
            fromId: 'O2',
            dimensionMm: 250,
            rawDimension: '250',
            confidence: AiConfidence.high),
        AiSegment(
            id: 'R',
            dn: 25,
            fromId: 'O2',
            dimensionMm: 200,
            rawDimension: '200',
            confidence: AiConfidence.high)
      ],
      components: [
        ...base.components.skip(1),
        ...swap ? outlets.reversed : outlets
      ],
      weldMarks: derived
          ? []
          : [
              AiWeld(
                  id: 'F1',
                  number: 'BR-01',
                  jointType: 'BR',
                  location: 'shop',
                  betweenIds: outerIds ?? [if (named) 'O1', 'A', 'P'],
                  confidence: AiConfidence.high),
              AiWeld(
                  id: 'F2',
                  number: 'BR-02',
                  jointType: 'BR',
                  location: 'shop',
                  betweenIds: [if (named) 'O2', 'Q', 'R'],
                  confidence: AiConfidence.high),
            ]);
}

const input = ScanFitterInput(takeoutMm: {'O1@P+Q': 75, 'O2@R': 40});
List<PlannedWeld> pairs(AiScanResult scan, {bool flip = false}) {
  final segments = planFromScan(scan, fitter: input).segments;
  final first = buildWeldMap(scan, segments);
  final a = first.first.sizeReviewKey!, b = first.last.sizeReviewKey!;
  return buildWeldMap(scan, segments,
      sizeChoices: {a: flip ? 'A+B' : 'P+Q', b: 'R'},
      headerChoices: {a: flip ? 'P+Q' : 'A+B', b: 'P+Q'});
}

Future<void> pickPair(WidgetTester t, int n) async {
  await hit(t, keyOf('scan-weld-size-BR-0$n'));
  for (final id in n == 1 ? ['P+Q', 'A+B'] : ['R', 'P+Q']) {
    expect(keyOf('scan-pair-$id'), findsOneWidget);
  }
  await hit(t, keyOf('scan-apply-size'));
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final swap in [false, true]) {
    test(
        'a merged header keeps its branches in the original network, swap=$swap',
        () {
      for (final detach in [false, true]) {
        final plan =
            planFromScan(nested(swap: swap, detach: detach), fitter: input);
        final segments = {for (final s in plan.segments) s.sourceId: s};
        final outer = segments['A+B']!;
        final inner = segments['P+Q']!;
        final outlet = segments['R']!;
        expect(plan.runCount, detach ? 2 : 1);
        expect(inner.runIndex == outer.runIndex, !detach);
        expect(inner.runIndex, outlet.runIndex);
        expect(inner.isBranch, !detach);
        expect(outlet.isBranch, isTrue);
        expect(outer.isBranch, isFalse);
        expect(plan.segments.where((s) => s.startsNewRun),
            hasLength(detach ? 1 : 0));
        final warnings = plan.warnings
            .where((w) => w.code == ScanIssueCode.routeNotContinuous);
        expect(warnings, hasLength(detach ? 1 : 0));
        if (detach) {
          expect(warnings.single.pl, contains('ciągi rur (2)'));
          expect(warnings.single.en, contains('2 separate pipe runs'));
        }
      }
    });
    test(
        'nested branches retain their real ends and independent diameters, reverse=$swap',
        () {
      final scan = nested(swap: swap);
      final plan = planFromScan(scan, fitter: input);
      expect({for (final s in plan.segments) s.sourceId: s.cutMm},
          {'A+B': 750, 'P+Q': 575, 'R': 160});
      final reviewed = pairs(scan);
      expect(reviewed.map((s) => (s.odMm, s.headerOdMm)),
          [(60.3, 114.3), (33.4, 60.3)]);
      final implicit = nested(swap: swap, derived: true);
      final auto =
          buildWeldMap(implicit, planFromScan(implicit, fitter: input).segments)
              .where((w) => w.isBranch);
      expect(auto.map((s) => (s.odMm, s.headerOdMm)),
          unorderedEquals([(60.3, 114.3), (33.4, 60.3)]));
    });
  }
  for (final named in [false, true]) {
    test(
        'same DN cannot reverse the branch and its own header, explicit=$named',
        () {
      final scan = nested(named: named, equal: true);
      expect(pairs(scan).first.headerSegmentId, 'A+B');
      expect(pairs(scan, flip: true).first.needsSizeCheck, isTrue);
    });
    for (final noHint in [true, false]) {
      test(
          'disconnected outer BR cannot borrow nested pipe, explicit=$named, missing hint=$noHint',
          () {
        final scan = nested(named: named, detach: true, noHint: noHint);
        final reviewed = pairs(scan);
        expect(reviewed.first.segmentIds, isEmpty);
        expect(reviewed.first.needsSizeCheck, isTrue);
        expect(reviewed.last.headerSegmentId, 'P+Q');
        final rows = weldJournalEntries(
            scan: scan,
            welds: reviewed,
            projectId: 'p',
            projectName: 'nested',
            savedSegmentIds: {'A+B', 'P+Q', 'R'},
            existing: const [],
            newId: () => 'a').toInsert;
        expect(rows, hasLength(1));
        expect(rows.single.headerOd, '60.3');
      });
    }
  }

  testWidgets(
      'restored nested outlets preserve both pairs and deductions in cuts and welds',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(920, 2450);
    addTearDown(t.view.reset);
    const row =
        IsoScanRecord(id: 'nested-resume', envelopeJson: '{}', createdAt: 41);
    await t.runAsync(() => IsoScanDao().insert(row));
    Future<void> reopen() => openDraft(t, row, scan: nested(noHint: true));
    await reopen();
    await enterMm(t, 'P+Q-start', '75');
    await settleStorage(t);
    await enterMm(t, 'R-start', '40');
    await settleStorage(t);
    await hit(t, find.text('Spoiny (2)'));
    for (final n in [2, 1]) {
      await pickPair(t, n);
      await settleStorage(t);
    }
    await reopen();
    for (final cut in [750, 575, 160]) {
      expect(find.text('CUT $cut.0 mm'), findsOneWidget);
    }
    await hit(t, find.text('Spoiny (2)'));
    expect(find.text('Pokaż parę rur'), findsNWidgets(2));
    await hit(t, keyOf('scan-weld-size-BR-02'));
    await hit(t, keyOf('scan-revoke-size'));
    await settleStorage(t);
    await reopen();
    await hit(t, find.text('Spoiny (2)'));
    expect(find.text('Pokaż parę rur'), findsOneWidget);
    expect(find.text('Sprawdź parę rur'), findsOneWidget);
    await pickPair(t, 2);
    await settleStorage(t);
    await reopen();
    await hit(t, find.text('Spoiny (2)'));
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == row.id);
      final segments = await SegmentDao().listForProject(p.id);
      expect(segments.map((s) => s.cutMm), unorderedEquals([750, 575, 160]));
      final welds = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .toList();
      expect(welds.map((w) => (w.od, w.headerOd)),
          unorderedEquals([('60.3', '114.3'), ('33.4', '60.3')]));
      final csv = buildWeldJournalCsv(welds.map(weldJournalRecordOf).toList());
      expect(csv, contains('BR-01'));
      expect(csv, contains('BR-02'));
      final cutCsv = buildCutListCsv(
          projectName: row.id,
          materialGroup: 'SS',
          stockLengthMm: 6000,
          sawKerfMm: 3,
          segments: segments,
          english: false);
      for (final mm in [750, 575, 160]) {
        expect(cutCsv, contains(';$mm;'));
      }
    });
    await settleStorage(t);
  });

  testWidgets(
      'review each junction once, undo, detach, reopen cuts and export only the surviving BR',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(920, 2450);
    addTearDown(t.view.reset);
    const name = 'Nested-ISO';
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: nested(noHint: true), suggestedName: name))));
    await t.pumpAndSettle();
    await enterMm(t, 'P+Q-start', '75');
    await enterMm(t, 'R-start', '40');
    expect(find.text('CUT 575.0 mm'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    await hit(t, keyOf('scan-weld-size-BR-01'));
    await hit(t, find.text('Anuluj'));
    expect(find.text('Sprawdź parę rur'), findsNWidgets(2));
    await pickPair(t, 1);
    await pickPair(t, 2);
    await hit(t, keyOf('scan-weld-size-BR-02'));
    await hit(t, keyOf('scan-revoke-size'));
    expect(find.text('Sprawdź parę rur'), findsOneWidget);
    await pickPair(t, 2);
    await hit(t, find.text('Cięcia (3)'));
    await hit(t, keyOf('scan-end-P+Q-start'));
    await hit(t, find.text('Otwarty koniec').last);
    await hit(t, keyOf('scan-confirm-detach'));
    expect(find.text('CUT 650.0 mm'), findsOneWidget);
    await hit(t, find.text('Spoiny (2)'));
    expect(keyOf('scan-weld-size-BR-01'), findsNothing);
    expect(find.textContaining('Nie można potwierdzić połączenia rur'),
        findsOneWidget);
    await pickPair(t, 2);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await t.runAsync(() async {
      final p =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == name);
      final rows = await SegmentDao().listForProject(p.id);
      expect(rows.map((s) => s.cutMm), unorderedEquals([750, 650, 160]));
      final journal = (await WeldJournalDao().listAll())
          .where((e) => e.projectId == p.id)
          .toList();
      expect((journal.single.od, journal.single.headerOd), ('33.4', '60.3'));
      final csv =
          buildWeldJournalCsv(journal.map(weldJournalRecordOf).toList());
      expect(csv, contains('BR-02'));
      expect(csv, isNot(contains('BR-01')));
      for (final english in [false, true]) {
        final cuts = buildCutListCsv(
            projectName: name,
            materialGroup: 'SS',
            stockLengthMm: 6000,
            sawKerfMm: 3,
            segments: rows,
            english: english);
        for (final mm in [750, 650, 160]) {
          expect(cuts, contains(';$mm;'));
        }
      }
    });
    for (int i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(seconds: 1));
    }
  });

  testWidgets(
      'a confirmed pair leads to its missing cut first, until both cuts are complete',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(920, 2450);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(scan: nested(), suggestedName: 'Review'))));
    await t.pumpAndSettle();
    await hit(t, find.text('Spoiny (2)'));
    await pickPair(t, 1);
    await pickPair(t, 2);
    final first = keyOf('scan-weld-cuts-BR-01'),
        second = keyOf('scan-weld-cuts-BR-02');
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    await hit(t, second);
    expect(find.text('Poza listą cięć (2)'), findsOneWidget);
    final p = keyOf('scan-end-P+Q-start'), r = keyOf('scan-end-R-start');
    expect(t.getTopLeft(r).dy, lessThan(t.getTopLeft(p).dy));
    await enterMm(t, 'R-start', '40');
    await hit(t, find.text('Spoiny (2)'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    await hit(t, first);
    expect(find.text('Poza listą cięć (1)'), findsOneWidget);
    await enterMm(t, 'P+Q-start', '75');
    await hit(t, find.text('Spoiny (2)'));
    expect(first, findsNothing);
    expect(second, findsNothing);
    expect(find.text('Pokaż parę rur'), findsNWidgets(2));
  });

  test(
      'a printed BR with conflicting fittings or disconnected pipes has no chosen pair',
      () {
    for (final ids in [
      ['O1', 'O2'],
      ['O2', 'O1'],
      ['O2', 'A', 'P'],
      ['A', 'R'],
      ['A', 'P', 'R'],
      ['A', 'O3', 'P']
    ]) {
      final reviewed = pairs(nested(outerIds: ids));
      expect(reviewed.first.segmentIds, isEmpty, reason: ids.toString());
      expect(reviewed.first.needsSizeCheck, isTrue);
      expect(reviewed.last.headerSegmentId, 'P+Q');
    }
  });
  testWidgets(
      'a switch of account closes the pair review and hides all pipe measurements',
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
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(720, 1150);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: nested(), suggestedName: 'Private-ISO'))));
    await t.pumpAndSettle();
    await hit(t, find.text('Spoiny (2)'));
    await hit(t, keyOf('scan-weld-size-BR-01'));
    expect(keyOf('scan-pair-P+Q'), findsOneWidget);
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
    });
    await t.pumpAndSettle();
    expect(keyOf('scan-apply-size'), findsNothing);
    expect(keyOf('scan-pair-P+Q'), findsNothing);
    expect(find.textContaining('BR-01'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });
}
