import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/models/segment.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/segment_builder_screen.dart';
import '../services/iso_project_materials_test.dart' show bom;
import '../support/test_database.dart';
import 'scan_reducer_chain_test.dart' show chain;
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;

Future<List<Segment>> seedReducers(String id) async {
  await insertTestProject(id);
  final scan = chain();
  final legs = planFromScan(scan).segments;
  final parts = scanFittingsFor(scan, legs);
  for (final leg in legs) {
    await SegmentDao().insert(segmentRowFor(leg,
        id: '$id-${leg.sourceId}',
        projectId: id,
        diameterMm: 114.3,
        wallThicknessMm: 6.02,
        nowMs: 11,
        fittings: parts[leg.sourceId]!)!);
  }
  return SegmentDao().listForProject(id);
}

Future<CutImportProject> readCut(String id) async => CutImportProject(
    project: (await ProjectDao().getById(id))!,
    segments: await SegmentDao().listForProject(id));

Widget editor(List<Segment> legs,
    {Future<void> Function(Map<String, dynamic>)? onSave}) {
  final s = legs[1];
  return SegmentBuilderScreen(
      materialGroup: 'CS',
      currentDiameter: s.diameterMm,
      wallThickness: s.wallThicknessMm,
      gapMm: 0,
      existing: s,
      projectSegments: legs,
      onSave: onSave);
}

