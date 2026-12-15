import 'package:cut_list_app/services/heat_traceability.dart';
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
