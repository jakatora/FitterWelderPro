import 'dart:io';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/database/scan_cut_history.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_archive_cuts_test.dart' show openDraft;
import 'scan_weld_spool_test.dart' show tapAndWait;

AiScanResult issueScan(String drawing, String rev,
    {bool partial = false, String? sheet}) {
  final b = rev == 'B';
  final pipes = [
    AiSegment(
        id: 's1',
        dimensionMm: 1500,
        rawDimension: '1500',
        toId: 'c1',
        confidence: AiConfidence.high),
    AiSegment(
        id: 's2',
        dimensionMm: b ? 1100 : 900,
        rawDimension: b ? '1100' : '900',
        fromId: 'c1',
        confidence: partial ? AiConfidence.low : AiConfidence.high),
  ];
  final welds = [
    AiWeld(
        id: 'J1',
        number: 'FW-017',
        betweenIds: ['s1', 'c1'],
        location: 'field',
        jointType: 'BW',
        confidence: AiConfidence.high),
    AiWeld(
        id: 'J2',
        number: b ? 'W-019' : 'W-018',
        betweenIds: ['s2', 'c1'],
        location: 'shop',
        jointType: 'BW',
        confidence: AiConfidence.high),
  ];
  return AiScanResult(
    schemaVersion: 2,
    sizeNotation: 'DN',
    titleBlock: AiTitleBlock(
        drawingNumber: drawing,
        sheet: sheet,
        revision: rev,
        lineNumber: 'DN100-CWS-1234',
        material: 'A312 TP304L',
        schedule: '10S'),
    segments: b ? pipes.reversed.toList() : pipes,
    components: [
      AiComponent(
          id: 'c1',
          type: 'elbow90',
          label: 'ELBOW 90 LR',
          confidence: AiConfidence.high)
    ],
    weldMarks: b ? welds.reversed.toList() : welds,
  );
}

Future<IsoScanRecord> openIssue(WidgetTester t, String drawing, String rev,
    {String? sheet}) async {
  final source = IsoScanRecord(
      id: 'Rurociąg $drawing $rev',
      envelopeJson: jsonEncode({
        'raw': '$drawing $rev',
        if (sheet != null)
          'result': {
            'titleBlock': {'sheet': sheet}
          },
      }),
      createdAt: rev.codeUnitAt(0));
  await t.runAsync(() => IsoScanDao().insert(source));
  await openDraft(t, source, scan: issueScan(drawing, rev, sheet: sheet));
  return source;
}

