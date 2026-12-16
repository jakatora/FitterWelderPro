import 'dart:convert';
import 'package:flutter/foundation.dart' show setEquals;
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
  const PidWorkLog(this.sheet, this.owner)
      : _retained = const {}, _previousSheet = false;

  PidWorkLog.forProject(PidProject project, this.owner)
      : sheet = project.id,
        _retained = project.retainedAnchors.toSet(),
        _previousSheet = project.origin == 'dexpi' && project.retainedArrows > 0;

  final Set<String> _retained;
  final bool _previousSheet;

  // A standalone sheet keeps its entire old background. A registered
  // photo retains only the unmatched strokes, not every item on the photo.
  bool previousReading(PipeTrace? part) => _previousSheet ||
      (part != null && _retained.isNotEmpty &&
          _retained.contains(PidStore.retainedKey(part)));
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

  // Compare only drawing data used in the preview. Do not fetch a new
  // memo to replace the one the user has reviewed and approved.
  static String partSignature(PipeTrace part) {
    final i = part.info;
    return jsonEncode([
      i.kind.name,
      i.tag,
      i.route,
      i.localRoute,
      i.routeConflict,
      i.dn,
      i.dnOrigin,
      i.pipeFluidCode,
      if (i.pipeFluidCode.isNotEmpty) i.fluidSource(false),
      // A reversal has the same location key, but changes the direction
      // shown in the preview and must invalidate an open export.
      if (i.flowMark case final flow?)
        [flow.json(), part.x1, part.y1, part.x2, part.y2],
      i.needsReview,
      i.noun(true),
      i.noun(false),
      if (i.evidence case final box?)
        [box.left, box.top, box.right, box.bottom],
    ]);
  }

  Future<void> checkExport(
      Map<String, ({int revision, String signature})> expected,
      int width,
      int height) async {
    owner.requireCurrent();
    if (expected.isEmpty) throw const PidWorkConflict();
    final db = await PidStore.db(owner);
    await db.transaction((tx) async {
      final rows = await tx.query('drawings',
          columns: ['parts', 'notes', 'w', 'h', 'origin'],
          where: 'id=?',
          whereArgs: [sheet]);
      final drawing = rows.singleOrNull;
      if (drawing == null || drawing['w'] != width || drawing['h'] != height) {
        throw const PidWorkConflict();
      }
      // A refused DEXPI refresh can leave every pixel, work revision and
      // part signature unchanged while changing the warning in the report.
      final versionsXml = await tx.query('xml_import_versions',
          columns: ['retainedAnchors'], where: 'drawing=?', whereArgs: [sheet]);
      final raw = versionsXml.singleOrNull?['retainedAnchors'] as String?;
      final retained = (jsonDecode(raw ?? '[]') as List).cast<String>().toSet();
      final parts = (jsonDecode(drawing['parts'] as String) as List)
          .cast<Map>().map(PipeTrace.read).toList();
      retained.addAll(await PidStore.retainedPhotoArrows(sheet, parts));
      if (!setEquals(_retained, retained) ||
          _previousSheet != (drawing['origin'] == 'dexpi' && retained.isNotEmpty)) {
        throw const PidWorkConflict();
      }
      final revisions = await tx.query('field_work',
          columns: ['anchor', 'revision'],
          where: 'drawing=?',
          whereArgs: [sheet]);
      final versions = {
        for (final row in revisions) row['anchor']: row['revision']
      };
      final found = <String, String>{};
      for (final part in parts) {
        final key = partKey(part);
        if (!expected.containsKey(key)) continue;
        if (found.containsKey(key)) throw const PidWorkConflict();
        found[key] = partSignature(part);
      }
      for (final raw
          in (jsonDecode(drawing['notes'] as String) as List).cast<Map>()) {
        final note = PidNote.read(raw);
        final key = labelKey(note);
        if (expected.containsKey(key)) found[key] = note.text.trim();
      }
      for (final item in expected.entries) {
        if (versions[item.key] != item.value.revision ||
            found[item.key] != item.value.signature) {
          throw const PidWorkConflict();
        }
      }
      owner.requireCurrent();
    });
    owner.requireCurrent();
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
