import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../models/segment.dart';
import '../models/scan_omissions.dart';
import '../models/iso_fitting.dart';
import 'cut_mark_dao.dart';
import 'local_record_owner.dart';
import 'owned_table.dart';

/// In-memory only. A deleted piece must not leave live saw ticks behind.
class DeletedSegment {
  const DeletedSegment._(this._owner, this._row, this._marks, this._project, this._neighbours);
  final LocalRecordOwner _owner;
  final Map<String, Object?> _row;
  final List<Map<String, Object?>> _marks;
  final Map<String, Object?> _project;
  final Map<String, num> _neighbours;
}

class SegmentEditConflict implements Exception {
  const SegmentEditConflict();
}

/// Segmenty listy cięć. v34: należą do właściciela projektu — każdy odczyt
/// i zapis dotyczy wyłącznie projektów bieżącego konta.
class SegmentDao {
  SegmentDao({Future<LocalRecordOwner> Function()? captureOwner})
      : _projects = OwnedProjects(captureOwner: captureOwner);
  final OwnedProjects _projects;

  static const _owned = OwnedProjects.childOfOwnedProject;

  Future<int> nextSeqNo(String projectId) async {
    final (owner, db) = await _projects.ownerAndDb();
    await _projects.requireProject(db, projectId, owner);
    return _nextNumber(db, projectId, owner);
  }

  // Even an omitted final run owns its original number. Do not mark a
  // manual addition as the item the import notice says was left out.
  static Future<int> _nextNumber(
      DatabaseExecutor db, String projectId, LocalRecordOwner owner) async {
    final rows = await db.rawQuery(
      'SELECT scan_omissions, (SELECT COALESCE(MAX(seq_no), 0) '
      'FROM segments WHERE project_id = p.id) AS m '
      'FROM projects p WHERE p.id = ? AND p.owner_scope = ?',
      [projectId, owner.key],
    );
    owner.requireCurrent();
    final row = rows.single;
    final reserved = ScanOmissions.decode(row['scan_omissions'])?.total ?? 0;
    final current = (row['m'] as num).toInt();
    return (current > reserved ? current : reserved) + 1;
  }

  Future<void> insert(Map<String, Object?> row, {bool touchProject = false}) async {
    final (owner, db) = await _projects.ownerAndDb();
    await db.transaction((txn) async {
      owner.requireCurrent();
      await _projects.requireProject(txn, row['project_id'] as String, owner);
      await txn.insert('segments', normalizeIdentity(row));
      if (touchProject) {
        await txn.update('projects', {'updated_at': row['updated_at'] ?? DateTime.now().millisecondsSinceEpoch},
            where: 'id = ?', whereArgs: [row['project_id']]);
      }
      owner.requireCurrent();
    });
  }

  /// `label` / `spool_id` (schema v22) trimmed, blank stored as NULL — a
  /// piece mark of "  " must not show up as a label on the saw list. Other
  /// columns pass through untouched; a row without those keys is unchanged.
  static Map<String, Object?> normalizeIdentity(Map<String, Object?> row) {
    if (!row.containsKey('label') && !row.containsKey('spool_id')) return row;
    final out = Map<String, Object?>.from(row);
    for (final key in const ['label', 'spool_id']) {
      if (!out.containsKey(key)) continue;
      final v = out[key];
      final t = v is String ? v.trim() : null;
      out[key] = (t == null || t.isEmpty) ? null : t;
    }
    return out;
  }

  // Fitting ordinals are local to the project. Non-adjacent rows can
  // describe the same reducer or tee, including a branch inside a run.
  static Future<Map<String, num>> _linkedDiameters(
      DatabaseExecutor txn, Map<String, Object?> row) async {
    final ids = IsoFitting.decode(row['iso_fittings']).map((f) => f.index).toSet();
    if (ids.isEmpty) return const {};
    final peers = await txn.query('segments',
        columns: ['id', 'iso_fittings', 'diameter_mm'],
        where: 'project_id = ? AND id != ? AND iso_fittings IS NOT NULL',
        whereArgs: [row['project_id'], row['id']]);
    return {
      for (final peer in peers)
        if (IsoFitting.decode(peer['iso_fittings']).any((f) => ids.contains(f.index)))
          peer['id'] as String: peer['diameter_mm'] as num,
    };
  }

