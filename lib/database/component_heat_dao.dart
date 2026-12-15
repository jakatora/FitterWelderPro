import 'package:uuid/uuid.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;
import '../models/segment.dart';
import '../services/bar_nesting.dart' show splitCutLengths;
import '../models/iso_fitting.dart';

import '../models/component_heat.dart';
import 'local_record_owner.dart';
import 'owned_table.dart';

/// Heat numbers (material traceability) of a CUT project, pinned to a
/// segment's stable id and a place on it (schema v23). v34: they belong to
/// the owner of their project.
class ComponentHeatDao {
  ComponentHeatDao({Future<LocalRecordOwner> Function()? captureOwner})
      : _projects = OwnedProjects(captureOwner: captureOwner);
  final OwnedProjects _projects;

  static const _owned = OwnedProjects.childOfOwnedProject;

  /// Heat number is trimmed (the field capitalises as typed, the value is
  /// not rewritten); a blank one is refused — it would prove nothing.
  static String normalizeHeatNo(String raw) => raw.trim();

  // The dialog may have been open while the segment was replaced. Compare
  // its physical definition in the same transaction that writes the heat.
  static Future<bool> _validPlace(
      DatabaseExecutor txn,
      String projectId,
      String segmentId,
      TraceSide side,
      Segment? expected,
      HeatPiece? piece) async {
    final rows = await txn.query('segments',
        where: 'id = ? AND project_id = ?', whereArgs: [segmentId, projectId]);
    if (rows.isEmpty) {
      return false;
    }
    final s = Segment.fromRow(rows.single);
    if (expected != null &&
        (s.id != expected.id ||
            s.projectId != expected.projectId ||
            s.createdAt != expected.createdAt ||
            s.diameterMm != expected.diameterMm ||
            s.wallThicknessMm != expected.wallThicknessMm ||
            s.cutMm != expected.cutMm ||
            s.seqNo != expected.seqNo ||
            s.label != expected.label)) {
      return false;
    }
    if (side == TraceSide.pipe) {
      final project = (await txn.query('projects',
              columns: ['stock_length_mm', 'gap_mm'],
              where: 'id = ?',
              whereArgs: [projectId]))
          .single;
      final parts = splitCutLengths(s.cutMm,
          stockLengthMm: (project['stock_length_mm'] as num).toDouble(),
          joinGapMm: (project['gap_mm'] as num).toDouble());
      if (parts.length == 1) return piece == null;
      return piece != null &&
          piece.part > 0 &&
          piece.part <= parts.length &&
          parts[piece.part - 1] == piece.lengthMm;
    }
    if (piece != null) return false;
    final start = side == TraceSide.start;
    final end = start ? IsoSide.start : IsoSide.end;
    final symbols = s.fittingsAt(end);
    if (symbols.length > 1 ||
        (symbols.isEmpty && (start ? s.startKind : s.endKind) == 'logical')) {
      return false;
    }
    if (expected == null) return true;
    if (IsoFitting.encode(symbols) !=
        IsoFitting.encode(expected.fittingsAt(end))) {
      return false;
    }
    return start
        ? s.startKind == expected.startKind &&
            s.startLibraryId == expected.startLibraryId &&
            s.startValueMm == expected.startValueMm
        : s.endKind == expected.endKind &&
            s.endLibraryId == expected.endLibraryId &&
            s.endValueMm == expected.endValueMm;
  }

