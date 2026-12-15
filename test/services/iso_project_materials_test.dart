import 'package:cut_list_app/services/heat_traceability.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/models/iso_fitting.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/models/prefab/dim_ref.dart';
import 'package:cut_list_app/models/prefab/end_connection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/domain/iso_notebook/sketch_to_project.dart';
import 'package:cut_list_app/models/material_item.dart';
import 'package:cut_list_app/screens/material_list_screen.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/iso_sketch_project_writer.dart';
import 'package:cut_list_app/services/material_list_builder.dart';
import '../domain/iso_notebook/sketch_fakes.dart';
import '../support/test_database.dart';

const settings = SketchProjectSettings(
  name: 'ISO 01',
  materialGroup: 'CS',
  dn: 100,
  schedule: '40',
  diameterMm: 114.3,
  wallThicknessMm: 6.02,
  stockLengthMm: 6000,
  sawKerfMm: 1,
);
const a = Offset.zero,
    b = Offset(160, 0),
    c = Offset(240, 128),
    d = Offset(320, 0);
Comp elbow(Offset p) => Comp(p, 'elbow90', dn: 100, cteMm: 152);

Future<String> saveIso(List<Pipe> pipes, List<Comp> fittings) async {
  final plan =
      planProjectFromSketch(pipes: pipes, components: fittings, gapMm: 3);
  expect(plan.skipped, isEmpty);
  return createProjectFromSketch(plan, settings);
}

Future<List<MaterialItem>> bom(String id) =>
    MaterialListBuilder(SegmentDao(), ComponentLibraryDao(), ProjectDao())
        .buildForProject(id);
Future<CutProjectWelds> welds(String id) async =>
    importWeldsFromCutProject(CutImportProject(
        project: (await ProjectDao().getById(id))!,
        segments: await SegmentDao().listForProject(id)));