  /// Overwrites an existing segment in place, matched on `row['id']`.
  ///
  /// The DAO had no update at all, so a mistyped ISO dimension could only be
  /// fixed by deleting the segment and rebuilding its whole sequence from the
  /// palette — and deleting also punched a hole in the seq_no numbering that
  /// the cut list and the PDF are ordered by.
  ///
  /// [row] takes the same shape as [insert] so a caller can build one map and
  /// choose insert-or-update. Four columns are dropped from the payload on
  /// purpose: `id` and `project_id` are the row's identity, `seq_no` fixes its
  /// place in the cut list (a correction must never renumber a sheet the
  /// fitter is already cutting from, and the table's UNIQUE(project_id,
  /// seq_no) would reject a clash anyway), and `created_at` records when the
  /// segment was first measured.
  ///
  /// Returns the number of rows changed — 0 means the segment is no longer
  /// there (deleted on another screen in the meantime) or belongs to another
  /// account, which the caller must not report as a successful save.
  Future<int> update(Map<String, Object?> row,
      {bool touchProject = false, Segment? expected, double? expectedGapMm}) async {
    final (owner, db) = await _projects.ownerAndDb();
    final id = row['id'] as String;
    final values = Map<String, Object?>.from(normalizeIdentity(row))
      ..remove('id')
      ..remove('project_id')
      ..remove('seq_no')
      ..remove('created_at');
    return db.transaction((txn) async {
      owner.requireCurrent();
      final rows = await txn.query('segments',
          where: 'id = ? AND $_owned', whereArgs: [id, owner.key]);
      if (rows.isEmpty) return 0;
      final before = rows.single;
      final projectId = before['project_id'];
      bool resized(String key) => values.containsKey(key) &&
          ((values[key] as num) - (before[key] as num)).abs() > 1e-8;
      if (expected != null) {
        final current = Segment.fromRow(before);
        if (expected.id != id || expected.projectId != projectId ||
            expected.seqNo != current.seqNo || expected.createdAt != current.createdAt ||
            expected.updatedAt != current.updatedAt || expected.label != current.label ||
            expected.spoolId != current.spoolId || expected.isoExpr != current.isoExpr ||
            expected.isoMm != current.isoMm || expected.isoRef != current.isoRef ||
            expected.cutMm != current.cutMm || expected.diameterMm != current.diameterMm ||
            expected.wallThicknessMm != current.wallThicknessMm ||
            expected.startKind != current.startKind || expected.endKind != current.endKind ||
            expected.startValueMm != current.startValueMm || expected.endValueMm != current.endValueMm ||
            expected.startLibraryId != current.startLibraryId || expected.endLibraryId != current.endLibraryId ||
            IsoFitting.encode(expected.isoFittings) != IsoFitting.encode(current.isoFittings)) {
          throw const SegmentEditConflict();
        }
      }
      if (expectedGapMm != null) {
        final project = (await txn.query('projects', columns: ['gap_mm'],
            where: 'id = ?', whereArgs: [projectId])).single;
        if (project['gap_mm'] != expectedGapMm) throw const SegmentEditConflict();
      }
      // A diameter change needs a new, checked specification on ALL ports.
      // Updating a single pipe would leave the old DN on the order.
      if (resized('diameter_mm') && (await _linkedDiameters(txn, before)).isNotEmpty) {
        throw StateError('Resize shared fittings in the source ISO');
      }
      bool changed(String field) => values.containsKey(field) && values[field] != before[field];
      bool replaced(String end) => resized('diameter_mm') ||
          changed('${end}_kind') || changed('${end}_library_id') ||
          changed('${end}_value_mm');
      // Keep the original certificate and photo for manual verification.
      // A replacement at the same end must not inherit its predecessor's heat.
      bool changedSplit = false;
      if (resized('cut_mm')) {
        final stock = (await txn.query('projects',columns:['stock_length_mm'],
            where:'id = ?',whereArgs:[projectId])).single['stock_length_mm'] as num;
        changedSplit = (before['cut_mm'] as num)>stock || (values['cut_mm'] as num)>stock;
      }
      final detached = [
        if (replaced('start')) 'START',
        if (resized('diameter_mm') || resized('wall_thickness_mm') ||
            changedSplit) 'PIPE',
        if (replaced('end')) 'END',
      ];
      if (detached.isNotEmpty) {
        await txn.rawUpdate(
          "UPDATE component_heats SET segment_id = NULL, side = NULL, "
          "component_key = 'unassigned:' || id "
          "WHERE project_id = ? AND segment_id = ? AND side IN (${List.filled(detached.length, '?').join(',')})",
          [projectId, id, ...detached],
        );
      }
      if (before['iso_fittings'] != null) {
        final fittings = IsoFitting.decode(before['iso_fittings']);
        values['iso_fittings'] = IsoFitting.encode(fittings.where((f) {
          if (resized('diameter_mm')) return false;
          if (f.side == IsoSide.inside) return true;
          return !replaced(f.side.name);
        }));
      }
      if (resized('diameter_mm') || resized('wall_thickness_mm') ||
          (values.containsKey('cut_mm') && !CutMarkDao.stillValid(
              (before['cut_mm'] as num).toDouble(),
              (values['cut_mm'] as num).toDouble()))) {
        await txn.delete('cut_marks', where: 'project_id = ? AND segment_id = ?',
            whereArgs: [projectId, id]);
      } else if (values.containsKey('cut_mm')) {
        // Several edits individually below tolerance can still add up.
        await txn.delete('cut_marks',
            where: 'project_id = ? AND segment_id = ? AND ABS(cut_mm - ?) > ?',
            whereArgs: [projectId, id, values['cut_mm'], CutMarkDao.sameCutToleranceMm]);
      }
      final n = await txn.update('segments', values,
          where: 'id = ? AND $_owned', whereArgs: [id, owner.key]);
      if (touchProject && n > 0) {
        await txn.update('projects', {'updated_at': row['updated_at'] ?? DateTime.now().millisecondsSinceEpoch},
            where: 'id = ?', whereArgs: [projectId]);
      }
      owner.requireCurrent();
      return n;
    });
  }

