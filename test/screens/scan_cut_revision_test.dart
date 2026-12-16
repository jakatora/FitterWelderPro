import 'dart:io';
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

AiScanResult issueScan(String drawing, String rev, {bool partial = false}) {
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

Future<IsoScanRecord> openIssue(
    WidgetTester t, String drawing, String rev) async {
  final source = IsoScanRecord(
      id: 'Rurociąg $drawing $rev',
      envelopeJson: jsonEncode({'raw': '$drawing $rev'}),
      createdAt: rev.codeUnitAt(0));
  await t.runAsync(() => IsoScanDao().insert(source));
  await openDraft(t, source, scan: issueScan(drawing, rev));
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

  testWidgets(
      'account switch dismisses the comparison and protects prior names',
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
    large(t);
    const number = 'ISO-711';
    await t.runAsync(
        () => ProjectDao().insert(priorProject('private711', number)));
    await openIssue(t, number, 'B');
    await tapAndWait(t, find.text('Zapisz projekt'),
        find.byKey(const Key('iso-prior-projects')));
    expect(find.text('Projekt private711'), findsOneWidget);
    await t.runAsync(() => guest.signIn('fixture', 'fixture'));
    await settleStorage(t);
    expect(find.byKey(const Key('iso-prior-save')), findsNothing);
    expect(find.text('Projekt private711'), findsNothing);
    expect(
        (await t.runAsync(() => ProjectDao().scanHistory(null, number)))!
            .projects,
        isEmpty);
  });
}