void large(WidgetTester t) {
  t.view.physicalSize = const Size(1000, 2200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

Future<void> onWelds(WidgetTester t) async {
  await t.tap(find.text('Spoiny (2)'));
  await settleStorage(t);
}

Project priorProject(String id, String? number,
        {String? ref, String rev = 'A'}) =>
    Project(
      id: id,
      name: 'Projekt $id',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 3.05,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: 0,
      createdAt: 1,
      updatedAt: 2,
      scanRef: ref,
      isoNo: number,
      isoRev: rev,
    );

void main() {
  test(
      'repeated lengths count once per piece and respect both outside diameter and wall',
      () {
    const one = (cut: 748.0, od: 114.3, wall: 3.05);
    const other = (cut: 748.0, od: 114.3, wall: 6.02);
    const small = (cut: 748.0, od: 88.9, wall: 3.05);
    final check = RunComparison([one, one, one, small], [other, one, other]);
    expect(check.matching, 1);
    expect(check.common, {one: 1});
    expect(check.previousOnly, {one: 2, small: 1});
    expect(check.incomingOnly, {other: 2});
  });
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
      'a second revision compares both CUT projects without inheriting ticks, heat photos or journal rows',
      (t) async {
    large(t);
    const number = 'ISO-705';
    final a = await openIssue(t, number, 'A');
    await onWelds(t);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await settleStorage(t);
    final dir =
        await t.runAsync(() => Directory.systemTemp.createTemp('issue-heat-'));
    addTearDown(() => dir!.delete(recursive: true));
    final path = '${dir!.path}/heat.png';
    final first = (await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == a.id);
      final cuts = await SegmentDao().listForProject(project.id);
      expect(cuts.map((s) => s.cutMm), [1348, 748]);
      await File(path).writeAsBytes(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
      await CutMarkDao().mark(
          projectId: project.id,
          segmentId: cuts.first.id,
          part: 1,
          cutMm: 1348);
      await ComponentHeatDao().add(
          projectId: project.id,
          segmentId: cuts.first.id,
          side: TraceSide.pipe,
          heatNo: 'H-A',
          imagePath: path);
      return project;
    }))!;
    final b = await openIssue(t, number, 'B');
    await onWelds(t);
    await tapAndWait(t, find.text('Zapisz ze spoinami'),
        find.textContaining('Już w dzienniku'));
    expect(find.textContaining('FW-017'), findsWidgets);
    expect(find.byKey(const Key('iso-prior-projects')), findsOneWidget);
    expect(find.textContaining(a.id), findsOneWidget);
    expect(t.getTopLeft(find.text('W-019').last).dy,
        lessThan(t.getTopLeft(find.text('Pominięte spoiny · 1')).dy));
    await t.tap(find.text('Porównaj wymiary'));
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
    expect(find.text('Zgodne wymiary · 1'), findsOneWidget);
    expect(find.text('1 × CUT 1348 mm · Ø114.3 × 3.05 mm'), findsOneWidget);
    expect(find.text('1 × CUT 748 mm · Ø114.3 × 3.05 mm'), findsOneWidget);
    expect(find.text('1 × CUT 948 mm · Ø114.3 × 3.05 mm'), findsOneWidget);
    await t.tap(find.byKey(const Key('iso-prior-back')));
    await settleStorage(t);
    expect(
        (await t.runAsync(() => ProjectDao().listAll()))!
            .where((p) => p.name == b.id),
        isEmpty);
    await tapAndWait(t, find.text('Zapisz ze spoinami'),
        find.byKey(const Key('iso-prior-projects')));
    await tapAndWait(
        t, find.byKey(const Key('iso-prior-save')), find.text('Lista cięć'));
    await settleStorage(t);
    await t.runAsync(() async {
      final second =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == b.id);
      expect(second.isoRev, 'B');
      expect(second.id, isNot(first.id));
      final left = await SegmentDao().listForProject(first.id);
      final right = await SegmentDao().listForProject(second.id);
      expect(left.map((s) => s.cutMm), [1348, 748]);
      expect(right.map((s) => s.cutMm), [948, 1348]);
      expect(await CutMarkDao().forProject(first.id),
          {CutMarkDao.keyOf(left.first.id, 1): 1348});
      expect(await CutMarkDao().forProject(second.id), isEmpty);
      expect(await ComponentHeatDao().listForProject(second.id), isEmpty);
      final heat = (await ComponentHeatDao().listForProject(first.id)).single;
      expect((heat.segmentId, heat.heatNo, heat.imagePath),
          (left.first.id, 'H-A', path));
      expect(await File(heat.imagePath!).exists(), isTrue);
      // The matching length is now last. Give it its own file, heat and saw
      // tick in B, then re-read both projects with new DAO instances.
      final otherFile = await File(path).copy('${dir.path}/heat-b.png');
      await ComponentHeatDao().add(
          projectId: second.id,
          segmentId: right.last.id,
          side: TraceSide.pipe,
          heatNo: 'H-B',
          imagePath: otherFile.path);
      await CutMarkDao().mark(
          projectId: second.id, segmentId: right.last.id, part: 1, cutMm: 1348);
      final later = (await ComponentHeatDao().listForProject(second.id)).single;
      expect((later.segmentId, later.heatNo, later.imagePath),
          (right.last.id, 'H-B', otherFile.path));
      expect(
          (await ComponentHeatDao().listForProject(first.id)).single.imagePath,
          path);
      expect(await CutMarkDao().forProject(second.id),
          {CutMarkDao.keyOf(right.last.id, 1): 1348});
      expect(await CutMarkDao().forProject(first.id),
          {CutMarkDao.keyOf(left.first.id, 1): 1348});
      final dao = ProjectDao();
      final history = await dao.scanHistory(null, number);
      final db = await AppDatabase.get();
      await db.update('segments', {'cut_mm': 949.0},
          where: 'id=?', whereArgs: [right.first.id]);
      await expectLater(
          dao.insertWithSegments(priorProject('stale', number), [],
              reviewedProjects: history),
          throwsA(isA<ScanProjectsChanged>()));
      expect(await dao.getById('stale'), isNull);
      await db.update('segments', {'cut_mm': 948.0},
          where: 'id=?', whereArgs: [right.first.id]);
      final entries = await WeldJournalDao().listAll();
      final work = entries.where((e) => e.projectId == second.id);
      expect(work.single.weldNo, 'W-019');
      expect(work.single.isoRev, 'B');
      expect(entries.where((e) => e.projectId == first.id).map((w) => w.weldNo),
          unorderedEquals(['W-018', 'FW-017']));
      final csv = buildWeldJournalCsv(work.map(weldJournalRecordOf).toList());
      expect(csv, contains('W-019'));
      expect(csv, isNot(contains('FW-017')));
      for (final (project, source) in [(first, a), (second, b)]) {
        expect(
            (await IsoScanDao().forProject(project.id, source.projectRef))!
                .envelopeJson,
            source.envelopeJson);
      }
    });
    await t.pump(const Duration(seconds: 6));
    await settleStorage(t);
  });

  test(
      'empty snapshot cannot authorize a duplicate after a competing import or from another owner',
      () async {
    final dao = ProjectDao();
    const first = IsoScanRecord(
        id: 'archived', createdAt: 7, envelopeJson: '{"raw":"same"}');
    const copy = IsoScanRecord(
        id: 'remapped', createdAt: 7, envelopeJson: '{"raw":"same"}');
    const other = IsoScanRecord(
        id: 'archived', createdAt: 7, envelopeJson: '{"raw":"other"}');
    const iso = 'P-4 / 10';
    final approved = await dao.scanHistory(copy.projectRef, iso);
    expect(approved.projects, isEmpty);
    await dao.insert(priorProject('old', null, ref: first.projectRef));
    final byRef = await dao.scanHistory(copy.projectRef, null);
    expect(byRef.projects.single.sameScan, isTrue);
    expect((await dao.scanHistory(other.projectRef, null)).projects, isEmpty);
    await expectLater(
        dao.insertWithSegments(
            priorProject('duplicate', iso, ref: copy.projectRef), [],
            reviewedProjects: approved),
        throwsA(isA<ScanProjectsChanged>()));
    expect(await dao.getById('duplicate'), isNull);
    await dao.insert(priorProject('other-account', iso));
    final db = await AppDatabase.get();
    await db.update('projects', {'owner_scope': 'qa-foreign'},
        where: 'id=?', whereArgs: ['other-account']);
    await dao.insert(priorProject('other-number', 'P-410'));
    expect((await dao.scanHistory(null, iso)).projects, isEmpty);
    await dao.insert(priorProject('same-number', 'p-4/10'));
    await db.update('projects', {'name': null},
        where: 'id=?', whereArgs: ['old']);
    final both = await dao.scanHistory(copy.projectRef, iso);
    expect(both.projects.singleWhere((p) => p.id == 'old').name, isEmpty);
    expect(both.projects.map((p) => p.id),
        unorderedEquals(['same-number', 'old']));
    expect(both.projects.where((p) => p.sameScan).single.id, 'old');
  });

  testWidgets(
      'same number and revision on different sheets open only the requested CUT and return to the unsaved welds',
      (t) async {
    large(t);
    const number = 'ISO-719';
    final a = await openIssue(t, number, 'A', sheet: '02/09');
    await tapAndWait(t, find.text('Zapisz projekt'), find.text('Lista cięć'));
    await settleStorage(t);
    final target = (await t.runAsync(() async {
      final project =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == a.id);
      final db = await AppDatabase.get();
      const other = IsoScanRecord(
          id: 'sheet-2', createdAt: 55, envelopeJson: '{"raw":"south"}');
      await ProjectDao()
          .insert(priorProject('alternate-719', number, ref: other.projectRef));
      for (final (id, line, client, spec) in [
        (project.id, 'CW-15', 'Północ', 'K12'),
        ('alternate-719', 'CW-51', 'Południe', 'K21')
      ]) {
        await db.update(
            'projects',
            {
              'name': 'Pompa 2',
              'line_no': line,
              'client': client,
              'spec': spec
            },
            where: 'id=?',
            whereArgs: [id]);
      }
      return project.id;
    }))!;
    await openIssue(t, number, 'B', sheet: '03/09');
    await onWelds(t);
    await tapAndWait(t, find.text('Zapisz ze spoinami'),
        find.byKey(const Key('iso-prior-projects')));
    expect(find.text('Pompa 2'), findsNWidgets(2));
    expect(find.textContaining('Arkusz wg skanu · 02/09'), findsOneWidget);
    expect(find.textContaining('Arkusz wg skanu · 03/09'), findsOneWidget);
    expect(find.text('Inny skan · ten sam numer ISO'), findsNWidgets(2));
    expect(find.textContaining('CW-15'), findsOneWidget);
    expect(find.textContaining('CW-51'), findsOneWidget);
    expect(find.textContaining('Północ'), findsOneWidget);
    expect(find.textContaining('K21'), findsOneWidget);
    await tapAndWait(t, find.byKey(ValueKey('iso-prior-open-$target')),
        find.text('Lista cięć'));
    await settleStorage(t);
    expect(find.text('Arkusz wg skanu · 02/09'), findsOneWidget);
    expect(find.text('Arkusz wg skanu · 03/09'), findsNothing);
    expect(
        t
            .widget<CutListSummaryScreen>(find.byType(CutListSummaryScreen))
            .projectId,
        target);
    await t.pageBack();
    await settleStorage(t);
    expect(find.text('Zapisz ze spoinami'), findsOneWidget);
    expect(find.byKey(const Key('iso-prior-projects')), findsNothing);
    await t.runAsync(() async {
      expect((await ProjectDao().listAll()).where((p) => p.isoNo == number),
          hasLength(2));
      expect(
          (await WeldJournalDao().listAll())
              .where((row) => row.projectId == target),
          isEmpty);
    });
    await tapAndWait(t, find.text('Zapisz ze spoinami'),
        find.byKey(const Key('iso-prior-projects')));
    await t.tap(find.byKey(const Key('iso-prior-back')));
    await settleStorage(t);
  });
  testWidgets(
      'the source of a prior cut changed while choosing, so do not open it',
      (t) async {
    large(t);
    const number = 'ISO-720';
    const old = IsoScanRecord(id: 'north', createdAt: 1, envelopeJson: '{}');
    const changed = IsoScanRecord(id: 'west', createdAt: 2, envelopeJson: '{}');
    await t.runAsync(() => ProjectDao()
        .insert(priorProject('prior-720', number, ref: old.projectRef)));
    await openIssue(t, number, 'B');
    await tapAndWait(t, find.text('Zapisz projekt'),
        find.byKey(const Key('iso-prior-projects')));
    await t.runAsync(() async {
      final db = await AppDatabase.get();
      await db.update('projects', {'scan_ref': changed.projectRef},
          where: 'id=?', whereArgs: ['prior-720']);
    });
    await tapAndWait(t, find.byKey(const ValueKey('iso-prior-open-prior-720')),
        find.textContaining('Lista zmieniła się'));
    expect(find.byType(CutListSummaryScreen), findsNothing);
    expect(
        (await t.runAsync(() => ProjectDao().listAll()))!
            .where((p) => p.isoNo == number),
        hasLength(1));
  });

  testWidgets(
      'a skipped mark moved between two sheets of this ISO must be reviewed again',
      (t) async {
    large(t);
    const number = 'ISO-721';
    final a = await openIssue(t, number, 'A', sheet: 'A1');
    await onWelds(t);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await settleStorage(t);
    final original = (await t.runAsync(() async {
      await ProjectDao().insert(priorProject('other-721', number));
      return (await ProjectDao().listAll()).singleWhere((p) => p.name == a.id);
    }))!;
    await openIssue(t, number, 'B', sheet: 'B2');
    await onWelds(t);
    final compare = find.byKey(const Key('iso-prior-projects'));
    Finder marks(String id) => find.byKey(ValueKey('iso-prior-marks-$id'));
    await tapAndWait(t, find.text('Zapisz ze spoinami'), compare);
    expect(marks(original.id), findsOneWidget);
    expect(marks('other-721'), findsNothing);
    expect(t.widget<Text>(marks(original.id)).data,
        'W dzienniku tej listy · FW-017');
    expect(find.textContaining('Porównaj arkusze'), findsOneWidget);
    await t.runAsync(() async {
      final db = await AppDatabase.get();
      expect(
          await db.update('weld_journal', {'project_id': 'other-721'},
              where: 'project_id=? AND weld_no=?',
              whereArgs: [original.id, 'FW-017']),
          1);
    });
    await tapAndWait(t, find.byKey(const Key('iso-prior-save')),
        find.textContaining('Dziennik zmienił się'));
    expect(
        (await t.runAsync(() => ProjectDao().listAll()))!
            .where((p) => p.isoNo == number),
        hasLength(2));
    await tapAndWait(t, find.text('Zapisz ze spoinami'), compare);
    expect(marks(original.id), findsNothing);
    expect(marks('other-721'), findsOneWidget);
    await t.tap(find.byKey(const Key('iso-prior-back')));
    await settleStorage(t);
  });

  testWidgets(
      'a second sheet may explicitly keep an independent FW-017 after review only',
      (t) async {
    large(t);
    const number = 'ISO-477';
    final first = await openIssue(t, number, 'A', sheet: '02/09');
    await onWelds(t);
    await tapAndWait(
        t, find.text('Zapisz ze spoinami'), find.text('Zapisać projekt?'));
    await tapAndWait(t, find.text('Zapisz'), find.text('Lista cięć'));
    await settleStorage(t);
    final second = await openIssue(t, number, 'B', sheet: '08/09');
    await t.tap(find.text('Identyfikacja z rysunku'));
    await settleStorage(t);
    await t.enterText(find.byKey(const Key('iso-edit-sheet')), '03/09');
    await settleStorage(t);
    await onWelds(t);
    final option = find.byKey(const ValueKey('iso-separate-weld-FW-017'));
    Future<void> review() async {
      await tapAndWait(t, find.text('Zapisz ze spoinami'),
          find.byKey(const Key('iso-prior-projects')));
      expect(option, findsOneWidget);
      expect(find.text('Pominięte spoiny · 1'), findsOneWidget);
      expect(find.textContaining('02/09'), findsWidgets);
      await t.tap(option);
      await t.pumpAndSettle();
      expect(find.text('Pominięte spoiny · 1'), findsNothing);
      expect(find.text('Dziennik spoin: 2 (Oczekuje)'), findsOneWidget);
    }

    await review();
    await t.tap(option);
    await t.pumpAndSettle();
    expect(find.text('Pominięte spoiny · 1'), findsOneWidget);
    await t.tap(option);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('iso-prior-back')));
    await settleStorage(t);
    await review();
    // An existing link disappears between selection and commit.
    final previous = (await t.runAsync(() async {
      final source =
          (await ProjectDao().listAll()).singleWhere((p) => p.name == first.id);
      final db = await AppDatabase.get();
      expect(
          await db.update('weld_journal', {'project_id': null},
              where: 'project_id=? AND weld_no=?',
              whereArgs: [source.id, 'FW-017']),
          1);
      return source;
    }))!;
    await tapAndWait(t, find.byKey(const Key('iso-prior-save')),
        find.textContaining('Dziennik zmienił się'));
    await t.runAsync(() async {
      expect((await ProjectDao().listAll()).where((p) => p.name == second.id),
          isEmpty);
      final db = await AppDatabase.get();
      expect(
          await db.update('weld_journal', {'project_id': previous.id},
              where: 'project_id IS NULL AND weld_no=? AND iso_drawing=?',
              whereArgs: ['FW-017', number]),
          1);
    });
    await review();
    await tapAndWait(
        t, find.byKey(const Key('iso-prior-save')), find.text('Lista cięć'));
    await settleStorage(t);
    await t.runAsync(() async {
      final projects = await ProjectDao().listAll();
      final left = projects.singleWhere((p) => p.name == first.id);
      final right = projects.singleWhere((p) => p.name == second.id);
      expect(right.printedSheet, '03/09');
      final db = WeldJournalDao();
      final entries = await db.listAll();
      final old = entries
          .singleWhere((e) => e.projectId == left.id && e.weldNo == 'FW-017');
      final items = entries.where((e) => e.projectId == right.id);
      expect(items.map((e) => e.weldNo), unorderedEquals(['FW-017', 'W-019']));
      final next = items.singleWhere((e) => e.weldNo == 'FW-017');
      expect(next.id, isNot(old.id));
      expect(next.notes, contains('03/09'));
      expect(old.notes, isNot(contains('03/09')));
      expect(await db.history(next.id), hasLength(1));
      expect(await db.history(old.id), hasLength(1));
      final csv = buildWeldJournalCsv(items.map(weldJournalRecordOf).toList());
      expect(csv, contains('03/09'));
      expect(csv, contains('FW-017'));
    });
  });
  test('only clearly separate numbered sheets can offer another joint',
      () async {
    const number = 'ISO-478';
    const a = IsoScanRecord(
        id: '478a',
        createdAt: 478,
        envelopeJson: '{"result":{"titleBlock":{"sheet":"02/09"}}}');
    const b = IsoScanRecord(id: '478b', createdAt: 479, envelopeJson: '{}');
    final dao = ProjectDao();
    await IsoScanDao().insert(a);
    await dao.insert(priorProject('478p', number, ref: a.projectRef));
    final history = await dao.scanHistory(b.projectRef, number);
    const links = {'478p'};
    expect(history.distinctSources('03/09', links), ['02/09']);
    for (final page in [
      '2',
      '2 / 9',
      '02 of 8',
      '002 z 09',
      '2 von 9',
      '-3',
      '0',
      'A3',
      '3/?',
      '10/09',
      ''
    ]) {
      expect(history.distinctSources(page, links), isEmpty, reason: page);
    }
    for (final ids in <Set<String?>>[
      {},
      {null},
      {'478p', null},
      {'478p', 'absent'}
    ]) {
      expect(history.distinctSources('03/09', ids), isEmpty);
    }
    for (final ref in [a.projectRef, null]) {
      expect(
          (await dao.scanHistory(ref, number)).distinctSources('03/09', links),
          isEmpty);
    }
  });

  test('ordinary project names remain searchable next to exact sheet queries',
      () {
    final p = priorProject('Sheet Metal / A', 'ISO-305');
    expect(projectMatchesQuery(p, 'sheet metal'), isTrue);
    expect(projectMatchesQuery(p, 'metal / a'), isTrue);
    expect(projectMatchesQuery(p, 'arkusz 305'), isFalse);
  });

  for (final corrected in ['03/09', '']) {
    testWidgets(
        'a fitter edits or clears the sheet before CUT and archive expiry ($corrected)',
        (t) async {
      large(t);
      final number = corrected.isEmpty ? 'ISO-945' : 'ISO-944';
      final original = await openIssue(t, number, 'A', sheet: '08/09');
      final field = find.byKey(const Key('iso-edit-sheet'));
      await t.tap(find.text('Identyfikacja z rysunku'));
      await settleStorage(t);
      expect(t.widget<TextField>(field).controller!.text, '08/09');
      await t.enterText(field, ' 08/09 ');
      await settleStorage(t);
      expect(find.byTooltip('Przywróć numer ze zdjęcia'), findsNothing);
      await t.enterText(field, corrected);
      await settleStorage(t);
      await t.tap(find.byTooltip('Przywróć numer ze zdjęcia'));
      await settleStorage(t);
      expect(t.widget<TextField>(field).controller!.text, '08/09');
      await t.enterText(field, corrected);
      await settleStorage(t);
      expect(find.textContaining('Odczyt ze zdjęcia · 08/09'), findsOneWidget);
      await openDraft(t, original,
          scan: issueScan(number, 'A', sheet: '08/09'));
      await t.tap(find.text('Identyfikacja z rysunku'));
      await settleStorage(t);
      expect(t.widget<TextField>(field).controller!.text, corrected);
      await tapAndWait(t, find.text('Zapisz projekt'), find.text('Lista cięć'));
      await settleStorage(t);
      expect(find.textContaining('08/09'), findsNothing);
      if (corrected.isNotEmpty) {
        expect(find.textContaining('Arkusz po korekcie · $corrected'),
            findsOneWidget);
      }
      await t.runAsync(() async {
        final dao = ProjectDao();
        final scans = IsoScanDao();
        final history = await dao.scanHistory(null, number);
        final old = history.projects.single;
        expect(old.printedSheet, corrected.isEmpty ? null : corrected);
        final project = (await dao.getById(old.id))!;
        expect(project.printedSheet, old.printedSheet);
        expect(project.sheetEdited, isTrue);
        expect(
            projectMatchesQuery(project, 'arkusz 03/09'), corrected.isNotEmpty);
        expect(projectMatchesQuery(project, '08/09'), isFalse);
        expect(
            (await scans.forProject(old.id, original.projectRef))!.envelopeJson,
            original.envelopeJson);
        await scans.saveCuts(await scans.readCuts(original.projectRef), null);
        expect(
            (await dao.scanHistory(null, number)).projects.single.printedSheet,
            old.printedSheet);
        await scans.deleteById(original.id);
        expect(
            (await dao.scanHistory(null, number)).projects.single.printedSheet,
            old.printedSheet);
      });
    });
  }

  test(
      'CUT keeps the scanned sheet after the thirtieth newer photo without retaining the scan',
      () async {
    const source = IsoScanRecord(
        id: 'sheet-941',
        createdAt: 1,
        envelopeJson:
            '{"result":{"titleBlock":{"sheet":" 02/09 "},"private":"no copy"}}');
    final scans = IsoScanDao(), dao = ProjectDao();
    await scans.insert(source);
    final list =
        priorProject('retained-941', 'ISO-941', ref: source.projectRef);
    await dao.insert(list);
    for (var i = 1; i <= IsoScanDao.keep; i++) {
      await scans.insert(IsoScanRecord(
          id: 'new-941-$i', createdAt: i + 10, envelopeJson: '{}'));
    }
    expect(await scans.forProject(list.id, source.projectRef), isNull);
    final previous = (await dao.scanHistory(null, list.isoNo)).projects.single;
    expect(previous.printedSheet, '02/09');
    final saved = (await dao.listAll()).singleWhere((p) => p.id == list.id);
    expect(projectMatchesQuery(saved, 'ISO-941 02/09'), isTrue);
    expect(projectMatchesQuery(saved, '03/09'), isFalse);
    expect(projectMatchesQuery(saved, 'ISO-941 arkusz 02 / 09'), isTrue);
    expect(projectMatchesQuery(saved, 'sheet 02'), isTrue);
    expect(projectMatchesQuery(saved, 'sheet 02 / 04'), isFalse);
    expect(projectMatchesQuery(saved, 'sheet 2/09'), isFalse);
    final db = await AppDatabase.get();
    final row =
        (await db.query('projects', where: 'id=?', whereArgs: [saved.id]))
            .single;
    expect(row.toString(), isNot(contains('no copy')));
    const replacement =
        IsoScanRecord(id: 'other-941', createdAt: 52, envelopeJson: '{}');
    await db.update('projects', {'scan_ref': replacement.projectRef},
        where: 'id=?', whereArgs: [list.id]);
    expect(
        (await dao.scanHistory(null, list.isoNo)).projects.single.printedSheet,
        isNull);
    expect(
        projectMatchesQuery(
            (await dao.listAll()).singleWhere((p) => p.id == list.id), '02/09'),
        isFalse);
  });

  test(
      'migration only recovers a printed sheet from the same owner and exact original',
      () async {
    const source = IsoScanRecord(
        id: 'migrated-942',
        createdAt: 43,
        envelopeJson: '{"result":{"titleBlock":{"sheet":"04/05"}}}');
    final db = await AppDatabase.get();
    final scans = IsoScanDao(), dao = ProjectDao();
    await scans.insert(source);
    for (final id in ['exact-942', 'foreign-942', 'stale-942']) {
      await dao.insert(priorProject(id, 'ISO-942', ref: source.projectRef));
      await db.update(
          'projects',
          {
            'scan_sheet': null,
            if (id == 'foreign-942') 'owner_scope': 'other-942',
            if (id == 'stale-942')
              'scan_ref': source.projectRef.replaceFirst('43,', '42,'),
          },
          where: 'id=?',
          whereArgs: [id]);
    }
    await scans.insert(
        const IsoScanRecord(id: 'bad-942', createdAt: 99, envelopeJson: '{'));
    await db.execute('ALTER TABLE projects DROP COLUMN scan_sheet');
    await AppDatabase.migrate(db, 43, 44);
    await AppDatabase.migrate(db, 43, 44);
    final rows =
        await db.query('projects', where: 'iso_no=?', whereArgs: ['ISO-942']);
    expect(rows, hasLength(3));
    for (final row in rows) {
      final exact = row['id'] == 'exact-942';
      expect(Project.fromRow(row).printedSheet, exact ? '04/05' : null);
      if (!exact) expect(row['scan_sheet'], isNull);
    }
  });

  test('a reused archive id cannot supply a different sheet to a saved project',
      () async {
    const source = IsoScanRecord(
        id: 'sheet-722',
        createdAt: 214,
        envelopeJson: '{"result":{"titleBlock":{"sheet":"04/05"}}}');
    final scans = IsoScanDao();
    await scans.insert(source);
    final dao = ProjectDao();
    final list =
        priorProject('archive-id-722', 'ISO-722', ref: source.projectRef);
    await dao.insert(list);
    // Simulate a pre-v44 ZIP with no saved label.
    await (await AppDatabase.get()).update('projects', {'scan_sheet': null},
        where: 'id=?', whereArgs: [list.id]);
    final previous = (await dao.scanHistory(null, list.isoNo)).projects.single;
    expect(previous.printedSheet, '04/05');
    final db = await AppDatabase.get();
    await db.update('iso_scans',
        {'envelope_json': '{"result":{"titleBlock":{"sheet":"05/05"}}}'},
        where: 'id=?', whereArgs: [source.id]);
    final history = await dao.scanHistory(null, list.isoNo);
    expect(history.projects.single.printedSheet, isNull);
    expect(history.stillContains(previous), isFalse);
  });

  testWidgets(
      'a changed CUT comparison cancels the transaction and shows the latest list on retry',
      (t) async {
    large(t);
    const number = 'ISO-709';
    await t
        .runAsync(() => ProjectDao().insert(priorProject('first709', number)));
    final b = await openIssue(t, number, 'B');
    await tapAndWait(t, find.text('Zapisz projekt'),
        find.byKey(const Key('iso-prior-projects')));
    await t.runAsync(
        () => ProjectDao().insert(priorProject('next709', number, rev: 'C')));
    await tapAndWait(t, find.byKey(const Key('iso-prior-save')),
        find.textContaining('Lista projektów tego ISO zmieniła się'));
    expect(
        (await t.runAsync(() => ProjectDao().listAll()))!
            .where((p) => p.name == b.id),
        isEmpty);
    await tapAndWait(t, find.text('Zapisz projekt'),
        find.byKey(const Key('iso-prior-projects')));
    expect(find.text('Projekt next709'), findsOneWidget);
    expect(find.text('Projekt first709'), findsOneWidget);
    await tapAndWait(
        t, find.byKey(const Key('iso-prior-save')), find.text('Lista cięć'));
    await settleStorage(t);
    expect(
        (await t.runAsync(() => ProjectDao().listAll()))!
            .where((p) => p.name == b.id),
        hasLength(1));
  });

  testWidgets(
      'a partial second list includes only reviewed runs and their own welds',
      (t) async {
    large(t);
    const number = 'ISO-715';
    await t
        .runAsync(() => ProjectDao().insert(priorProject('first715', number)));
    const source = IsoScanRecord(
        id: 'B-715', createdAt: 715, envelopeJson: '{"raw":"partial"}');
    await t.runAsync(() => IsoScanDao().insert(source));
    await openDraft(t, source, scan: issueScan(number, 'B', partial: true));
    await onWelds(t);
    await tapAndWait(t, find.text('Zapisz ze spoinami'),
        find.byKey(const Key('iso-prior-projects')));
    expect(find.text('Brak powiązanych cięć · W-019'), findsOneWidget);
    expect(find.text('Zapisz osobno 1 z 2'), findsOneWidget);
    await t.tap(find.text('Porównaj wymiary'));
    await t.pumpAndSettle();
    expect(
        find.text('Porównuję tylko odcinki gotowe do zapisu.'), findsOneWidget);
    expect(find.text('1 × CUT 1348 mm · Ø114.3 × 3.05 mm'), findsOneWidget);
    expect(find.textContaining('CUT 948 mm'), findsNothing);
    await tapAndWait(
        t, find.byKey(const Key('iso-prior-save')), find.text('Lista cięć'));
    await settleStorage(t);
    await t.runAsync(() async {
      final current = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == source.id);
      expect(
          (await SegmentDao().listForProject(current.id)).single.cutMm, 1348);
      expect(
          (await WeldJournalDao().listAll())
              .where((e) => e.projectId == current.id)
              .single
              .weldNo,
          'FW-017');
      expect(await SegmentDao().listForProject('first715'), isEmpty);
    });
    await t.pump(const Duration(seconds: 6));
    await settleStorage(t);
  });

  for (final inspect in [false, true]) {
    testWidgets(
        'account switch protects prior names (opened prior list: $inspect)',
        (t) async {
      final old = AccountService.instance;
      final client = MockClient((_) async => http.Response(
          '{"account":{"id":"qa-other-$inspect"},"token":"fixture-$inspect"}',
          200));
      final guest = AccountService.forTesting(client);
      AccountService.instance = guest;
      addTearDown(() {
        AccountService.instance = old;
        guest.dispose();
        client.close();
      });
      await t.runAsync(guest.load);
      large(t);
      final number = 'ISO-711-$inspect';
      final privateId = 'private711-$inspect';
      await t
          .runAsync(() => ProjectDao().insert(priorProject(privateId, number)));
      await openIssue(t, number, 'B');
      await tapAndWait(t, find.text('Zapisz projekt'),
          find.byKey(const Key('iso-prior-projects')));
      expect(find.text('Projekt $privateId'), findsOneWidget);
      if (inspect) {
        await tapAndWait(t, find.byKey(ValueKey('iso-prior-open-$privateId')),
            find.text('Lista cięć'));
        await settleStorage(t);
        expect(find.byType(CutListSummaryScreen), findsOneWidget);
      }
      await t.runAsync(() => guest.signIn('fixture', 'fixture'));
      await settleStorage(t);
      expect(find.byKey(const Key('iso-prior-save')), findsNothing);
      expect(find.text('Projekt $privateId'), findsNothing);
      expect(find.byType(CutListSummaryScreen), findsNothing);
      expect(
          (await t.runAsync(() => ProjectDao().scanHistory(null, number)))!
              .projects,
          isEmpty);
    });
  }
}
