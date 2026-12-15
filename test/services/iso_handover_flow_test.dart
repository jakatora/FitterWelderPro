import 'dart:io';
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/iso_notebook/sketch_to_project.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_process.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/services/cut_handover.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/heat_traceability.dart';
import 'package:cut_list_app/services/iso_cut_progress.dart';
import 'package:cut_list_app/services/iso_sketch_project_writer.dart';
import 'package:cut_list_app/services/material_list_builder.dart';
import '../domain/iso_notebook/sketch_fakes.dart';
import '../support/test_account.dart';

void main() {
  late String path;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('fwp_offline_work_');
    path = '${dir.path}/job.db';
    await AppDatabase.configureForTesting(path);
    addTearDown(() async {
      await AppDatabase.clearTestingConfiguration();
      await dir.delete(recursive: true);
    });
  });
  const drawing = IsoDrawingRecord(
      id: 'drawing', name: 'ISO-42', json: '{}', createdAt: 1, updatedAt: 1);
  const source = IsoCutSource(drawing, ['east']);
  SketchProjectPlan plan() => planProjectFromSketch(pipes: [
        Pipe(Offset.zero, const Offset(160, 0), Dim('7310'))
      ], components: [
        for (final pos in [Offset.zero, const Offset(160, 0)])
          Comp(pos, 'elbow90', dn: 100, cteMm: 152)
      ], gapMm: 3);
  Future<String> make() async {
    await IsoDrawingDao().upsert(drawing);
    return createProjectFromSketch(
        plan(),
        const SketchProjectSettings(
            name: 'Skid 27',
            materialGroup: 'CS',
            dn: 100,
            schedule: '40',
            diameterMm: 114.3,
            wallThicknessMm: 6.02,
            stockLengthMm: 6000,
            sawKerfMm: 1),
        source: source);
  }

  test(
      'ISO to saw, material, quote, weld and handover after physical SQLite reopen',
      () async {
    final owner = await LocalRecordOwner.capture();
    final id = await make();
    final original = (await loadCutProjectsForImport()).single;
    final pipe = original.segments.single;
    expect(pipe.cutMm, 7310 - 152 * 2 - 3 * 2);
    final available = importWeldsFromCutProject(original);
    final preview =
        planQuoteImport(available.welds, defaultPosition: WeldPosition.pa);
    expect(preview.weldCount, 3);
    final hash = cutQuoteRevision(original);
    final joints = quoteJointsFromImport(preview,
        selected: {preview.groups.single.key},
        newId: () => 'j',
        cut: (project: id, revision: hash, gap: original.project.gapMm));
    final quote = WeldQuote(
        id: 'q',
        number: 'Q-27',
        site: QuoteSite.shop,
        material: QuoteMaterial.carbon,
        createdAt: 1,
        updatedAt: 1,
        joints: joints);
    await WeldQuoteDao().save(quote);
    for (final i in [1, 2]) {
      await CutMarkDao().mark(
          projectId: id,
          segmentId: pipe.id,
          part: i,
          cutMm: 7000,
          expected: SawSource(original.project, pipe));
    }
    for (final side in TraceSide.values) {
      await ComponentHeatDao().add(
          projectId: id,
          segmentId: pipe.id,
          side: side,
          piece: side == TraceSide.pipe ? (part: 1, lengthMm: 6000.0) : null,
          heatNo: 'H-${side.code}',
          expectedSegment: pipe);
    }
    await ComponentHeatDao().add(
        projectId: id,
        segmentId: pipe.id,
        side: TraceSide.pipe,
        piece: (part: 2, lengthMm: 997.0),
        heatNo: 'H-SECOND',
        expectedSegment: pipe);
    for (final i in [1, 2, 3]) {
      await WeldJournalDao().insert(WeldEntry.fromRow({
        'id': 'j$i',
        'project_id': id,
        'project_name': 'Skid 27',
        'weld_no': 'W-$i',
        'status': i == 3 ? 'PENDING' : 'OK',
        'ndt_vt_scope': 'REQ',
        if (i != 3) 'ndt_vt_result': 'OK'
      }));
    }
    await AppDatabase.configureForTesting(path);
    expect(await File(path).length(), greaterThan(100));
    final reloaded =
        IsoCutSource((await IsoDrawingDao().latest())!, source.geometry);
    final iso = (await reloaded.load(plan, owner: owner))!;
    expect(iso.changed, isFalse);
    expect(iso.pipes[0], (done: 2, total: 2, complete: true));
    final bom = await MaterialListBuilder(
            SegmentDao(), ComponentLibraryDao(), ProjectDao())
        .buildForProject(id);
    final stock = bom.singleWhere((e) => e.category == 'PIPE');
    expect(stock.totalLengthMm, 6000 + 997);
    expect(stock.netMassKg,
        closeTo(math.pi * 6.02 * (114.3 - 6.02) * 6997 * 7850 / 1e9, 1e-6));
    expect(stock.joiningWelds, 1);
    expect(bom.singleWhere((e) => e.category == 'ELB90').quantity, 2);
    final rows = await SegmentDao().listForProject(id);
    final trace = await loadHeatTrace(id, rows);
    final csv = buildCutListCsv(
        projectName: 'Skid 27',
        materialGroup: 'CS',
        stockLengthMm: 6000,
        sawKerfMm: 1,
        joinGapMm: 3,
        segments: rows,
        heats: trace.bySegment);
    expect(csv.split('H-START').length, 2);
    expect(csv.split('H-END').length, 2);
    expect(csv.split(';997;').length, 2);
    expect(csv.split('H-PIPE'), hasLength(2));
    expect(csv.split('H-SECOND'), hasLength(2));
    expect(csv.split('\n').singleWhere((s) => s.contains(';997;')),
        endsWith(';;H-SECOND;H-END'));
    expect(csv.split('\n').singleWhere((s) => s.contains('H-START')),
        endsWith(';H-START;H-PIPE;'));
    expect(
        trace
            .report(english: true)
            .singleWhere((r) => r.heats == 'H-SECOND')
            .line,
        contains('997 mm'));
    final saved = (await WeldQuoteDao().byId('q'))!;
    final review =
        CutQuoteReview((await loadCutProjectsForImport()).single, saved);
    expect(review.changed, isFalse);
    expect(review.remaining(available).where((w) => w.skip == null), isEmpty);
    final totals = computeQuote(saved);
    expect(totals.weldCount, 3);
    // Three TIG roots, deposited mass from a separate geometry check.
    const kg = 0.10542373624788112;
    const litres = kg / 0.5 * 60 * 10 * 1.15;
    expect(
        totals.byProcess[QuoteProcess.tig]!.shieldGasL, closeTo(litres, 1e-8));
    expect(totals.costs[QuoteCostKind.shieldGas], (litres * 3).round());
    expect(totals.netGrosze, 25023 + 3753 + 2878);
    expect(totals.grossGrosze, (31654 * 1.23).round());
    final view = await CutHandover.load(id, owner);
    expect((view.cut, view.pieces, view.places, view.missingHeats.length),
        (2, 2, 4, 0));
    expect(view.ok, 2);
    expect(view.pending, ['W-3']);
    expect(view.dueTests, ['W-3 · VT']);
    // Revision changes the cut to 6998, with a second 994 mm piece.
    await ProjectDao().updateSettings(id,
        name: 'Skid 27', stockLengthMm: 6000, sawKerfMm: 1, gapMm: 4);
    await AppDatabase.configureForTesting(path);
    expect((await SegmentDao().listForProject(id)).single.cutMm, 6998);
    expect((await reloaded.load(plan, owner: owner))!.changed, isTrue);
    expect((await readCutRevisions({id}))[id], isNot(hash));
    final changed = await CutHandover.load(id, owner);
    expect(changed.cut, 0);
    expect(changed.unplaced, 1);
    expect(changed.missingHeats.single.piece, (part: 2, lengthMm: 994.0));
    await expectLater(
        ComponentHeatDao().add(
            projectId: id,
            segmentId: pipe.id,
            side: TraceSide.pipe,
            piece: (part: 2, lengthMm: 997.0),
            heatNo: 'STALE'),
        throwsStateError);
    expect(changed.welds, hasLength(3));
    expect((await WeldQuoteDao().byId('q'))!.joints.single.gapMm, 3);
  });
  test(
      'Equal pieces remain distinct, legacy heat requires reassignment and stale picker cannot assign',
      () async {
    final id = await make();
    final pipe = (await SegmentDao().listForProject(id)).single;
    final db = await AppDatabase.get();
    await SegmentDao().update({'id': pipe.id, 'cut_mm': 12003.0});
    await db.insert('component_heats', {
      'id': 'legacy',
      'project_id': id,
      'segment_id': pipe.id,
      'side': 'PIPE',
      'component_key': '${pipe.id}_PIPE',
      'heat_no': 'H-123',
      'created_at': 1
    });
    Future<HeatTrace> trace() async =>
        loadHeatTrace(id, await SegmentDao().listForProject(id));
    final start = await trace();
    final old = start.index.unplaced(start.points).single;
    expect(old.heatNo, 'H-123');
    final parts = start.points.where((p) => p.side == TraceSide.pipe).toList();
    expect(parts.map((p) => p.piece?.lengthMm), [6000, 6000]);
    expect(start.bySegment[pipe.id]!.isEmpty, isTrue);
    final dao = ComponentHeatDao();
    expect(
        await dao.reassign(old.id,
            segmentId: pipe.id,
            side: TraceSide.pipe,
            piece: parts[1].piece,
            expected: old,
            expectedSegment: parts[1].segment),
        1);
    final edited = await trace();
    expect(edited.index.forPoint(parts.first), isEmpty);
    expect(edited.index.forPoint(parts.last).single.heatNo, 'H-123');
    await ProjectDao().updateSettings(id,
        name: 'Skid 27', stockLengthMm: 5000, sawKerfMm: 1, gapMm: 3);
    final changed = await trace();
    expect(changed.index.unplaced(changed.points).single.id, old.id);
    await expectLater(
        dao.add(
            projectId: id,
            segmentId: pipe.id,
            side: TraceSide.pipe,
            piece: parts.first.piece,
            expectedSegment: parts.first.segment,
            heatNo: 'BAD'),
        throwsStateError);
    await ProjectDao().updateSettings(id,
        name: 'Skid 27', stockLengthMm: 6000, sawKerfMm: 1, gapMm: 3);
    final restored = await trace();
    expect(restored.index.unplaced(restored.points).single.id, old.id);
  });
}
