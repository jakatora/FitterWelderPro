import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show compute, setEquals, visibleForTesting;
import 'package:image/image.dart' as img;

import '../../database/local_record_owner.dart';
import '../../services/data_backup.dart';
import 'pid_info.dart';
import 'pid_project.dart';
import 'pid_reader.dart';
import 'pid_schedule.dart';
import 'pid_sheet_code.dart';
import 'pid_vector_anchor.dart';
import 'pid_work_log.dart';

class PidSheetExists implements Exception {}

class PidSheetOwnerMismatch implements Exception {}

class PidSheetTooLarge implements Exception {}

typedef _Row = Map<String, Object?>;
typedef _Rows = Map<String, List<_Row>>;

/// A snapshot of exactly one saved sheet. Never open a supplied SQLite
/// database, use a supplied identifier in SQL, or extract named ZIP paths.
/// The owner check prevents profile mix-ups. This ZIP is NOT encrypted.
class PidSheetBackup {
  PidSheetBackup._(this._owner, this._rows);
  final LocalRecordOwner _owner;
  final _Rows _rows;
  static const maxBytes = 64 * 1024 * 1024;
  static const _metaLimit = 8 * 1024 * 1024;
  static const _entry = 'pid-sheet.json';
  static const _fields = {
    'drawings':
        'id name w h image detail parts notes origin updated assemblyScan industry markScan reviewRevision',
    'detail_photos': 'drawing anchor image turns focus',
    'source_regions': 'drawing region',
    'xml_import_versions': 'drawing revision retainedAnchors',
    'xml_register_files': 'id name document updated',
    'xml_coverage': 'drawing unplaced artworkSkipped',
    'part_schedules': 'drawing file data',
    'pdf_symbol_geometry': 'drawing turns anchors applied revision',
    'field_work': 'drawing anchor label state memo revision',
  };
  static const _numbers = {
    'w',
    'h',
    'updated',
    'assemblyScan',
    'markScan',
    'reviewRevision',
    'turns',
    'revision',
    'unplaced',
    'artworkSkipped'
  };
  static const _binary = {'image', 'detail', 'document'};
  static String _key(String table) =>
      table == 'drawings' || table == 'xml_register_files' ? 'id' : 'drawing';
  static String _scope(LocalRecordOwner owner) =>
      sha256.convert(utf8.encode('pid-sheet/v1/${owner.key}')).toString();

  _Row get _main => _rows['drawings']!.single;
  String get id => _main['id'] as String;
  String get code => pidArchiveCode(id);
  String get name => _main['name'] as String;
  int get photos => _rows['detail_photos']!.length;
  bool get hasLegend =>
      _rows['detail_photos']!.any((p) => p['anchor'] == 'sheet-legend');
  int get jobs => _rows['field_work']!.length;
  int get schedules => _rows['part_schedules']!.length;
  bool get hasRegister => _rows['xml_register_files']!.isNotEmpty;
  bool get guest => _owner.key == LocalRecordOwner.guest;
  Uint8List get preview => _main['image'] as Uint8List;
  Uint8List get displayImage => _main['detail'] as Uint8List? ?? preview;
  late final int parts = (jsonDecode(_main['parts'] as String) as List).length;
  late final int labels = (jsonDecode(_main['notes'] as String) as List).length;

  bool matches(List<PipeTrace> current) {
    final stored = jsonDecode(_main['parts'] as String) as List;
    if (stored.length != current.length) return false;
    for (var i = 0; i < stored.length; i++) {
      if (jsonEncode(PipeTrace.read(stored[i]).toJson()) !=
          jsonEncode(current[i].toJson())) {
        return false;
      }
    }
    return true;
  }

  static Future<PidSheetBackup> capture(
      String id, LocalRecordOwner owner) async {
    owner.requireCurrent();
    // Drain queued edits and perform any pending sheet migrations first.
    if (await PidStore.get(id, owner) == null) throw StateError('Missing P&ID');
    final db = await PidStore.db(owner);
    final rows = await db.transaction((tx) async {
      final result = <String, List<_Row>>{};
      var size = 0;
      for (final table in _fields.keys) {
        owner.requireCurrent();
        final columns = _fields[table]!.split(' ');
        final where = '${_key(table)}=?';
        final sizes =
            columns.map((c) => 'ifnull(length(CAST($c AS BLOB)),0)').join('+');
        final stat = (await tx.rawQuery(
                'SELECT SUM($sizes) AS bytes FROM $table WHERE $where', [id]))
            .single;
        size += stat['bytes'] as int? ?? 0;
        if (size > maxBytes) throw PidSheetTooLarge();
        result[table] = await tx.query(table,
            columns: columns, where: where, whereArgs: [id], orderBy: 'rowid');
      }
      owner.requireCurrent();
      return result;
    });
    owner.requireCurrent();
    if (rows['drawings']!.length != 1) throw StateError('Missing P&ID');
    return PidSheetBackup._(owner, rows);
  }

  @visibleForTesting
  Uint8List encode() {
    _owner.requireCurrent();
    return _pack((_scope(_owner), _rows));
  }

  Future<Uint8List> pack() async {
    _owner.requireCurrent();
    final bytes = await compute(_pack, (_scope(_owner), _rows));
    _owner.requireCurrent();
    return bytes;
  }

