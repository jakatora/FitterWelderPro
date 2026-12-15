import '../models/project.dart';
import '../models/segment.dart';
import '../services/bar_nesting.dart';
import 'local_record_owner.dart';
import 'owned_table.dart';

class SawPlanChanged extends StateError {
  SawPlanChanged() : super('Cut list changed');
}

/// The exact cut list shown to the fitter, checked inside the write
/// transaction. A project may have changed since that screen opened.
class SawSource {
  const SawSource(this.project, this.segment);
  final Project project;
  final Segment segment;

  bool matches(Map<String, Object?> row) =>
      project.id == row['project_id'] &&
      segment.projectId == project.id &&
      segment.id == row['id'] &&
      project.materialGroup == row['material_group'] &&
      project.stockLengthMm == row['stock_length_mm'] &&
      project.gapMm == row['gap_mm'] &&
      segment.diameterMm == row['diameter_mm'] &&
      segment.wallThicknessMm == row['wall_thickness_mm'] &&
      segment.cutMm == row['cut_mm'];

  /// Never infer completion from an equal length, a label or a single tick.
  ({int done, int total, bool complete}) progress(Map<String, double> marks) {
    if (segment.projectId != project.id ||
        !segment.cutMm.isFinite ||
        segment.cutMm <= 0 ||
        !project.stockLengthMm.isFinite ||
        !project.gapMm.isFinite ||
        project.gapMm < 0 ||
        project.stockLengthMm <= 0) {
      throw StateError('Invalid source for cut progress');
    }
    final total = splitCutLengths(segment.cutMm,
            stockLengthMm: project.stockLengthMm, joinGapMm: project.gapMm)
        .length;
    var done = 0;
    for (var part = 1; part <= total; part++) {
      if (CutMarkDao.stillValid(
          marks[CutMarkDao.keyOf(segment.id, part)], segment.cutMm)) {
        done++;
      }
    }
    return (done: done, total: total, complete: done == total);
  }
}

/// Pieces of the cut list ticked off at the saw (schema v23 `cut_marks`),
/// stored locally — the saw is where there is no signal.
///
/// A piece is a segment (stable id) and the part of a split cut (1 when the
/// cut fits one bar). The segment's CUT at the moment of ticking is kept: a
/// segment corrected since then (different CUT) is NOT shown as cut — the
/// piece lying by the saw is the old length.
///
/// v34: ticks belong to the owner of their project.
class CutMarkDao {
  CutMarkDao({Future<LocalRecordOwner> Function()? captureOwner})
      : _projects = OwnedProjects(captureOwner: captureOwner);
  final OwnedProjects _projects;

  static const _owned = OwnedProjects.childOfOwnedProject;

  /// Tolerance for "the same CUT as when it was ticked".
  static const double sameCutToleranceMm = 0.05;

  static String keyOf(String segmentId, int part) => '$segmentId|$part';

  /// `segmentId|part` → CUT (mm) the piece had when it was ticked.
  Future<Map<String, double>> forProject(String projectId) async {
    final (owner, db) = await _projects.ownerAndDb();
    final rows = await db.query('cut_marks',
        where:
            'project_id = ? AND $_owned AND EXISTS (SELECT 1 FROM segments s '
            'WHERE s.id = cut_marks.segment_id AND s.project_id = cut_marks.project_id)',
        whereArgs: [projectId, owner.key]);
    owner.requireCurrent();
    return {
      for (final r in rows)
        keyOf(r['segment_id'] as String, (r['part'] as num).toInt()):
            (r['cut_mm'] as num).toDouble(),
    };
  }

