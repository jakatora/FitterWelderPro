/// Persistence for ISO scanner readings (`iso_scans`, schema v24).
///
/// A scan is a paid Vision call against a daily limit, and its result used
/// to live only in the scanner screen's memory: killing the app, or
/// "Discard" on the way back, threw the reading away and the next look at it
/// cost another scan. Every successful reading is now a row here — the
/// server's envelope exactly as it came (`{result, tookMs, model}`) and the
/// path of a copy of the photo in `<documents>/heat_photos`, the folder the
/// backup archive carries (`data_backup.dart`, `kPhotoPathColumns`).
///
/// Only the reading is stored, not the fitter's corrections on the review
/// screen: those end up in the project he saves from it.
library;

import 'dart:convert';
import 'package:crypto/crypto.dart';

import '../domain/weld_journal/weld_entry.dart';
import '../services/heat_photo_storage.dart';

import 'local_record_owner.dart';
import 'owned_table.dart';

/// One saved project, linked by scan fingerprint and project id, never by name.
typedef ScanJournalSource = ({
  String projectId,
  String name,
  int createdAt,
  List<WeldEntry> entries,
});

typedef ScanQuoteSource = ({
  IsoScanRecord record,
  List<ScanJournalSource> journals,
});

/// One stored reading.
class IsoScanRecord {
  final String id;

  /// Pipe run / line name at the time of the scan, when there was one.
  final String? name;

  /// Copy of the photographed drawing, or null when it could not be kept.
  final String? imagePath;

  /// The server's response exactly as received.
  final String envelopeJson;

  /// `millisecondsSinceEpoch` of the scan.
  final int createdAt;

  const IsoScanRecord({
    required this.id,
    required this.envelopeJson,
    required this.createdAt,
    this.name,
    this.imagePath,
  });

  /// Renaming the scan or restoring its photo must not break the link.
  /// Reusing an id for a different reading must not retarget a saved cut.
  String get projectRef => jsonEncode(
      [id, createdAt, sha256.convert(utf8.encode(envelopeJson)).toString()]);

