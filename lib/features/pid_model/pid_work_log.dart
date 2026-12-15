import 'dart:convert';
import 'package:flutter/material.dart' show StringCharacters;
import '../../database/local_record_owner.dart';
import 'pid_project.dart';
import 'pid_reader.dart';

enum PidWorkState { planned, started, done }

class PidWorkEntry {
  const PidWorkEntry(
      this.anchor, this.label, this.state, this.memo, this.revision);
  final String anchor, label, memo;
  final PidWorkState state;
  final int revision;
}

class PidWorkConflict implements Exception {
  const PidWorkConflict();
}

/// Private field records are separate from OCR captions, translations and
/// drawing exports. Coordinates refer to the unrotated original sheet.
class PidWorkLog {
  const PidWorkLog(this.sheet, this.owner);
  final String sheet;
  final LocalRecordOwner owner;
  static const maxLength = 1000;

  // Pipe direction and corrected tags may change without moving the part.
  // Never identify a repeated component by its tag alone.
  static String partKey(PipeTrace p) {
    final reverse = p.x1 > p.x2 || (p.x1 == p.x2 && p.y1 > p.y2);
    return jsonEncode([
      'part',
      p.info.kind.name,
      p.info.drawingReference?.id,
      if (reverse) ...[p.x2, p.y2, p.x1, p.y1] else ...[p.x1, p.y1, p.x2, p.y2],
    ]);
  }

  static String labelKey(PidNote n) => jsonEncode([
        'label',
        n.text.trim().toUpperCase(),
        n.box.left,
        n.box.top,
        n.box.right,
        n.box.bottom,
      ]);

  Future<Map<String, PidWorkEntry>> read() async {
    owner.requireCurrent();
    final rows = await (await PidStore.db(owner)).query('field_work',
        where: 'drawing=?', whereArgs: [sheet], orderBy: 'revision DESC');
    owner.requireCurrent();
    final entries = <String, PidWorkEntry>{};
    for (final row in rows) {
      final anchor = row['anchor'] as String;
      entries[anchor] = PidWorkEntry(
          anchor,
          row['label'] as String,
          PidWorkState.values.byName(row['state'] as String),
          row['memo'] as String,
          row['revision'] as int);
    }
    return entries;
  }

  /// A stale editor must not overwrite a newer entry, recreate a removed
  /// entry or leave an orphan after the sheet was deleted.
  Future<PidWorkEntry?> write(
      String anchor, String label, PidWorkState? state, String memo,
      {required int? expected}) async {
    owner.requireCurrent();
    final text = memo.trim();
    if (anchor.trim().isEmpty ||
        label.trim().isEmpty ||
        text.characters.length > maxLength) {
      throw const FormatException('Invalid work record');
    }
    final db = await PidStore.db(owner);
    final result = await db.transaction((tx) async {
      owner.requireCurrent();
      final parent = await tx.query('drawings',
          columns: ['id'], where: 'id=?', whereArgs: [sheet]);
      if (parent.isEmpty) throw const PidWorkConflict();
      const where = 'drawing=? AND anchor=?';
      final args = [sheet, anchor];
      final rows = await tx.query('field_work',
          columns: ['revision'], where: where, whereArgs: args);
      if (rows.singleOrNull?['revision'] != expected) {
        throw const PidWorkConflict();
      }
      if (state == null) {
        await tx.delete('field_work', where: where, whereArgs: args);
        owner.requireCurrent();
        return null;
      }
      final now = DateTime.now().microsecondsSinceEpoch;
      final stamp = expected != null && now <= expected ? expected + 1 : now;
      final values = {
        'label': label,
        'memo': text,
        'state': state.name,
        'revision': stamp
      };
      if (expected == null) {
        await tx.insert(
            'field_work', {'drawing': sheet, 'anchor': anchor, ...values});
      } else {
        await tx.update('field_work', values, where: where, whereArgs: args);
      }
      owner.requireCurrent();
      return PidWorkEntry(anchor, label, state, text, stamp);
    });
    owner.requireCurrent();
    return result;
  }
}
