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
/// Confirmed duplicate weld decisions live alongside the original envelope.
/// Cut review inputs are separate from both weld numbers and saved projects.
library;

import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../domain/weld_journal/weld_entry.dart';
import '../models/scan_sheet.dart';
import '../services/heat_photo_storage.dart';

import 'local_record_owner.dart';
import 'owned_table.dart';

/// One saved project, linked by scan fingerprint and project id, never by name.
typedef ScanJournalSource = ({
  ScanSheetSnapshot? page,
  String projectId,
  String name,
  int createdAt,
  List<WeldEntry> entries,
});

typedef ScanQuoteSource = ({
  ScanCutDraft review,
  IsoScanRecord record,
  ScanNumberDraft numbers,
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

class ScanCutsChanged implements Exception {
  const ScanCutsChanged();
}

/// One version of the review attached to a particular owner's raw scan.
/// A ZIP restore can remap the local row id, but cannot change the reading.
class ScanCutDraft {
  final String ref;
  final String _profile;
  final String? _stored;

  const ScanCutDraft._(this.ref, this._profile, this._stored);

  String? get inputs {
    if (_stored == null) return null;
    try {
      if (jsonDecode(_stored) case [String stamp, String data]
          when stamp == _digest(data)) {
        return data;
      }
    } on FormatException {
      throw const FormatException('Mismatched cut review');
    } catch (_) {
      throw const FormatException('Mismatched cut review');
    }
    throw const FormatException('Mismatched cut review');
  }

  bool sameVersion(ScanCutDraft other) =>
      ref == other.ref && _profile == other._profile && _stored == other._stored;

  /// Read only from the same version checked by the CUT transaction.
  /// Null means untouched, whereas an empty string rejects the OCR label.
  String? get sheetCorrection {
    try {
      final data = inputs;
      if (data == null) return null;
      if (jsonDecode(data) case {'identification': {'sheet': String label}}) {
        return label;
      }
      return null;
    } catch (_) {
      // A damaged review must not block saving a CUT project.
      return null;
    }
  }

  String _digest(String data) => sha256.convert(utf8.encode(jsonEncode(
      [ScanNumberDraft.sheetFor(ref), data]))).toString();

  static Future<ScanCutDraft> _read(
      DatabaseExecutor db, LocalRecordOwner owner, String ref) async {
    owner.requireCurrent();
    try {
      if (jsonDecode(ref) case [String id, int created, String _]) {
        final rows = await db.query(IsoScanDao.table,
            columns: ['id','created_at','envelope_json','cut_review'],
            where: 'owner_scope = ? AND id = ? AND created_at = ?',
            whereArgs: [owner.key, id, created]);
        owner.requireCurrent();
        if (rows.isNotEmpty && IsoScanRecord.fromRow(rows.single).projectRef == ref) {
          final stored = rows.single['cut_review'];
          return ScanCutDraft._(
              ref, owner.key, stored is String ? stored : (stored == null ? null : ''));
        }
      }
    } on FormatException {
      throw const ScanCutsChanged();
    }
    throw const ScanCutsChanged();
  }

  Future<void> check(DatabaseExecutor db, LocalRecordOwner owner) async {
    if (_profile != owner.key || (await _read(db, owner, ref))._stored != _stored) {
      throw const ScanCutsChanged();
    }
  }
}

class ScanNumbersChanged implements Exception {
  const ScanNumbersChanged();
}

/// Optimistic token for an exact reading and profile. A backup may remap
/// the local id, but must never apply a decision to a different revision.
class ScanNumberDraft {
  final String ref;
  final String _profile;
  final String? _stored;

  const ScanNumberDraft._(this.ref, this._profile, this._stored);

  String get _stamp {
    try {
      return jsonEncode((jsonDecode(ref) as List).sublist(1));
    } catch (_) {
      throw const FormatException('Unknown weld number draft');
    }
  }

  bool get hasEdits => _stored != null;
  String get sheet => sha256.convert(utf8.encode(_stamp)).toString();

  /// A saved CUT retains the immutable scan reference even after the
  /// original image and envelope have aged out of the scan archive.
  static String? sheetFor(String? ref) => scanSheetKey(ref);

  String get revision => sha256.convert(utf8.encode(_stored ?? '')).toString();

  Map<String, List<String?>> get choices {
    if (_stored == null) return const {};
    final Object? data;
    try {
      data = jsonDecode(_stored);
    } catch (_) {
      throw const FormatException('Unknown weld number draft');
    }
    if (data case {'version': 1, 'scan': String stamp, 'groups': Map<String, dynamic> groups}
        when stamp == _stamp) {
      final result = <String, List<String?>>{};
      for (final entry in groups.entries) {
        final values = entry.value;
        if (values is! List || values.any((v) => v != null && v is! String)) {
          throw const FormatException('Invalid weld numbers');
        }
        result[entry.key] = List<String?>.of(values.cast<String?>());
      }
      return result;
    }
    throw const FormatException('Unknown weld number draft');
  }

  static Future<ScanNumberDraft> _read(
      DatabaseExecutor db, LocalRecordOwner owner, String ref) async {
    owner.requireCurrent();
    try {
      if (jsonDecode(ref) case [String id, int created, String _]) {
        final rows = await db.query(IsoScanDao.table,
            where: 'owner_scope = ? AND id = ? AND created_at = ?',
            whereArgs: [owner.key, id, created]);
        owner.requireCurrent();
        if (rows.isNotEmpty && IsoScanRecord.fromRow(rows.single).projectRef == ref) {
          final stored = rows.single['weld_numbers'];
          return ScanNumberDraft._(
              ref, owner.key, stored is String ? stored : (stored == null ? null : ''));
        }
      }
    } on FormatException {
      throw const ScanNumbersChanged();
    }
    throw const ScanNumbersChanged();
  }

  Future<void> check(DatabaseExecutor db, LocalRecordOwner owner) async {
    if (_profile != owner.key || (await _read(db, owner, ref))._stored != _stored) {
      throw const ScanNumbersChanged();
    }
  }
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
    final (owner, db) = await _owned.ownerAndDb();
    return forProjectIn(db, owner, projectId, ref);
  }

  /// Read the archived title block in the same transaction as the CUT
  /// comparison. A reused id must not supply a different sheet number.
  static Future<IsoScanRecord?> forProjectIn(DatabaseExecutor db,
      LocalRecordOwner owner, String projectId, String ref) async {
    owner.requireCurrent();
    final Object? parsed;
    try {
      parsed = jsonDecode(ref);
    } on FormatException {
      return null;
    }
    if (parsed case [String scanId, int created, String _]) {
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

  // The ink is disposable and excluded from projectRef, cut drafts and
  // backup. Bind each read/write to the owner, original response and photo.
  static const _samePhoto =
      'id = ? AND created_at = ? AND envelope_json = ? AND image_path = ?';
  List<Object?> _inkArgs(LocalRecordOwner owner, IsoScanRecord r) =>
      [owner.key, r.id, r.createdAt, r.envelopeJson, r.imagePath];

  Future<String?> readInk(IsoScanRecord record) =>
      _photoData(record, 'local_ink');

  Future<String?> readPins(IsoScanRecord record) =>
      _photoData(record, 'photo_pins');

  Future<String?> _photoData(IsoScanRecord record, String column) async {
    if (record.imagePath == null) return null;
    final (owner, db) = await _owned.ownerAndDb();
    final rows = await db.query(table, columns: [column],
        where: _owned.where(_samePhoto), whereArgs: _inkArgs(owner, record));
    owner.requireCurrent();
    final data = rows.singleOrNull?[column];
    return data is String ? data : null;
  }

  // A stale viewer must not undo changes made in another window.
  Future<bool> savePins(IsoScanRecord record, String? before, String? next) async {
    if (record.imagePath == null || (next?.length ?? 0) > 32768) return false;
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      owner.requireCurrent();
      final count = await txn.update(table, {'photo_pins': next},
          where: _owned.where(before == null
              ? '$_samePhoto AND photo_pins IS NULL'
              : '$_samePhoto AND photo_pins = ?'),
          whereArgs: [..._inkArgs(owner, record), if (before != null) before]);
      owner.requireCurrent();
      return count == 1;
    });
  }

  Future<bool> writeInk(IsoScanRecord record, String ink) async {
    if (record.imagePath == null || ink.isEmpty || ink.length > 128 * 1024) {
      return false;
    }
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      owner.requireCurrent();
      final count = await txn.update(table, {'local_ink': ink},
          where: _owned.where(_samePhoto), whereArgs: _inkArgs(owner, record));
      owner.requireCurrent();
      return count == 1;
    });
  }

  Future<ScanCutDraft> readCuts(String ref) async {
    final (owner, db) = await _owned.ownerAndDb();
    return ScanCutDraft._read(db, owner, ref);
  }

  Future<ScanCutDraft> saveCuts(ScanCutDraft expected, String? inputs) async {
    final stored = inputs == null ? null : jsonEncode([expected._digest(inputs), inputs]);
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      await expected.check(txn, owner);
      final id = (jsonDecode(expected.ref) as List).first as String;
      final count = await txn.update(table, {'cut_review': stored},
          where: _owned.where('id = ?'), whereArgs: [owner.key, id]);
      owner.requireCurrent();
      if (count != 1) throw const ScanCutsChanged();
      return ScanCutDraft._(expected.ref, owner.key, stored);
    });
  }

  Future<ScanNumberDraft> readNumbers(String ref) async {
    final (owner, db) = await _owned.ownerAndDb();
    return ScanNumberDraft._read(db, owner, ref);
  }

  Future<ScanNumberDraft> saveNumbers(
      ScanNumberDraft expected, Map<String, List<String?>> choices) async {
    final stored = choices.isEmpty ? null : jsonEncode({
      'version': 1, 'scan': expected._stamp, 'groups': choices,
    });
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      await expected.check(txn, owner);
      final id = (jsonDecode(expected.ref) as List).first as String;
      final count = await txn.update(table, {'weld_numbers': stored},
          where: _owned.where('id = ?'), whereArgs: [owner.key, id]);
      owner.requireCurrent();
      if (count != 1) throw const ScanNumbersChanged();
      return ScanNumberDraft._(expected.ref, owner.key, stored);
    });
  }

  /// A local route made from a stored reading may reuse the same photo,
  /// but never its review, pins or weld numbers. Verify the source and
  /// retention boundary in the same transaction as the insert.
  Future<void> insert(IsoScanRecord r, {IsoScanRecord? fromPhoto}) async {
    final (owner, db) = await _owned.ownerAndDb();
    final stale = await db.transaction((txn) async {
      owner.requireCurrent();
      if (fromPhoto != null) {
        final source = await txn.query(table, columns: ['id'],
            where: _owned.where(_samePhoto), whereArgs: _inkArgs(owner, fromPhoto));
        if (source.length != 1 || fromPhoto.id == r.id || r.imagePath == null ||
            r.imagePath != fromPhoto.imagePath) {
          throw const ScanCutsChanged();
        }
      }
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
      if (fromPhoto != null && stale.any((s) => s['id'] == fromPhoto.id || s['id'] == r.id)) {
        throw const ScanCutsChanged();
      }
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
  Future<List<IsoScanRecord>> listRecent({int limit = keep}) =>
      _recent(limit, (row, _) => IsoScanRecord.fromRow(row));

  /// Keep the original reading and its current review in the same snapshot.
  Future<List<(IsoScanRecord, ScanCutDraft?)>> listWithReviews() =>
      _recent(keep, (row, owner) {
        final record = IsoScanRecord.fromRow(row);
        final data = row['cut_review'];
        return (record, data == null ? null : ScanCutDraft._(
            record.projectRef, owner.key, data is String ? data : ''));
      });

  Future<List<T>> _recent<T>(int limit,
      T Function(Map<String, Object?>, LocalRecordOwner) convert) async {
    final (owner, db) = await _owned.ownerAndDb();
    final rows = await db.query(table,
        columns: ['id','name','image_path','envelope_json','created_at','cut_review'],
        where: _owned.where(),
        whereArgs: [owner.key],
        orderBy: 'created_at DESC, id DESC',
        limit: limit);
    owner.requireCurrent();
    return rows.map((row) => convert(row, owner)).toList();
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
      final sources = <String, ScanQuoteSource>{};
      for (final row in rows) {
        final scan = IsoScanRecord.fromRow(row);
        final ref = scan.projectRef;
        sources[ref] = (
          record: scan,
          review: ScanCutDraft._(
              ref,
              owner.key,
              row['cut_review'] is String
                  ? row['cut_review'] as String
                  : (row['cut_review'] == null ? null : '')),
          numbers: ScanNumberDraft._(
              ref,
              owner.key,
              row['weld_numbers'] is String
                  ? row['weld_numbers'] as String
                  : (row['weld_numbers'] == null ? null : '')),
          journals: <ScanJournalSource>[],
        );
      }
      final entries = await txn.rawQuery(
          'SELECT w.id, w.weld_no, w.project_id, w.joint_type, w.od, w.t, w.header_od, '
          // Keep the identity fields used by JournalRef.fromEntry, even
          // when they aren't visible in the picker. Omitted values make a
          // new quote look stale and can hide a change during preview.
          'w.project_name, w.pipe_name, w.material, w.method, w.test_package, '
          'w.position, w.shop_field, w.iso_drawing, w.iso_rev, w.spool, '
          'p.name AS cut_name, p.created_at AS cut_created, '
          'p.scan_ref, p.scan_sheet FROM projects p JOIN weld_journal w '
          'ON w.project_id = p.id AND w.owner_scope = p.owner_scope '
          'WHERE p.owner_scope = ? AND w.deleted_at IS NULL '
          'AND p.scan_ref IN (${List.filled(sources.length, '?').join(',')}) '
          'ORDER BY p.created_at DESC, p.id, w.id',
          [owner.key, ...sources.keys]);
      for (final row in entries) {
        final journals = sources[row['scan_ref']]!.journals;
        final entry = WeldEntry.fromRow(row);
        if (journals.isEmpty || journals.last.projectId != entry.projectId) {
          journals.add((
            page: savedScanSheet(row),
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

  /// An open form must not rename a replacement with a reused id or undo a
  /// more recent rename. Reattaching the photo alone keeps the same reading.
  Future<bool> rename(String id, String name, {IsoScanRecord? expected}) async {
    if (expected != null && id != expected.id) return false;
    final (owner, db) = await _owned.ownerAndDb();
    return db.transaction((txn) async {
      owner.requireCurrent();
      final changed = await txn.update(table, {'name': name.trim()},
          where: _owned.where(expected == null
              ? 'id = ?'
              : 'id = ? AND created_at = ? AND envelope_json = ? AND name IS ?'),
          whereArgs: [
            owner.key, id,
            if (expected != null) ...[
              expected.createdAt, expected.envelopeJson, expected.name,
            ],
          ]);
      owner.requireCurrent();
      return changed == 1;
    });
  }

  /// Bind only to the exact reading and photo that the fitter reviewed.
  /// A later restore, import or deletion wins over an open confirmation page.
  Future<bool> restorePhoto(IsoScanRecord expected, String path,
      {ScanCutDraft? review}) async {
    final (owner, db) = await _owned.ownerAndDb();
    final saved = await db.transaction((txn) async {
      owner.requireCurrent();
      if (review != null) {
        if (review.ref != expected.projectRef) return false;
        try {
          await review.check(txn, owner);
        } on ScanCutsChanged {
          return false;
        }
      }
      final previous = expected.imagePath;
      final photoCheck = previous == null ? 'image_path IS NULL' : 'image_path = ?';
      final changed = await txn.update(table, {'image_path': path, 'local_ink': null, 'photo_pins': null},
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
