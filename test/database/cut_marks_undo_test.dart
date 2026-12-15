// Odhaczanie uciętych kawałków (v23 cut_marks) i Cofnij usunięcia segmentu.
//
// Było: usunięcie segmentu „nie do cofnięcia”, a listy cięć nie dało się
// odhaczać przy pile (nic nie pamiętało, co już ucięte).

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/models/project.dart';

import '../support/test_database.dart';

Map<String, Object?> _row(String id, int seq, {double cut = 1000}) => {
      'id': id,
      'project_id': 'p-undo',
      'seq_no': seq,
      'diameter_mm': 114.3,
      'wall_thickness_mm': 3.05,
      'start_kind': 'logical',
      'start_library_id': null,
      'start_value_mm': 0.0,
      'end_kind': 'logical',
      'end_library_id': null,
      'end_value_mm': 0.0,
      'iso_ref': 'OPEN|OPEN',
      'iso_expr': '$cut',
      'iso_mm': cut,
      'cut_mm': cut,
      'created_at': 1,
      'updated_at': 1,
    };

void main() {
  useTestDatabase();
  final segments = SegmentDao();
  final marks = CutMarkDao();

  setUp(() async {
    final db = await AppDatabase.get();
    for (final t in ['segments', 'cut_marks', 'projects', 'component_heats']) {
      await db.delete(t);
    }
  });

  test('odhaczenie zapisuje się i znika po zmianie CUT segmentu', () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1));
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000);
    final m = await marks.forProject('p-undo');
    expect(CutMarkDao.stillValid(m[CutMarkDao.keyOf('s1', 1)], 1000), isTrue);
    expect(CutMarkDao.stillValid(m[CutMarkDao.keyOf('s1', 1)], 1003), isFalse,
        reason: 'segment poprawiony — kawałek przy pile ma starą długość');
    expect(CutMarkDao.stillValid(m[CutMarkDao.keyOf('s1', 2)], 1000), isFalse);

    await marks.unmark(segmentId: 's1', part: 1);
    expect(await marks.forProject('p-undo'), isEmpty);
  });

  test('Cofnij usunięcia: ten sam id i numer; zajęty numer → na koniec',
      () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1));
    await segments.insert(_row('s2', 2));

    final snap = await segments.deleteWithSnapshot('s2');
    expect(snap, isNotNull);
    expect(await segments.listForProject('p-undo'), hasLength(1));

    expect(await segments.restore(snap!), 2);
    final back = await segments.listForProject('p-undo');
    expect(back.map((s) => (s.id, s.seqNo)), [('s1', 1), ('s2', 2)]);

    // Usunięty ostatni, w międzyczasie dodany nowy z tym samym numerem.
    final again = await segments.deleteWithSnapshot('s2');
    await segments.insert(_row('s3', 2));
    expect(await segments.restore(again!), 3);
    expect(
        (await segments.listForProject('p-undo')).map((s) => (s.id, s.seqNo)),
        [('s1', 1), ('s3', 2), ('s2', 3)]);
  });

  test('usunięcie projektu zabiera odhaczenia, Cofnij je przywraca', () async {
    final dao = ProjectDao();
    await dao.insert(Project(
      id: 'p-undo',
      name: 'X',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 3.05,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: 0,
      createdAt: 1,
      updatedAt: 1,
    ));
    await segments.insert(_row('s1', 1));
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000);
    final deleted = await dao.deleteProjectCascade('p-undo');
    expect(await marks.forProject('p-undo'), isEmpty);
    await dao.restore(deleted);
    expect(await marks.forProject('p-undo'), hasLength(1));
  });

  for (final change in {
    'diameter_mm': 88.9,
    'wall_thickness_mm': 4.0,
    'cut_mm': 980.0,
  }.entries) {
    test(
        'two equal pipes: changing ${change.key} retires only that pipe even on reverting',
        () async {
      await insertTestProject('p-undo');
      for (final seq in [1, 2]) {
        await segments.insert(_row('s$seq', seq));
        await marks.mark(
            projectId: 'p-undo', segmentId: 's$seq', part: 1, cutMm: 1000);
      }
      await segments.update({'id': 's1', 'label': 'R2', 'spool_id': 'SP-02'});
      expect(await marks.forProject('p-undo'), hasLength(2));
      await segments.update({'id': 's1', change.key: change.value});
      expect(await marks.forProject('p-undo'), {'s2|1': 1000});
      await segments.update(_row('s1', 1));
      expect(await marks.forProject('p-undo'), {'s2|1': 1000});
    });
  }

  test('a different project cannot overwrite a tick using the same segment ID',
      () async {
    await insertTestProject('p-undo');
    await insertTestProject('p-other');
    await segments.insert(_row('s1', 1));
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000);
    await expectLater(
        marks.mark(projectId: 'p-other', segmentId: 's1', part: 1, cutMm: 1000),
        throwsStateError);
    expect(await marks.forProject('p-undo'), {'s1|1': 1000});
    expect(await marks.forProject('p-other'), isEmpty);
  });

  test('no ticks for missing, stale, or impossible pieces', () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1));
    for (final part in [-1, 0, 2]) {
      await expectLater(
          marks.mark(
              projectId: 'p-undo', segmentId: 's1', part: part, cutMm: 1000),
          throwsStateError);
    }
    await expectLater(
        marks.mark(projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1001),
        throwsStateError);
    await segments.deleteById('s1');
    await expectLater(
        marks.mark(projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000),
        throwsStateError);
    expect(await marks.forProject('p-undo'), isEmpty);
  });

  test('split pipe 7000 mm, 3 mm gap: both 6000 and 997 required', () async {
    await insertTestProject('p-undo');
    await ProjectDao().updateSettings('p-undo',
        name: 'Split', stockLengthMm: 6000, sawKerfMm: 1, gapMm: 3);
    await segments.insert(_row('s1', 1, cut: 7000));
    final source = SawSource((await ProjectDao().getById('p-undo'))!,
        (await segments.listForProject('p-undo')).single);
    for (final part in [2, 1]) {
      await marks.mark(
          projectId: 'p-undo',
          segmentId: 's1',
          part: part,
          cutMm: 7000,
          expected: source);
      expect(source.progress(await marks.forProject('p-undo')),
          (done: 3 - part, total: 2, complete: part == 1));
    }
    expect(
        source.progress(
            {'s1|1': 7000, 's1|2': 6999, 's1|3': 7000, 's2|2': 7000}).complete,
        isFalse);
    await ProjectDao().updateSettings('p-undo',
        name: 'Split', stockLengthMm: 4000, sawKerfMm: 1, gapMm: 3);
    await expectLater(
        marks.mark(
            projectId: 'p-undo',
            segmentId: 's1',
            part: 2,
            cutMm: 7000,
            expected: source),
        throwsStateError);
    expect(await marks.forProject('p-undo'), isEmpty);
  });

  test('stale saw screen can neither set nor remove ticks on resized pipe',
      () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1));
    final source = SawSource((await ProjectDao().getById('p-undo'))!,
        (await segments.listForProject('p-undo')).single);
    await segments.update({'id': 's1', 'wall_thickness_mm': 4.0});
    await expectLater(
        marks.mark(
            projectId: 'p-undo',
            segmentId: 's1',
            part: 1,
            cutMm: 1000,
            expected: source),
        throwsStateError);
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000);
    await expectLater(marks.unmark(segmentId: 's1', part: 1, expected: source),
        throwsStateError);
    expect(await marks.forProject('p-undo'), {'s1|1': 1000});
  });

  test(
      'undo restores the correct tick after renumbering, never after a new split',
      () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1, cut: 7000));
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 2, cutMm: 7000);
    final snap = (await segments.deleteWithSnapshot('s1'))!;
    final db = await AppDatabase.get();
    expect(await db.query('cut_marks'), isEmpty);
    await segments.insert(_row('s2', 1, cut: 7000));
    expect(await segments.restore(snap), 2);
    expect(await marks.forProject('p-undo'), {'s1|2': 7000});
    final again = (await segments.deleteWithSnapshot('s1'))!;
    await ProjectDao().updateSettings('p-undo',
        name: 'Split', stockLengthMm: 4000, sawKerfMm: 1, gapMm: 0);
    await segments.restore(again);
    expect(await marks.forProject('p-undo'), isEmpty);
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 2, cutMm: 7000);
    await segments.deleteAllForProject('p-undo');
    expect(await db.query('cut_marks'), isEmpty);
  });

  test('small edits are compared to the tick and a failed edit preserves it',
      () async {
    await insertTestProject('p-undo');
    await segments.insert(_row('s1', 1));
    await marks.mark(
        projectId: 'p-undo', segmentId: 's1', part: 1, cutMm: 1000);
    await expectLater(
        segments.update({'id': 's1', 'cut_mm': 950, 'iso_mm': null}),
        throwsA(isA<DatabaseException>()));
    expect(await marks.forProject('p-undo'), {'s1|1': 1000});
    await segments.update({'id': 's1', 'cut_mm': 1000.04});
    expect(await marks.forProject('p-undo'), {'s1|1': 1000});
    await segments.update({'id': 's1', 'cut_mm': 1000.08});
    await segments.update({'id': 's1', 'cut_mm': 1000.04});
    expect(await marks.forProject('p-undo'), isEmpty);
  });
}