  /// Adds a heat number for [side] of segment [segmentId]; returns its id.
  Future<String> add({
    required String projectId,
    required String segmentId,
    required TraceSide side,
    required String heatNo,
    Segment? expectedSegment,
    HeatPiece? piece,
    String? imagePath,
    String? note,
  }) async {
    final heat = normalizeHeatNo(heatNo);
    if (heat.isEmpty) throw ArgumentError.value(heatNo, 'heatNo', 'blank');
    final id = const Uuid().v4();
    final (owner, db) = await _projects.ownerAndDb();
    await db.transaction((txn) async {
      owner.requireCurrent();
      await _projects.requireProject(txn, projectId, owner);
      if (!await _validPlace(
          txn, projectId, segmentId, side, expectedSegment, piece)) {
        throw StateError('Heat location no longer valid');
      }
      owner.requireCurrent();
      await txn.insert('component_heats', {
        'id': id,
        'project_id': projectId,
        'component_key': '${segmentId}_${side.code}',
        'heat_no': heat,
        'image_path': imagePath,
        'note': _blankToNull(note),
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'segment_id': segmentId,
        'side': side.code,
        'pipe_part': piece?.part,
        'piece_mm': piece?.lengthMm,
      });
      owner.requireCurrent();
    });
    return id;
  }

  /// Corrects the number / note of entry [id]. Returns rows changed.
  Future<int> update(String id, {required String heatNo, String? note}) async {
    final heat = normalizeHeatNo(heatNo);
    if (heat.isEmpty) throw ArgumentError.value(heatNo, 'heatNo', 'blank');
    final (owner, db) = await _projects.ownerAndDb();
    final n = await db.update(
      'component_heats',
      {'heat_no': heat, 'note': _blankToNull(note)},
      where: 'id = ? AND $_owned',
      whereArgs: [id, owner.key],
    );
    owner.requireCurrent();
    return n;
  }

  /// Reattach an unassigned certificate only within its original project.
  /// If undo restored its previous segment while the picker was open,
  /// the old assignment wins and the user must reopen the screen.
  Future<int> reassign(String id,
      {required String segmentId,
      required TraceSide side,
      Segment? expectedSegment,
      HeatPiece? piece,
      ComponentHeat? expected}) async {
    final (owner, db) = await _projects.ownerAndDb();
    return db.transaction((txn) async {
      owner.requireCurrent();
      final rows = await txn.query('component_heats',
          where: 'id = ? AND $_owned', whereArgs: [id, owner.key]);
      if (rows.isEmpty) {
        return 0;
      }
      final h = ComponentHeat.fromMap(rows.single);
      if (expected != null &&
          (h.id != expected.id ||
              h.projectId != expected.projectId ||
              h.heatNo != expected.heatNo ||
              h.segmentId != expected.segmentId ||
              h.side != expected.side ||
              h.piece != expected.piece ||
              h.createdAt != expected.createdAt ||
              h.note != expected.note ||
              h.imagePath != expected.imagePath)) {
        return 0;
      }
      if (h.segmentId != null &&
          h.side != null &&
          await _validPlace(
              txn, h.projectId, h.segmentId!, h.side!, null, h.piece)) {
        return 0;
      }
      if (!await _validPlace(
          txn, h.projectId, segmentId, side, expectedSegment, piece)) {
        return 0;
      }
      owner.requireCurrent();
      final n = await txn.update(
          'component_heats',
          {
            'segment_id': segmentId,
            'side': side.code,
            'pipe_part': piece?.part,
            'piece_mm': piece?.lengthMm,
            'component_key': '${segmentId}_${side.code}'
          },
          where: 'id = ? AND project_id = ? AND $_owned',
          whereArgs: [id, h.projectId, owner.key]);
      owner.requireCurrent();
      return n;
    });
  }

  Future<void> deleteById(String id) async {
    final (owner, db) = await _projects.ownerAndDb();
    await db.delete('component_heats',
        where: 'id = ? AND $_owned', whereArgs: [id, owner.key]);
    owner.requireCurrent();
  }

  /// Every heat entry of the project, oldest first.
  Future<List<ComponentHeat>> listForProject(String projectId) async {
    final (owner, db) = await _projects.ownerAndDb();
    final rows = await db.query(
      'component_heats',
      where: 'project_id = ? AND $_owned',
      whereArgs: [projectId, owner.key],
      orderBy: 'created_at ASC, id ASC',
    );
    owner.requireCurrent();
    return rows.map(ComponentHeat.fromMap).toList();
  }

  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}