  /// Validate the displayed segments and read their ticks from a single
  /// snapshot. No mixing a stale plan and a new batch of identical lengths.
  Future<Map<String, double>> forPlan(
      Project project, List<Segment> segments) async {
    final (owner, db) = await _projects.ownerAndDb();
    final rows = await db.rawQuery('''
      SELECT s.id, s.project_id, s.cut_mm, s.diameter_mm, s.wall_thickness_mm,
             p.material_group, p.stock_length_mm, p.gap_mm,
             m.part, m.cut_mm AS tick_cut
      FROM segments s JOIN projects p ON p.id = s.project_id
      LEFT JOIN cut_marks m ON m.segment_id = s.id AND m.project_id = s.project_id
      WHERE p.id = ? AND p.owner_scope = ?
    ''', [project.id, owner.key]);
    owner.requireCurrent();
    final expected = {for (final s in segments) s.id: SawSource(project, s)};
    final seen = <String>{};
    final marks = <String, double>{};
    for (final row in rows) {
      final id = row['id'] as String;
      if (seen.add(id) && expected[id]?.matches(row) != true) {
        throw SawPlanChanged();
      }
      final part = row['part'] as int?;
      if (part != null) {
        marks[keyOf(id, part)] = (row['tick_cut'] as num).toDouble();
      }
    }
    if (seen.length != segments.length) throw SawPlanChanged();
    return marks;
  }

  Future<void> mark({
    required String projectId,
    required String segmentId,
    required int part,
    required double cutMm,
    SawSource? expected,
  }) =>
      _setPiece(
          projectId: projectId,
          segmentId: segmentId,
          part: part,
          cutMm: cutMm,
          expected: expected);

  Future<void> unmark(
          {required String segmentId,
          required int part,
          SawSource? expected}) =>
      _setPiece(
          projectId: expected?.project.id,
          segmentId: segmentId,
          part: part,
          cutMm: null,
          expected: expected);

  Future<void> _setPiece({
    required String? projectId,
    required String segmentId,
    required int part,
    required double? cutMm,
    required SawSource? expected,
  }) async {
    final (owner, db) = await _projects.ownerAndDb();
    await db.transaction((txn) async {
      owner.requireCurrent();
      if (projectId != null) {
        await _projects.requireProject(txn, projectId, owner);
      }
      final rows = await txn.rawQuery('''
        SELECT s.id, s.project_id, s.cut_mm, s.diameter_mm, s.wall_thickness_mm,
               p.material_group, p.stock_length_mm, p.gap_mm
        FROM segments s JOIN projects p ON p.id = s.project_id
        WHERE s.id = ? AND p.owner_scope = ?
      ''', [segmentId, owner.key]);
      if (rows.isEmpty && projectId == null) return;
      if (rows.isEmpty ||
          (projectId != null && rows.single['project_id'] != projectId) ||
          (expected != null && !expected.matches(rows.single))) {
        throw SawPlanChanged();
      }
      final row = rows.single;
      final cut = (row['cut_mm'] as num).toDouble();
      final stock = (row['stock_length_mm'] as num).toDouble();
      final gap = (row['gap_mm'] as num).toDouble();
      if (!cut.isFinite ||
          cut <= 0 ||
          !stock.isFinite ||
          stock <= 0 ||
          !gap.isFinite ||
          gap < 0 ||
          (cutMm != null && !stillValid(cutMm, cut)) ||
          part < 1 ||
          part >
              splitCutLengths(cut, stockLengthMm: stock, joinGapMm: gap)
                  .length) {
        throw StateError('Invalid or obsolete cut piece');
      }
      // Never use REPLACE here. Its primary key omits project_id, so a
      // colliding id from a restored project could erase another owner's tick.
      await txn.delete('cut_marks',
          where: 'project_id = ? AND segment_id = ? AND part = ?',
          whereArgs: [row['project_id'], segmentId, part]);
      if (cutMm != null) {
        await txn.insert('cut_marks', {
          'project_id': row['project_id'],
          'segment_id': segmentId,
          'part': part,
          'cut_mm': cut,
          'marked_at': DateTime.now().millisecondsSinceEpoch,
        });
      }
      owner.requireCurrent();
    });
  }

  /// Whether a mark stored at [markedCutMm] still counts for a segment whose
  /// CUT is now [currentCutMm].
  static bool stillValid(double? markedCutMm, double currentCutMm) =>
      markedCutMm != null &&
      (markedCutMm - currentCutMm).abs() <= sameCutToleranceMm;
}