void main() {
  testWidgets(
      'the two reducers are distinguishable before disconnect, cancel or undo',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 850);
    addTearDown(t.view.reset);
    final legs = (await t.runAsync(() => seedReducers('dialog')))!;
    final other = (await t.runAsync(() => seedReducers('foreign')))!;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: editor([...legs, ...other],
                onSave: (_) async => throw const SegmentEditConflict()))));
    await t.pumpAndSettle();
    expect(find.text('DN100 × DN80'), findsOneWidget);
    expect(find.text('DN80 × DN50'), findsOneWidget);
    expect(find.text('Connects to S01'), findsNWidgets(2));
    expect(find.text('Connects to S03'), findsNWidgets(2));
    final remove = find.byTooltip('Remove item');
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(remove.last);
    expect(find.text('Reducer DN80 × DN50 · BW/BW'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('S03')),
        findsOneWidget);
    await tap(find.text('Cancel'));
    expect(find.text('CUT = 320.0 mm'), findsOneWidget);
    await tap(remove.first);
    expect(find.text('Reducer DN100 × DN80 · BW/BW'), findsOneWidget);
    await tap(find.text('Disconnect'));
    expect(find.text('Save changes'), findsOneWidget);
    expect(find.text('CUT = 320.0 mm'), findsNothing);
    await tap(find.text('UNDO'));
    expect(find.text('Connects to S01'), findsNWidgets(2));
    await tap(find.text('Save changes'));
    expect(find.textContaining('Segment data changed'), findsOneWidget);
    expect(find.text('CUT = 320.0 mm'), findsNothing);
    expect(find.text('Back to list'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);
    expect(find.text('ISO · 320.0 mm'), findsOneWidget);
  });

  useTestDatabase();
  testWidgets(
      'a change of account closes the shared reducer prompt and the project editor',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(960, 2100);
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final old = AccountService.instance;
    final client = MockClient((_) async => http.Response(
        '{"account":{"id":"fixture-other"},"token":"fixture"}', 200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    await t.runAsync(guest.load);
    const id = 'shared-owner';
    final mid = (await t.runAsync(() => seedReducers(id)))![1];
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: FitterScreen(projectId: id))));
    final row = find.textContaining('Seg. 2');
    for (var i = 0; i < 15 && row.evaluate().isEmpty; i++) {
      await settleStorage(t);
    }
    await t.tap(row);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Remove item').last);
    await t.pumpAndSettle();
    expect(find.text('Disconnect'), findsOneWidget);
    await t.runAsync(() async {
      await guest.signIn('fixture', 'fixture');
      expect(
          await SegmentDao()
              .update({'id': mid.id, 'cut_mm': 7.0}, expected: mid),
          0);
    });
    await t.pumpAndSettle();
    expect(find.text('Disconnect'), findsNothing);
    expect(find.textContaining('DN80'), findsNothing);
    expect(find.textContaining('S03'), findsNothing);
    expect(find.byType(SegmentBuilderScreen), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await settleStorage(t);
  });
  test('an unchanged shared joint can be restored with its saw mark', () async {
    const id = 'unchanged';
    final legs = await seedReducers(id);
    final dao = SegmentDao();
    final mark = CutMarkDao();
    final mid = legs[1];
    await mark.mark(
        projectId: id, segmentId: mid.id, part: 1, cutMm: mid.cutMm);
    final old = await readCut(id);
    final removed = (await dao.deleteWithSnapshot(mid.id))!;
    expect(await mark.forProject(id), isEmpty);
    expect(await dao.restore(removed), 2);
    expect(await mark.forProject(id), {CutMarkDao.keyOf(mid.id, 1): 320});
    expect(cutQuoteRevision(await readCut(id)), cutQuoteRevision(old));
  });
  testWidgets(
      'a concurrent measurement survives a stale editor, reload, correction and reopen',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(960, 2100);
    addTearDown(t.view.reset);
    const id = 'round-trip';
    final mid = (await t.runAsync(() => seedReducers(id)))![1];
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: FitterScreen(projectId: id))));
    Future<void> wait(Finder finder) async {
      for (var i = 0; i < 15 && finder.evaluate().isEmpty; i++) {
        await settleStorage(t);
      }
      expect(finder, findsWidgets);
      await t.pumpAndSettle();
    }

    final row = find.textContaining('Seg. 2');
    final save = find.text('Save changes');
    await wait(row);
    await t.tap(row);
    await wait(save);
    await t.enterText(find.byType(TextField), '320+18');
    await t.pumpAndSettle();
    await t.runAsync(() => SegmentDao().update(
        {'id': mid.id, 'iso_expr': '350', 'iso_mm': 350.0, 'cut_mm': 350.0}));
    await t.tap(save);
    await wait(find.text('Back to list'));
    expect(find.text('ISO · 338.0 mm'), findsOneWidget);
    expect(find.text('320+18'), findsOneWidget);
    await t.tap(find.text('Back to list'));
    await t.pumpAndSettle();
    await t.tap(find.text('Stay'));
    await t.pumpAndSettle();
    await t.tap(find.text('Back to list'));
    await t.pumpAndSettle();
    await t.tap(find.text('Discard'));
    await wait(find.textContaining('CUT: 350.0 mm'));
    await t.tap(row);
    await wait(save);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '350');
    await t.enterText(find.byType(TextField), '350+5');
    await t.pumpAndSettle();
    await t.tap(save);
    await wait(find.textContaining('CUT: 355.0 mm'));
    await t.tap(row);
    await wait(save);
    expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text, '350+5');
    expect(find.text('DN100 × DN80'), findsOneWidget);
    expect(find.text('DN80 × DN50'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await settleStorage(t);
  });
  test(
      'a valid new dimension only clears the changed saw mark, keeps links and invalidates the old quote',
      () async {
    const id = 'measure';
    final legs = await seedReducers(id);
    final mid = legs[1];
    final marks = CutMarkDao();
    for (final s in legs) {
      await marks.mark(projectId: id, segmentId: s.id, part: 1, cutMm: s.cutMm);
    }
    final heats = ComponentHeatDao();
    for (final side in TraceSide.values) {
      await heats.add(
          projectId: id,
          segmentId: mid.id,
          side: side,
          heatNo: side.code,
          imagePath: 'saved.jpg');
    }
    final before = await readCut(id);
    final dao = SegmentDao();
    final change = {
      'id': mid.id,
      'iso_expr': '320+25',
      'iso_mm': 345.0,
      'cut_mm': 345.0
    };
    await expectLater(
        dao.update(change,
            expected: mid, expectedGapMm: before.project.gapMm + 1),
        throwsA(isA<SegmentEditConflict>()));
    expect(await marks.forProject(id), hasLength(3));
    expect(
        await dao.update(change,
            expected: mid, expectedGapMm: before.project.gapMm),
        1);
    await expectLater(
        dao.update({'id': mid.id, 'cut_mm': 310.0}, expected: mid),
        throwsA(isA<SegmentEditConflict>()));
    final after = await readCut(id);
    expect(after.segments.map((e) => e.cutMm), [1000, 345, 600]);
    expect(cutQuoteRevision(after), isNot(cutQuoteRevision(before)));
    expect(
        (await marks.forProject(id)).keys,
        unorderedEquals([
          CutMarkDao.keyOf(legs.first.id, 1),
          CutMarkDao.keyOf(legs.last.id, 1)
        ]));
    expect(
        (await heats.listForProject(id))
            .where((h) => h.segmentId == mid.id && h.imagePath == 'saved.jpg'),
        hasLength(3));
    expect(
        (await bom(id))
            .where((e) => e.category == 'RED')
            .map((e) => e.description),
        unorderedEquals(
            ['Reducer DN100 × DN80 · BW/BW', 'Reducer DN80 × DN50 · BW/BW']));
  });
  test(
      'undo cannot reintroduce a stale reducer after resizing a disconnected pipe',
      () async {
    const id = 'undo';
    final legs = await seedReducers(id);
    await seedReducers('another-project');
    final dao = SegmentDao();
    final snapshot = (await dao.deleteWithSnapshot(legs[1].id))!;
    expect(await dao.update({'id': legs.last.id, 'diameter_mm': 48.3}), 1);
    await expectLater(dao.restore(snapshot), throwsStateError);
    expect(await dao.listForProject(id), hasLength(2));
    expect((await bom('another-project')).where((e) => e.category == 'RED'),
        hasLength(2));
  });

  test(
      'a single pipe cannot resize a shared ISO reducer and leave an old DN on the other leg',
      () async {
    const id = 'resize';
    final legs = await seedReducers(id);
    final mid = legs[1], out = legs.last;
    final heats = ComponentHeatDao();
    final marks = CutMarkDao();
    for (final s in [mid, out]) {
      await marks.mark(projectId: id, segmentId: s.id, part: 1, cutMm: s.cutMm);
      await heats.add(
          projectId: id,
          segmentId: s.id,
          side: s == mid ? TraceSide.end : TraceSide.pipe,
          heatNo: s.id,
          imagePath: 'test.jpg');
    }
    final before = await readCut(id);
    expect(before.segments.map((e) => e.diameterMm), [114.3, 88.9, 60.3]);
    expect(
        (await bom(id))
            .where((e) => e.category == 'RED')
            .map((e) => e.description),
        contains(contains('DN80 × DN50')));
    await expectLater(
        SegmentDao().update({
          'id': out.id,
          'diameter_mm': 48.3,
          'wall_thickness_mm': 3.68,
          'cut_mm': 570
        }),
        throwsStateError);
    final after = await readCut(id);
    expect(cutQuoteRevision(after), cutQuoteRevision(before));
    expect((await heats.listForProject(id)).map((h) => h.segmentId),
        unorderedEquals([mid.id, out.id]));
    expect(await marks.forProject(id), hasLength(2));
    expect(importWeldsFromCutProject(after).welds.where((e) => e.skip == null),
        hasLength(4));
  });
}