  /// The envelope decoded, or null when the stored text is not a JSON object
  /// (never thrown at the screen — a broken row is simply not reopenable).
  Map<String, dynamic>? get envelope {
    try {
      final v = jsonDecode(envelopeJson);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> toRow() => {
        'id': id,
        'name': name,
        'image_path': imagePath,
        'envelope_json': envelopeJson,
        'created_at': createdAt,
      };

  static IsoScanRecord fromRow(Map<String, Object?> r) => IsoScanRecord(
        id: r['id'] as String,
        name: r['name'] as String?,
        imagePath: r['image_path'] as String?,
        envelopeJson: (r['envelope_json'] as String?) ?? '',
        createdAt: (r['created_at'] as num?)?.toInt() ?? 0,
      );
}

/// v34: odczyty należą do konta (`owner_scope`); limit [keep] liczy się
/// osobno dla każdego konta.
class IsoScanDao {
  IsoScanDao({Future<LocalRecordOwner> Function()? captureOwner})
      : _owned = OwnedTable(table,
            captureOwner: captureOwner,
            foreignMessage: 'Ten odczyt należy do innego konta. / '
                'This reading belongs to another account.');
  final OwnedTable _owned;

  static const String table = 'iso_scans';

  /// How many readings are kept; older ones are dropped on insert. The
  /// photos stay in `heat_photos` only as long as their row does.
  static const int keep = 30;

  Future<IsoScanRecord?> forProject(String projectId, String ref) async {
    final Object? parsed;
    try {
      parsed = jsonDecode(ref);
    } on FormatException {
      return null;
    }
    if (parsed case [String scanId, int created, String _]) {
      final (owner, db) = await _owned.ownerAndDb();
      final rows = await db.rawQuery(
          'SELECT s.* FROM iso_scans s JOIN projects p ON p.owner_scope = s.owner_scope '
          'WHERE p.id = ? AND p.scan_ref = ? AND s.id = ? AND s.created_at = ? '
          'AND s.owner_scope = ? LIMIT 1',
          [projectId, ref, scanId, created, owner.key]);
      owner.requireCurrent();
      if (rows.isEmpty) return null;
      final record = IsoScanRecord.fromRow(rows.single);
      if (record.projectRef == ref) return record;
    }
    return null;
  }

  Future<void> insert(IsoScanRecord r) async {
    final (owner, db) = await _owned.ownerAndDb();
    final stale = await db.transaction((txn) async {
      owner.requireCurrent();
      await _owned.refuseForeign(txn, r.id, owner);
      await txn.insert(table, _owned.owned(r.toRow(), owner));
      final stale = await txn.query(
        table,
        columns: ['id', 'image_path'],
        where: _owned.where(),
        whereArgs: [owner.key],
        orderBy: 'created_at DESC, id DESC',
        offset: keep,
        limit: -1,
      );
      for (final row in stale) {
        await txn.delete(table, where: 'id = ?', whereArgs: [row['id']]);
      }
      owner.requireCurrent();
      return stale;
    });
    // Unlink only after commit. Old backups can point outside the app or
    // share one drawing with a more recent scan, heat number, WPS or certificate.
    await deleteUnusedHeatPhotos(stale.map((row) => row['image_path']).whereType<String>());
  }

  /// The most recent reading, or null when there is none.
  Future<IsoScanRecord?> latest() async {
    final rows = await listRecent(limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// Newest first.
  Future<List<IsoScanRecord>> listRecent({int limit = keep}) async {
    final (owner, db) = await _owned.ownerAndDb();
    final rows = await db.query(table,
        where: _owned.where(),
        whereArgs: [owner.key],
        orderBy: 'created_at DESC, id DESC',
        limit: limit);
    owner.requireCurrent();
    return rows.map(IsoScanRecord.fromRow).toList();
  }

  /// Read the sheet and its project journals from a single owner-scoped
  /// snapshot. A renamed scan still matches, a replaced reading does not.
  Future<List<ScanQuoteSource>> quoteSources({String? scanId}) async {
    final (owner, db) = await _owned.ownerAndDb();
    final result = await db.transaction((txn) async {
      final rows = await txn.query(table,
          where: _owned.where(scanId == null ? null : 'id = ?'),
          whereArgs: [owner.key, if (scanId != null) scanId],
          orderBy: 'created_at DESC, id DESC',
          limit: keep);
      if (rows.isEmpty) return <ScanQuoteSource>[];
      final scans = rows.map(IsoScanRecord.fromRow);
      final sources = {
        for (final scan in scans) scan.projectRef: (
          record: scan, journals: <ScanJournalSource>[]
        )
      };
      final entries = await txn.rawQuery(
          'SELECT w.id, w.weld_no, w.project_id, w.joint_type, w.od, w.t, w.header_od, '
          'w.position, w.shop_field, w.iso_drawing, w.iso_rev, w.spool, '
          'p.name AS cut_name, p.created_at AS cut_created, '
          'p.scan_ref AS cut_ref FROM projects p JOIN weld_journal w '
          'ON w.project_id = p.id AND w.owner_scope = p.owner_scope '
          'WHERE p.owner_scope = ? AND w.deleted_at IS NULL '
          'AND p.scan_ref IN (${List.filled(sources.length, '?').join(',')}) '
          'ORDER BY p.created_at DESC, p.id, w.id',
          [owner.key, ...sources.keys]);
      for (final row in entries) {
        final journals = sources[row['cut_ref']]!.journals;
        final entry = WeldEntry.fromRow(row);
        if (journals.isEmpty || journals.last.projectId != entry.projectId) {
          journals.add((
            projectId: entry.projectId!,
            name: row['cut_name'] as String? ?? '',
            createdAt: row['cut_created'] as int,
            entries: <WeldEntry>[],
          ));
        }
        journals.last.entries.add(entry);
      }
      return sources.values.toList();
    });
    owner.requireCurrent();
    return result;
  }

  Future<bool> rename(String id, String name) async {
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      owner.requireCurrent();
      final changed = await txn.update(table, {'name': name.trim()},
          where: _owned.where('id = ?'), whereArgs: [owner.key, id]);
      owner.requireCurrent();
      return changed == 1;
    });
  }

  /// Bind only to the exact reading and photo that the fitter reviewed.
  /// A later restore, import or deletion wins over an open confirmation page.
  Future<bool> restorePhoto(IsoScanRecord expected, String path) async {
    final (owner, db) = await _owned.ownerAndDb();
    final saved = await db.transaction((txn) async {
      owner.requireCurrent();
      final previous = expected.imagePath;
      final photoCheck = previous == null ? 'image_path IS NULL' : 'image_path = ?';
      final changed = await txn.update(table, {'image_path': path},
          where: _owned.where('id = ? AND created_at = ? AND envelope_json = ? AND $photoCheck'),
          whereArgs: [
            owner.key, expected.id, expected.createdAt, expected.envelopeJson,
            if (previous != null) previous,
          ]);
      owner.requireCurrent();
      return changed == 1;
    });
    if (saved) await deleteUnusedHeatPhoto(expected.imagePath);
    return saved;
  }

  Future<void> deleteById(String id) async {
    final (owner, db) = await _owned.ownerAndDb();
    final path = await db.transaction((txn) async {
      final where = _owned.where('id = ?');
      final args = [owner.key, id];
      final rows = await txn.query(table, columns: ['image_path'], where: where, whereArgs: args);
      owner.requireCurrent();
      if (rows.isEmpty) return null;
      await txn.delete(table, where: where, whereArgs: args);
      owner.requireCurrent();
      return rows.single['image_path'] as String?;
    });
    await deleteUnusedHeatPhoto(path);
  }
}