  Future<List<Segment>> listForProject(String projectId) async {
    final (owner, db) = await _projects.ownerAndDb();
    final rows = await db.query(
      'segments',
      where: 'project_id = ? AND $_owned',
      whereArgs: [projectId, owner.key],
      orderBy: 'seq_no ASC',
    );
    owner.requireCurrent();
    return rows.map(Segment.fromRow).toList();
  }

  Future<void> deleteById(String segmentId) async {
    await deleteWithSnapshot(segmentId);
  }

  /// Keep ticks in the undo snapshot, separate from the live project. Heat
  /// numbers retain their original id for the heat screen's unassigned list.
  Future<DeletedSegment?> deleteWithSnapshot(String segmentId) async {
    final (owner, db) = await _projects.ownerAndDb();
    return db.transaction<DeletedSegment?>((txn) async {
      owner.requireCurrent();
      final rows = await txn.query('segments',
          where: 'id = ? AND $_owned', whereArgs: [segmentId, owner.key]);
      if (rows.isEmpty) return null;
      final projectId = rows.single['project_id'];
      final project = (await txn.query('projects',
          columns: ['gap_mm', 'stock_length_mm', 'material_group', 'created_at'],
          where: 'id = ?', whereArgs: [projectId])).single;
      const where = 'project_id = ? AND segment_id = ?';
      final args = [projectId, segmentId];
      final neighbours = await _linkedDiameters(txn, rows.single);
      final marks = await txn.query('cut_marks', where: where, whereArgs: args);
      await txn.delete('cut_marks', where: where, whereArgs: args);
      await txn.delete('segments', where: 'id = ?', whereArgs: [segmentId]);
      owner.requireCurrent();
      return DeletedSegment._(owner, rows.single, marks, project, neighbours);
    });
  }

  /// Reuse a free sequence number, never overwrite another segment or
  /// resurrect a cut from a different account, material or root gap.
  Future<int> restore(DeletedSegment deleted) async {
    final (owner, db) = await _projects.ownerAndDb();
    return db.transaction<int>((txn) async {
      owner.requireCurrent();
      deleted._owner.requireCurrent();
      final row = deleted._row;
      final projectId = row['project_id'] as String;
      final projects = await txn.query('projects',
          where: 'id = ? AND owner_scope = ?', whereArgs: [projectId, owner.key]);
      if (projects.isEmpty ||
          ['gap_mm', 'material_group', 'created_at'].any(
              (key) => projects.single[key] != deleted._project[key])) {
        throw StateError('Project changed since segment deletion');
      }
      if (deleted._neighbours.isNotEmpty) {
        final linked = await _linkedDiameters(txn, row);
        for (final entry in deleted._neighbours.entries) {
          if (linked[entry.key] != entry.value) {
            throw StateError('Shared ISO connection changed since deletion');
          }
        }
      }
      final seq = (row['seq_no'] as num).toInt();
      final taken = await txn.query('segments',
          columns: ['id'],
          where: 'project_id = ? AND seq_no = ?',
          whereArgs: [projectId, seq],
          limit: 1);
      var useSeq = seq;
      if (taken.isNotEmpty) {
        useSeq = await _nextNumber(txn, projectId, owner);
      }
      await txn.insert('segments', {...row, 'seq_no': useSeq});
      if (projects.single['stock_length_mm'] == deleted._project['stock_length_mm']) {
        for (final mark in deleted._marks) {
          await txn.insert('cut_marks', mark);
        }
      }
      owner.requireCurrent();
      return useSeq;
    });
  }

  Future<void> deleteAllForProject(String projectId) async {
    final (owner, db) = await _projects.ownerAndDb();
    await db.transaction((txn) async {
      owner.requireCurrent();
      for (final table in ['cut_marks', 'segments']) {
        await txn.delete(table, where: 'project_id = ? AND $_owned',
            whereArgs: [projectId, owner.key]);
      }
      owner.requireCurrent();
    });
  }

  Future<double> sumCutForProject(String projectId, double diameter, double wall) async {
    final (owner, db) = await _projects.ownerAndDb();
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(cut_mm),0) AS s FROM segments WHERE project_id = ? AND diameter_mm = ? AND wall_thickness_mm = ? AND $_owned;',
      [projectId, diameter, wall, owner.key],
    );
    owner.requireCurrent();
    return ((rows.first['s'] as num?)?.toDouble() ?? 0.0);
  }
}