void main() {
  useTestDatabase();
  test('ISO 7310 minus two elbows and gaps, then 6000 + 997 mm of real pipe',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('7310'))], [elbow(a), elbow(b)]);
    final items = await bom(id);
    expect((await SegmentDao().listForProject(id)).single.cutMm, 7000);
    final pipe = items.singleWhere((it) => it.category == 'PIPE');
    expect(pipe.totalLengthMm, 6997);
    expect(pipe.bars, 2);
    expect(pipe.netMassKg, closeTo(112.48021601, 0.000001));
    expect(pipe.joiningWelds, 1);
    expect(bomLine(pipe, english: false), contains('112.48 kg'));
    expect(
        bomLine(pipe, english: true), contains('Additional joining welds: 1'));
    final fitting = items.singleWhere((it) => it.category == 'ELB90');
    expect(fitting.quantity, 2);
    expect(bomLine(fitting, english: false), contains('Kolano 90°'));
    expect(bomLine(fitting, english: true), contains('Elbow 90°'));
    final result = await welds(id);
    expect(result.welds.where((w) => w.skip == null), hasLength(3));
    expect(result.welds.where((w) => w.skip != null), hasLength(2));
  });

  test('one physical tee across three pipe ends and three distinct elbows',
      () async {
    final id = await saveIso([
      Pipe(a, b, Dim('2000')),
      Pipe(b, d, Dim('2000')),
      Pipe(c, b, Dim('2000'))
    ], [
      elbow(a),
      Comp(b, 'tee', dn: 100, cteMm: 105),
      elbow(c),
      elbow(d)
    ]);
    final items = await bom(id);
    expect(items.singleWhere((it) => it.category == 'TEE').quantity, 1);
    expect(items.singleWhere((it) => it.category == 'ELB90').quantity, 3);
    expect(items.where((it) => it.endKind != null), isEmpty);
    final result = await welds(id);
    expect(result.welds.where((w) => w.skip == null), hasLength(6));
    expect(result.welds.where((w) => w.skip != null), hasLength(3));
  });

  test(
      'one tee certificate covers all legs even with a separate run between them',
      () async {
    final id = await saveIso([
      Pipe(a, b, Dim('2000')),
      Pipe(const Offset(0, 320), const Offset(160, 320), Dim('2000')),
      Pipe(b, d, Dim('2000')),
      Pipe(c, b, Dim('2000'))
    ], [
      Comp(b, 'tee', dn: 100, cteMm: 105)
    ]);
    final rows = await SegmentDao().listForProject(id);
    final linked = rows.where((s) => s.isoFittings.isNotEmpty).toList();
    expect(linked, hasLength(3));
    final last = linked.last;
    await ComponentHeatDao().add(
        projectId: id,
        segmentId: last.id,
        side: last.isoFittings.single.side == IsoSide.end
            ? TraceSide.end
            : TraceSide.start,
        heatNo: 'T-312');
    final trace = await loadHeatTrace(id, rows.reversed.toList());
    expect(trace.points, hasLength(5));
    expect(trace.index.unplaced(trace.points), isEmpty);
    final report = trace.report(english: false).single;
    expect(report.place, contains('Trójnik'));
    for (final s in linked) {
      expect(report.segments, contains(s.label!));
      final h = trace.bySegment[s.id]!;
      final start = s.isoFittings.single.side == IsoSide.start;
      expect(start ? h.start : h.end, ['T-312']);
      expect(start ? h.end : h.start, isEmpty);
    }
    expect(
        trace.bySegment[rows.singleWhere((s) => s.isoFittings.isEmpty).id]!
            .isEmpty,
        isTrue);
  });

  test('CSV carries the heat of each end only on the piece that touches it',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('7310'))], [elbow(a), elbow(b)]);
    final rows = await SegmentDao().listForProject(id);
    for (final side in TraceSide.values) {
      await ComponentHeatDao().add(
          projectId: id,
          segmentId: rows.single.id,
          side: side,
          piece:side==TraceSide.pipe?(part:1,lengthMm:6000.0):null,
          heatNo: 'H-${side.code}');

    }
    final trace = await loadHeatTrace(id, rows);
    final csv = buildCutListCsv(
        projectName: 'ISO',
        materialGroup: 'CS',
        stockLengthMm: 6000,
        sawKerfMm: 1,
        segments: rows,
        joinGapMm: 3,
        heats: trace.bySegment);
    expect(csv.split('H-START'), hasLength(2));
    expect(csv.split('H-END'), hasLength(2));
    expect(csv.split('H-PIPE'), hasLength(2));
    expect(csv.split('\n').singleWhere((s) => s.contains('H-START')),
        endsWith(';H-START;H-PIPE;'));
    expect(csv.split('\n').singleWhere((s) => s.contains('H-END')),
        endsWith(';;;H-END'));
  });

  test('replacing a fitting keeps its photo unassigned, never on a new end',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('2000'))], [elbow(a), elbow(b)]);
    final dao = ComponentHeatDao();
    final s = (await SegmentDao().listForProject(id)).single;
    for (final side in TraceSide.values) {
      await dao.add(
          projectId: id,
          segmentId: s.id,
          side: side,
          heatNo: side.code,
          imagePath: 'qa.jpg');
    }
    Future<HeatTrace> reload() async =>
        loadHeatTrace(id, await SegmentDao().listForProject(id));
    await SegmentDao().update({'id': s.id, 'label': 'AB', 'cut_mm': 1250.0});
    expect((await reload()).index.unplaced((await reload()).points), isEmpty);
    await SegmentDao().update({'id': s.id, 'start_value_mm': 114.0});
    var trace = await reload();
    final lost = trace.index.unplaced(trace.points).single;
    expect(lost.imagePath, 'qa.jpg');
    expect(lost.heatNo, 'START');
    expect(trace.bySegment[s.id]!.start, isEmpty);
    expect(trace.bySegment[s.id]!.end, ['END']);
    await SegmentDao().update({'id': s.id, 'wall_thickness_mm': 8.0});
    trace = await reload();
    expect(trace.bySegment[s.id]!.pipe, isEmpty);
    expect(trace.index.unplaced(trace.points), hasLength(2));
    await SegmentDao().update({'id': s.id, 'diameter_mm': 168.3});
    trace = await reload();
    expect(trace.index.unplaced(trace.points), hasLength(3));
  });

  test('a heat cannot reference another project even for the same owner',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('2000'))], [elbow(a)]);
    final other = await saveIso([Pipe(a, b, Dim('2000'))], [elbow(a)]);
    final dao = ComponentHeatDao();
    final s = (await SegmentDao().listForProject(id)).single;
    await expectLater(
        dao.add(
            projectId: other,
            segmentId: s.id,
            side: TraceSide.pipe,
            heatNo: 'BAD'),
        throwsStateError);
    expect(await dao.listForProject(other), isEmpty);
    final h = await dao.add(
        projectId: id, segmentId: s.id, side: TraceSide.pipe, heatNo: 'P-1');
    final foreign = (await SegmentDao().listForProject(other)).single;
    expect(
        await dao.reassign(h, segmentId: foreign.id, side: TraceSide.pipe), 0);
    expect((await dao.listForProject(id)).single.segmentId, s.id);
    await SegmentDao().update({'id': s.id, 'wall_thickness_mm': 8.0});
    final old = (await dao.listForProject(id)).single;
    expect(old.segmentId, isNull);
    expect(
        await dao.reassign(h, segmentId: foreign.id, side: TraceSide.pipe), 0);
    expect(
        await dao.reassign(h,
            segmentId: s.id, side: TraceSide.pipe, expectedSegment: s),
        0);
    await expectLater(
        dao.add(
            projectId: id,
            segmentId: s.id,
            side: TraceSide.pipe,
            heatNo: 'STALE',
            expectedSegment: s),
        throwsStateError);
    final current = (await SegmentDao().listForProject(id)).single;
    expect(current.startKind, 'logical',
        reason: 'the importer begins at the open end');
    expect(await dao.reassign(h, segmentId: s.id, side: TraceSide.start), 0);
    await dao.update(h, heatNo: 'P-2');
    expect(
        await dao.reassign(h,
            segmentId: s.id, side: TraceSide.pipe, expected: old),
        0);
    final edited = (await dao.listForProject(id)).single;
    expect(
        await dao.reassign(h,
            segmentId: s.id,
            side: TraceSide.pipe,
            expectedSegment: current,
            expected: edited),
        1);
    expect(
        await dao.reassign(h,
            segmentId: s.id, side: TraceSide.end, expected: edited),
        0);
    final result = (await dao.listForProject(id)).single;
    expect(result.heatNo, 'P-2');
    expect(result.side, TraceSide.pipe);
    expect(result.componentKey, '${s.id}_PIPE');
  });

  test('undo restores the original heat while the assignment sheet is open',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('2000')), Pipe(c, d, Dim('2000'))],
        [elbow(a), elbow(c)]);
    final dao = ComponentHeatDao();
    final segments = SegmentDao();
    final rows = await segments.listForProject(id);
    final entry = await dao.add(
        projectId: id,
        segmentId: rows.first.id,
        side: TraceSide.pipe,
        heatNo: 'H-ORIGINAL');
    final removed = await segments.deleteWithSnapshot(rows.first.id);
    final trace = await loadHeatTrace(id, await segments.listForProject(id));
    final orphan = trace.index.unplaced(trace.points).single;
    await segments.restore(removed!);
    expect(
        await dao.reassign(entry,
            segmentId: rows.last.id,
            side: TraceSide.pipe,
            expectedSegment: rows.last,
            expected: orphan),
        0);
    final restored = await loadHeatTrace(id, await segments.listForProject(id));
    expect(restored.bySegment[rows.first.id]!.pipe, ['H-ORIGINAL']);
    expect(restored.bySegment[rows.last.id]!.pipe, isEmpty);
    await expectLater(loadHeatTrace('other', rows), throwsStateError);
  });

  test('two disconnected runs keep all four elbows and heat locations',
      () async {
    final id = await saveIso([Pipe(a, b, Dim('2000')), Pipe(c, d, Dim('2000'))],
        [elbow(a), elbow(b), elbow(c), elbow(d)]);
    final rows = await SegmentDao().listForProject(id);
    expect((await bom(id)).singleWhere((it) => it.category == 'ELB90').quantity,
        4);
    final points = traceabilityPoints(rows);
    expect(points, hasLength(6));
    expect(tracePlaceLabel(points.first, english: false, typeOf: (_) => null),
        contains('Kolano 90°'));
    await SegmentDao().update({'id': rows.first.id, 'label': 'ISO R-01'});
    expect((await bom(id)).singleWhere((it) => it.category == 'ELB90').quantity,
        4);
    await SegmentDao().update(
        {'id': rows.first.id, 'start_kind': 'logical', 'start_value_mm': 0.0});
    expect((await bom(id)).singleWhere((it) => it.category == 'ELB90').quantity,
        3);
  });

  test('shared elbow has two welds, one item, no free ports', () async {
    final id = await saveIso(
        [Pipe(a, b, Dim('1000')), Pipe(c, b, Dim('1500'))], [elbow(b)]);
    expect((await bom(id)).singleWhere((it) => it.category == 'ELB90').quantity,
        1);
    expect((await welds(id)).welds, hasLength(2));
    expect(traceabilityPoints(await SegmentDao().listForProject(id)),
        hasLength(3));
  });

  test('flange and valve remain distinct and require joint choice in preview',
      () async {
    final id = await saveIso([
      Pipe(a, b, Dim('2000', ref: DimRef.faceToFace))
    ], [
      Comp(a, 'flange', dn: 100, physicalLengthMm: 60),
      Comp(b, 'ballValve', dn: 100, physicalLengthMm: 220),
    ]);
    final items = await bom(id);
    expect(items.map((e) => e.category), ['PIPE', 'FLANGE', 'VALVE']);
    expect(bomLine(items.last, english: false),
        contains('Zawór kulowy DN100 · L 220 mm'));
    final result = await welds(id);
    expect(result.flangeEnds, 1);
    expect(result.valveEnds, 1);
    expect(result.welds.where((w) => w.skip == null), isEmpty);
    final confirmed = importWeldsFromCutProject(
        CutImportProject(
            project: (await ProjectDao().getById(id))!,
            segments: await SegmentDao().listForProject(id)),
        options: const CutImportOptions(
            flanges: CutEndJoint.butt, valves: CutEndJoint.none));
    expect(confirmed.welds, hasLength(1));
    expect(confirmed.welds.single.skip, isNull);
  });

  test('a threaded valve is material but has no priced weld', () async {
    final id = await saveIso([
      Pipe(a, b, Dim('1000', ref: DimRef.faceToFace))
    ], [
      Comp(b, 'gateValve',
          dn: 100,
          physicalLengthMm: 200,
          endA: EndConnection.threaded,
          endB: EndConnection.threaded),
    ]);
    final items = await bom(id);
    expect(bomLine(items.last, english: true),
        contains('Gate valve DN100 · L 200 mm · TH/TH'));
    expect((await welds(id)).welds, isEmpty);
  });

  test('inline body is on the BOM, without inventing welding positions',
      () async {
    final id = await saveIso([
      Pipe(a, b, Dim('2000'))
    ], [
      elbow(a),
      elbow(b),
      Comp(const Offset(80, 0), 'globeValve', dn: 100, physicalLengthMm: 220),
    ]);
    final items = await bom(id);
    expect(items.singleWhere((it) => it.category == 'VALVE').quantity, 1);
    expect(items.first.totalLengthMm, 1470);
    expect((await welds(id)).welds.where((w) => w.skip == null), hasLength(2));
  });
}
