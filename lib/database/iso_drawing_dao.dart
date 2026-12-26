/// Persistence for ISO notebook sketches (`iso_drawings`, schema v18).
///
/// The notebook used to keep the whole drawing in RAM: a back gesture, an
/// incoming call that got the app killed, or a flat battery threw away an
/// afternoon of dimensioning. Every sketch is now a row here, written by the
/// screen's autosave. Living in `cutlist.db` means the backup archive carries
/// it with no extra code (`data_backup.dart` copies every table).
///
/// The drawing itself is one JSON document in the versioned format of
/// `lib/screens/iso_notebook_sketch_codec.dart`; this DAO does not look
/// inside it. `name` is a copy of the drawing's name so a list of sketches
/// needs no JSON parsing.
library;

import 'package:sqflite/sqflite.dart';

import '../services/heat_photo_storage.dart';
import 'db.dart';
import 'iso_scan_dao.dart' show ScanCutDraft;
import 'local_record_owner.dart';

/// One stored sketch.
class IsoDrawingRecord {
  final String id;
  final String name;
  final String json;

  /// Only the CUT import transaction writes this, never the autosave.
  final bool hasCutBatch;

  /// Managed separately, never replaced by sketch autosaves.
  final String? sitePhotoPath;

  /// `millisecondsSinceEpoch` of the first save.
  final int createdAt;

  /// `millisecondsSinceEpoch` of the latest save. The notebook reopens the
  /// most recently updated sketch.
  final int updatedAt;

  const IsoDrawingRecord({
    required this.id,
    required this.name,
    required this.json,
    this.hasCutBatch = false,
    this.sitePhotoPath,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'name': name,
        'json': json,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  static IsoDrawingRecord fromRow(Map<String, Object?> r) => IsoDrawingRecord(
        id: r['id'] as String,
        name: (r['name'] as String?) ?? '',
        json: (r['json'] as String?) ?? '',
        hasCutBatch: r['cut_batch'] != null,
        sitePhotoPath: r['site_photo_path'] as String?,
        createdAt: (r['created_at'] as num?)?.toInt() ?? 0,
        updatedAt: (r['updated_at'] as num?)?.toInt() ?? 0,
      );
}

/// A sketch as the "saved sketches" list shows it — without the drawing.
class IsoDrawingSummary {
  final String id;
  final String name;
  final int updatedAt;

  /// Size of the stored JSON in characters — lets the list tell an empty
  /// sheet from a real drawing without parsing either.
  final int jsonLength;
  final bool hasSitePhoto;

  const IsoDrawingSummary({
    required this.id,
    required this.name,
    required this.updatedAt,
    required this.jsonLength,
    this.hasSitePhoto = false,
  });
}

class IsoDrawingDao {
  static const String table = 'iso_drawings';
  IsoDrawingDao({Future<LocalRecordOwner> Function()? owner})
      : _owner = owner ?? LocalRecordOwner.capture;
  final Future<LocalRecordOwner> Function() _owner;

  /// The most recently saved sketch, or null when there is none.
  Future<IsoDrawingRecord?> latest() async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    final rows = await db.query(
      table,
      where: 'owner_scope = ?',
      whereArgs: [owner.key],
      orderBy: 'updated_at DESC, created_at DESC',
      limit: 1,
    );
    owner.requireCurrent();
    return rows.isEmpty ? null : IsoDrawingRecord.fromRow(rows.first);
  }

  Future<IsoDrawingRecord?> getById(String id) async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    final rows = await db.query(table,
        where: 'id = ? AND owner_scope = ?', whereArgs: [id, owner.key]);
    owner.requireCurrent();
    return rows.isEmpty ? null : IsoDrawingRecord.fromRow(rows.first);
  }

