import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../database/cut_mark_dao.dart';
import '../database/db.dart';
import '../database/iso_drawing_dao.dart';
import '../database/local_record_owner.dart';
import '../domain/iso_notebook/sketch_to_project.dart';
import '../models/project.dart';
import '../models/segment.dart';

typedef IsoPipeProgress = ({int done, int total, bool complete});

/// A sketch only follows its last successful explicit import. The batch is
/// independent of project, segment and drawing ids: the backup importer can
/// reassign those ids when the local database contains another account.
class IsoCutSource {
  const IsoCutSource(this.drawing, this.geometry);
  final IsoDrawingRecord drawing;

  /// Encoded pipe, spatial direction, measurements and adjacent fittings,
  /// in sketch order (not project route order).
  final List<Object> geometry;

  String origin(String batch, SketchSegmentPlan pipe, Project project,
      Map<String, Object?> row) {
    final signature = jsonEncode([
      'iso-cut-v1',
      pipe.pipeIndex,
      geometry[pipe.pipeIndex],
      pipe.reversed,
      pipe.dn,
      pipe.isoRef,
      pipe.isoExpr,
      pipe.isoMm,
      pipe.cutMm,
      pipe.start.kind,
      pipe.start.valueMm,
      pipe.end.kind,
      pipe.end.valueMm,
      project.materialGroup,
      project.gapMm,
      project.stockLengthMm,
      project.sawKerfMm,
      for (final key in const [
        'diameter_mm',
        'wall_thickness_mm',
        'iso_mm',
        'cut_mm',
        'start_value_mm',
        'end_value_mm',
      ])
        row[key] is num && (row[key] as num).isFinite
            ? (row[key] as num).toDouble()
            : null,
      for (final key in const [
        'iso_ref',
        'iso_expr',
        'start_kind',
        'end_kind',
        'start_library_id',
        'end_library_id',
      ])
        row[key],
    ]);
    return '$batch:${pipe.pipeIndex}:${sha256.convert(utf8.encode(signature))}';
  }

  /// null means no surviving import. A linked project with unmatched rows
  /// is still available to open but cannot mark those pipes as finished.
  Future<IsoCutProgress?> load(SketchProjectPlan Function() plan,
      {required LocalRecordOwner owner}) async {
    owner.requireCurrent();
    final db = await AppDatabase.get();
    final snapshot = await db.transaction((txn) async {
      owner.requireCurrent();
      final drawings = await txn.query('iso_drawings',
          columns: ['cut_batch'],
          where: 'id = ? AND owner_scope = ? AND created_at = ? AND json = ?',
          whereArgs: [drawing.id, owner.key, drawing.createdAt, drawing.json]);
      final batch = drawings.singleOrNull?['cut_batch'];
      if (batch is! String || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(batch)) {
        return null;
      }
      final rows = await txn.rawQuery('''
        SELECT s.* FROM segments s JOIN projects p ON p.id = s.project_id
        WHERE p.owner_scope = ? AND s.iso_origin GLOB ?
      ''', [owner.key, '$batch:*']);
      if (rows.isEmpty) return null;
      final ids = rows.map((r) => r['project_id']).toSet();
      if (ids.length != 1) throw SawPlanChanged();
      final Project project;
      try {
        project = Project.fromRow((await txn.query('projects',
                where: 'id = ? AND owner_scope = ?',
                whereArgs: [ids.single, owner.key]))
            .single);
      } catch (_) {
        throw SawPlanChanged();
      }
      final ticks = await txn
          .query('cut_marks', where: 'project_id = ?', whereArgs: [project.id]);
      return (batch: batch, rows: rows, project: project, ticks: ticks);
    });
    owner.requireCurrent();
    if (snapshot == null) return null;
    final marks = {
      for (final r in snapshot.ticks)
        if (r['segment_id'] is String &&
            r['part'] is num &&
            r['cut_mm'] is num &&
            (r['cut_mm'] as num).isFinite)
          CutMarkDao.keyOf(r['segment_id'] as String, (r['part'] as num).toInt()):
              (r['cut_mm'] as num).toDouble(),
    };
    final current = plan();
    final byIndex = {for (final p in current.segments) p.pipeIndex: p};
    final progress = <int, IsoPipeProgress>{};
    final seen = <int>{};
    final project = snapshot.project;
    for (final row in snapshot.rows) {
      final token = row['iso_origin'];
      if (token is! String) throw SawPlanChanged();
      final fields = token.split(':');
      if (fields.length != 3) continue;
      final index = int.tryParse(fields[1]);
      if (index == null || !seen.add(index)) throw SawPlanChanged();
      final pipe = byIndex[index];
      if (pipe == null ||
          current.gapMm != project.gapMm ||
          token != origin(snapshot.batch, pipe, project, row)) {
        continue;
      }
      final Segment segment;
      try {
        segment = Segment.fromRow(row);
      } catch (_) {
        throw SawPlanChanged();
      }
      final source = SawSource(project, segment);
      progress[index] = source.progress(marks);
    }
    return IsoCutProgress(project, Map.unmodifiable(progress),
        changed: progress.length != snapshot.rows.length ||
            progress.length != current.segments.length);
  }
}

class IsoCutProgress {
  const IsoCutProgress(this.project, this.pipes, {required this.changed});
  final Project project;
  final Map<int, IsoPipeProgress> pipes;
  final bool changed;
}
