import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/domain/iso_notebook/sketch_to_project.dart';
import 'package:cut_list_app/services/iso_cut_progress.dart';
import 'package:cut_list_app/services/iso_sketch_project_writer.dart';
import '../domain/iso_notebook/sketch_fakes.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/test_database.dart';

const settings = SketchProjectSettings(
  name: 'Two pipes',
  materialGroup: 'SS',
  dn: 100,
  schedule: '40',
  diameterMm: 114.3,
  wallThicknessMm: 6.02,
  stockLengthMm: 6000,
  sawKerfMm: 1,
);
const drawing = IsoDrawingRecord(
    id: 'drawing', name: 'ISO', json: '{}', createdAt: 1, updatedAt: 1);
const source = IsoCutSource(drawing, ['east', 'north']);
SketchProjectPlan plan([String length = '7000']) => planProjectFromSketch(
      pipes: [
        Pipe(Offset.zero, const Offset(128, 0), Dim(length)),
        Pipe(const Offset(128, 0), const Offset(192, 96), Dim('7000')),
      ],
      components: [],
      gapMm: 3,
    );

void main() {
  useTestDatabase();
  late LocalRecordOwner owner;
  late String project;
  late String first;
  Future<IsoCutProgress?> read() => source.load(plan, owner: owner);
  setUp(() async {
    final db = await AppDatabase.get();
    for (final table in ['cut_marks', 'segments', 'projects', 'iso_drawings']) {
      await db.delete(table);
    }
    owner = await LocalRecordOwner.capture();
    await IsoDrawingDao().upsert(drawing);
    project = await createProjectFromSketch(plan(), settings, source: source);
    final rows = await SegmentDao().listForProject(project);
    first = rows.singleWhere((s) => s.label == 'R1').id;
    expect(rows.map((s) => s.cutMm), [7000, 7000]);
    await CutMarkDao()
        .mark(projectId: project, segmentId: first, part: 2, cutMm: 7000);
  });
  test('same CUTs, independent parts, changed title, delete and undo',
      () async {
    final partial = (await read())!;
    expect(partial.changed, isFalse);
    expect(partial.pipes[0], (done: 1, total: 2, complete: false));
    expect(partial.pipes[1]!.done, 0);
    await CutMarkDao()
        .mark(projectId: project, segmentId: first, part: 1, cutMm: 7000);
    await SegmentDao().update({'id': first, 'label': 'R2'});
    expect((await read())!.pipes[0]!.complete, isTrue);
    final snapshot = (await SegmentDao().deleteWithSnapshot(first))!;
    final deleted = (await read())!;
    expect(deleted.changed, isTrue);
    expect(deleted.pipes.keys, [1]);
    await SegmentDao().restore(snapshot);
    expect((await read())!.pipes[0]!.complete, isTrue);
    final whole = await ProjectDao().deleteProjectCascade(project);
    expect(await read(), isNull);
    await ProjectDao().restore(whole);
    expect((await read())!.pipes[0]!.complete, isTrue);
  });
  test(
      'only most recent successful import supplies progress, no fallback on deletion',
      () async {
    final second =
        await createProjectFromSketch(plan(), settings, source: source);
    final result = (await read())!;
    expect(result.project.id, second);
    expect(result.pipes[0]!.done, 0);
    await ProjectDao().deleteProjectCascade(second);
    expect(await read(), isNull);
    expect(await CutMarkDao().forProject(project), isNotEmpty);
  });
  test('stale drawing, material and geometry cannot inherit a completed pipe',
      () async {
    for (final value in ['7100', '7000+0']) {
      final changed = await source.load(() => plan(value), owner: owner);
      expect(changed!.pipes.keys, [1]);
      expect(changed.changed, isTrue);
    }
    final moved = await const IsoCutSource(drawing, ['west', 'north'])
        .load(plan, owner: owner);
    expect(moved!.pipes.keys, [1]);
    await SegmentDao().update({'id': first, 'wall_thickness_mm': 8.0});
    await CutMarkDao()
        .mark(projectId: project, segmentId: first, part: 1, cutMm: 7000);
    expect((await read())!.pipes.keys, [1]);
    await (await AppDatabase.get())
        .update('projects', {'material_group': 'CS'});
    expect((await read())!.pipes, isEmpty);
  });
  test('failed link update rolls back the entire import, retaining old project',
      () async {
    const stale = IsoDrawingRecord(
        id: 'drawing',
        name: 'ISO',
        json: '{"wrong":1}',
        createdAt: 1,
        updatedAt: 2);
    await expectLater(
        createProjectFromSketch(plan(), settings,
            source: const IsoCutSource(stale, ['east', 'north'])),
        throwsStateError);
    expect((await ProjectDao().listAll()).single.id, project);
    expect((await read())!.pipes[0]!.done, 1);
  });
  test('an old drawing and a new one with the same name do not share ticks',
      () async {
    await IsoDrawingDao().deleteById(drawing.id);
    await IsoDrawingDao().upsert(drawing);
    expect(await read(), isNull);
  });
}