  /// Newest first.
  Future<List<IsoDrawingSummary>> listAll() async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    final rows = await db.rawQuery(
      'SELECT id, name, updated_at, LENGTH(json) AS json_length, '
      'site_photo_path IS NOT NULL AS has_photo '
      'FROM $table WHERE owner_scope = ? ORDER BY updated_at DESC, created_at DESC',
      [owner.key],
    );
    owner.requireCurrent();
    return rows
        .map((r) => IsoDrawingSummary(
              id: r['id'] as String,
              name: (r['name'] as String?) ?? '',
              updatedAt: (r['updated_at'] as num?)?.toInt() ?? 0,
              jsonLength: (r['json_length'] as num?)?.toInt() ?? 0,
              hasSitePhoto: r['has_photo'] == 1,
            ))
        .toList();
  }

  /// A scan always creates a separate drawing. Check its source in the
  /// very same transaction so a second open editor cannot race this save.
  Future<void> insertFromScan(IsoDrawingRecord r, ScanCutDraft source) async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    await db.transaction((txn) async {
      owner.requireCurrent();
      await source.check(txn, owner);
      await txn.insert(table, {...r.toRow(), 'owner_scope': owner.key},
          conflictAlgorithm: ConflictAlgorithm.abort);
      owner.requireCurrent();
    });
    owner.requireCurrent();
  }

  /// Inserts [r], or updates the stored sketch with the same id while
  /// keeping its original `created_at`.
  ///
  /// UPDATE-then-INSERT rather than `INSERT ... ON CONFLICT DO UPDATE`: the
  /// upsert clause needs SQLite 3.24, newer than the system library on the
  /// oldest Android versions this app still installs on.
  Future<void> upsert(IsoDrawingRecord r) async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    await db.transaction((txn) async {
      owner.requireCurrent();
      final updated = await txn.update(
        table,
        {'name': r.name, 'json': r.json, 'updated_at': r.updatedAt},
        where: 'id = ? AND owner_scope = ?',
        whereArgs: [r.id, owner.key],
      );
      if (updated == 0) {
        await txn.insert(table, {...r.toRow(), 'owner_scope': owner.key},
            conflictAlgorithm: ConflictAlgorithm.abort);
      }
      owner.requireCurrent();
    });
    owner.requireCurrent();
  }

  /// Compare with the attachment the user actually saw. A delayed picker
  /// must not replace a newer photo or recreate a deleted drawing.
  Future<void> setSitePhoto(IsoDrawingRecord seen, String? next) async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    await db.transaction((txn) async {
      owner.requireCurrent();
      final changed = await txn.update(
        table,
        {'site_photo_path': next, 'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ? AND owner_scope = ? AND created_at = ? AND '
            '${seen.sitePhotoPath == null ? "site_photo_path IS NULL" : "site_photo_path = ?"}',
        whereArgs: [seen.id, owner.key, seen.createdAt, if (seen.sitePhotoPath != null) seen.sitePhotoPath],
      );
      if (changed != 1) throw StateError('The drawing or its photo changed');
      owner.requireCurrent();
    });
    await deleteUnusedHeatPhoto(seen.sitePhotoPath);
    owner.requireCurrent();
  }

  Future<void> deleteById(String id, {bool onlyWithoutPhoto = false}) async {
    final owner = await _owner();
    final db = await AppDatabase.get();
    owner.requireCurrent();
    final path = await db.transaction((txn) async {
      owner.requireCurrent();
      final rows = await txn.query(table, columns: ['site_photo_path'],
          where: 'id = ? AND owner_scope = ?', whereArgs: [id, owner.key]);
      if (rows.isEmpty) return null;
      final photo = rows.single['site_photo_path'] as String?;
      if (onlyWithoutPhoto && photo != null) return null;
      await txn.delete(table,
          where: 'id = ? AND owner_scope = ?', whereArgs: [id, owner.key]);
      owner.requireCurrent();
      return photo;
    });
    await deleteUnusedHeatPhoto(path);
    owner.requireCurrent();
  }
}