  static Uint8List _pack((String, _Rows) snapshot) {
    final blobs = <String, Uint8List>{};
    Object? field(Object? value) {
      if (value is! Uint8List) return value;
      final path = 'bin/${blobs.length}';
      blobs[path] = value;
      return path;
    }

    final meta = utf8.encode(jsonEncode({
      'version': 1,
      'profile': snapshot.$1,
      'rows': {
        for (final table in snapshot.$2.entries)
          table.key: [
            for (final row in table.value)
              {for (final col in row.entries) col.key: field(col.value)}
          ]
      },
    }));
    if (meta.length > _metaLimit || blobs.length > 512) {
      throw PidSheetTooLarge();
    }
    final out = BytesBuilder(copy: false);
    final zip = ZipBuilder(out.add)..addFile(_entry, meta);
    for (final file in blobs.entries) {
      zip.addFile(file.key, file.value);
    }
    zip.finish();
    if (out.length > maxBytes) throw PidSheetTooLarge();
    return out.takeBytes();
  }

  @visibleForTesting
  static PidSheetBackup decode(Uint8List bytes, LocalRecordOwner owner) {
    owner.requireCurrent();
    return PidSheetBackup._(owner, _unpack((bytes, _scope(owner))));
  }

  static Future<PidSheetBackup> open(
      Uint8List bytes, LocalRecordOwner owner) async {
    owner.requireCurrent();
    final rows = await compute(_unpack, (bytes, _scope(owner)));
    owner.requireCurrent();
    return PidSheetBackup._(owner, rows);
  }

  static void _check(bool ok) {
    if (!ok) throw const FormatException('Invalid P&ID sheet');
  }

  static _Rows _unpack((Uint8List, String) data) {
    if (data.$1.length > maxBytes) throw PidSheetTooLarge();
    final source = BytesZipSource(data.$1);
    final files = readZipDirectory(source);
    _check(files.length >= 2 &&
        files.length <= 513 &&
        files.first.name == _entry &&
        files.first.size <= _metaLimit);
    var total = 0;
    for (final f in files) {
      total += f.size;
      _check(f.method == 0 && f.compressedSize == f.size && total <= maxBytes);
    }
    final meta =
        jsonDecode(utf8.decode(readZipEntryBytes(source, files.first))) as Map;
    _check(meta['version'] == 1);
    if (meta['profile'] != data.$2) throw PidSheetOwnerMismatch();
    final tables = meta['rows'] as Map<String, dynamic>;
    _check(setEquals(tables.keys.toSet(), _fields.keys.toSet()));
    final id = ((tables['drawings'] as List).single as Map)['id'] as String;
    _check(id.isNotEmpty &&
        id.length <= 512 &&
        !id.startsWith('register-') &&
        !id.contains('\u0000'));
    final rows = <String, List<_Row>>{};
    var index = 1;
    for (final table in _fields.keys) {
      final columns = _fields[table]!.split(' ').toSet();
      rows[table] = [];
      for (final raw in tables[table] as List) {
        final row = Map<String, Object?>.from(raw);
        _check(row[_key(table)] == id && setEquals(columns, row.keys.toSet()));
        for (final key in columns) {
          final value = row[key];
          if (value == null &&
              const {'detail', 'focus', 'retainedAnchors'}.contains(key)) {
            continue;
          }
          if (_binary.contains(key)) {
            _check(index < files.length &&
                value == 'bin/${index - 1}' &&
                files[index].name == value);
            final bytes = readZipEntryBytes(source, files[index++]);
            _check(bytes.isNotEmpty);
            if (key != 'document') {
              final info = img.findDecoderForData(bytes)?.startDecode(bytes);
              _check(info != null &&
                  info.width > 0 &&
                  info.height > 0 &&
                  info.width * info.height <= 64000000);
            }
            row[key] = bytes;
          } else {
            _check(_numbers.contains(key)
                ? value is int && value >= 0
                : value is String);
          }
        }
        _validate(table, row);
        rows[table]!.add(row);
      }
    }
    _check(index == files.length);
    return rows;
  }

  static void _validate(String table, _Row row) {
    List list(String k) => jsonDecode(row[k] as String) as List;
    switch (table) {
      case 'drawings':
        PidIndustry.values.byName(row['industry'] as String);
        final w = row['w'] as int, h = row['h'] as int;
        _check(w > 0 &&
            h > 0 &&
            w * h <= 64000000 &&
            w <= 64000000 &&
            h <= 64000000);
        for (final item in list('parts')) {
          final part = PipeTrace.read(item);
          _check(part.length.isFinite);
        }
        for (final item in list('notes')) {
          _check(PidNote.read(item).box.isFinite);
        }
      case 'detail_photos':
      case 'source_regions':
        if (row['region'] != null || row['focus'] != null) {
          final area = list(table == 'source_regions' ? 'region' : 'focus');
          final scale = table == 'source_regions' ? 100000 : 1;
          _check(area.length == 4 &&
              area.every((v) =>
                  v is num &&
                  v >= 0 &&
                  v <= scale &&
                  (scale == 1 || v is int)) &&
              area[0] < area[2] &&
              area[1] < area[3]);
        }
      case 'xml_import_versions':
        if (row['retainedAnchors'] != null) {
          _check(list('retainedAnchors').every((a) => a is String));
        }
      case 'field_work':
        PidWorkState.values.byName(row['state'] as String);
      case 'part_schedules':
        for (final item in list('data')) {
          PidScheduleRow.read(item);
        }
      case 'pdf_symbol_geometry':
        for (final item in list('anchors')) {
          PidVectorAnchor.read(item);
        }
        _check(jsonDecode(row['applied'] as String) is Map);
    }
  }

  Future<void> restore() async {
    _owner.requireCurrent();
    final db = await PidStore.db(_owner);
    await db.transaction((tx) async {
      for (final table in _fields.keys) {
        _owner.requireCurrent();
        final key = _key(table);
        final found = await tx.query(table,
            columns: [key], where: '$key=?', whereArgs: [id], limit: 1);
        if (found.isNotEmpty) throw PidSheetExists();
        for (final row in _rows[table]!) {
          await tx.insert(table, row);
        }
      }
      _owner.requireCurrent();
    });
    _owner.requireCurrent();
  }
}
