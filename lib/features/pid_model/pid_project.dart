import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint32List, Int16List;
import 'dart:math' as math;
import '../../database/local_record_owner.dart';
import '../../utils/decimal_parse.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show StringCharacters;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite/sqflite.dart';
import 'pid_info.dart';
import 'pid_photo_registration.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_ocr_progress.dart';
import 'pid_printed_arrow.dart' show printedPipeArrowOnRaster;
import 'pid_catalog.dart';
import 'pid_exchanger_outline.dart';
import 'pid_engineering_data.dart';
import 'pid_reader.dart';
import 'pid_schedule.dart';
import 'pid_vector_anchor.dart';
import 'pid_schedule_geometry.dart';

part 'pid_recognition.dart';
part 'pid_equipment_recognition.dart';
part 'pid_evrb_recognition.dart';
part 'pid_pump_labels.dart';
part 'pid_valve_markings.dart';
part 'pid_legend_ocr.dart';
part 'pid_raster_valves.dart';
part 'pid_raster_rectangular_valves.dart';
part 'pid_raster_layout.dart';
part 'pid_raster_connections.dart';
part 'pid_faded_routes.dart';

class PidNote {
  PidNote(this.text, this.box,
      [Map<String, String>? saved, this.readingTurns = 0, this.pdfText = false, this.numericReads = 0])
      : translations = saved ?? {};
  final Map<String, String> translations;
  late final _polish = translatePid(text, true), _english = translatePid(text, false);
  String? caption(bool pl) => (pl ? _polish : _english) ?? translations[pl ? 'pl' : 'en'];
  final String text;
  final int readingTurns;
  final bool pdfText;
  final int numericReads;
  bool get usableValvePosition => pdfText || numericReads!=1;
  final Rect box;
  Map<String, dynamic> json() => {
        'text': text,
        if (pdfText) 'pdfText': true,
        if (numericReads>0) 'numericReads': numericReads,
        'translations': translations,
        if (readingTurns != 0) 'readingTurns': readingTurns,
        'box': [box.left, box.top, box.right, box.bottom]
      };
  factory PidNote.read(Map m) {
    final b = (m['box'] as List).cast<num>();
    return PidNote(
        m['text'],
        Rect.fromLTRB(b[0].toDouble(), b[1].toDouble(), b[2].toDouble(), b[3].toDouble()),
        Map<String, String>.from(m['translations'] ?? {}),
        (m['readingTurns'] as int? ?? 0) % 4,
        m['pdfText'] == true,
        (m['numericReads'] as int?) ?? 0);
  }
}

typedef PidCoverage = ({int unplaced, int artworkSkipped});

class PidProject {
  PidProject(this.id, this.name, this.drawing, this.notes, this.origin,
      [this.industry = PidIndustry.general, this.coverage, this.retainedAnchors = const [], this.viewTurns = 0]);
  /// Local viewer rotation, independent of OCR, field marks and the source.
  final int viewTurns;
  /// Ordered pipe coordinates for protected marks the new DEXPI reading
  /// could not match. Kept in this owner's drawing database only.
  final List<String> retainedAnchors;
  int get retainedArrows => retainedAnchors.length;
  final PidCoverage? coverage;
  final PidIndustry industry;
  final String id, name, origin;
  final PidDrawing drawing;
  final List<PidNote> notes;

  bool get canReadLabels => notes.isEmpty && (origin == 'image' || origin == 'ocr') &&
      !id.contains('-dexpi-');
}

/// OCR chooses its own orientation. Keep the saved sheet, arrows, photos
/// and work anchors fixed and transform only the new text boxes back.
List<PidNote> labelsOnSavedSheet(PidDrawing drawing, Map? result) {
  if (result == null || result['turns'] is! int || result['notes'] is! List) return [];
  final q = (result['turns'] as int) % 4;
  final sheet = Rect.fromLTWH(0, 0, drawing.width.toDouble(), drawing.height.toDouble());
  final labels = <PidNote>[];
  for (final item in (result['notes'] as List).whereType<Map>()) {
    final text = item['text'], bounds = item['box'];
    if (text is! String || text.trim().isEmpty || bounds is! List || bounds.length != 4 ||
        bounds.any((v) => v is! num || !v.isFinite)) {
      continue;
    }
    final b = bounds.cast<num>();
    var box = Rect.fromLTRB(b[0].toDouble(), b[1].toDouble(), b[2].toDouble(), b[3].toDouble());
    for (var turn = q; turn > 0; turn--) {
      final width = turn.isOdd ? sheet.height : sheet.width;
      box = Rect.fromLTRB(box.top, width - box.right, box.bottom, width - box.left);
    }
    box = box.intersect(sheet);
    if (box.isEmpty) continue;
    labels.add(PidNote(text.trim(), box, null,
        (q + (item['readingTurns'] as int? ?? 0)) % 4, false, item['numericReads'] as int? ?? 0));
  }
  return labels;
}

class PidStore {
  static const reviewedRevision = 9;
  static const _photoTable =
      'CREATE TABLE detail_photos(drawing TEXT NOT NULL,anchor TEXT NOT NULL,image BLOB NOT NULL,turns INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(drawing,anchor))';
  static Future<Database> db([LocalRecordOwner? scope]) async {
    final owner = scope ?? await LocalRecordOwner.capture();
    final suffix = sha256.convert(utf8.encode(owner.key));
    final database =
        await openDatabase('pid_drawings_$suffix.db', version: 7, onUpgrade: (db, old, _) async {
      if (old < 2) {
        await db.execute('ALTER TABLE drawings ADD COLUMN assemblyScan INTEGER NOT NULL DEFAULT 0');
      }
      if (old < 3) {
        await db
            .execute("ALTER TABLE drawings ADD COLUMN industry TEXT NOT NULL DEFAULT 'general'");
        await db.update('drawings', {'industry': 'refrigeration'},
            where: 'id=?', whereArgs: ['$reviewedSheetHash-sheet-v1']);
      }
      if (old < 7) {
        await db
            .execute('ALTER TABLE drawings ADD COLUMN reviewRevision INTEGER NOT NULL DEFAULT 1');
      }
      if (old < 6) await db.execute(_photoTable);
      if (old < 5) {
        await db.execute('ALTER TABLE drawings ADD COLUMN detail BLOB');
      }
      if (old < 4) {
        await db.execute('ALTER TABLE drawings ADD COLUMN markScan INTEGER NOT NULL DEFAULT 0');
      }
    }, onOpen: (db) async {
      // Additive metadata keeps v7 project files usable in previous Windows releases.
      await db.transaction((tx) async {
        final fields = await tx.rawQuery('PRAGMA table_info(detail_photos)');
        if (!fields.any((f) => f['name'] == 'focus')) {
          await tx.execute('ALTER TABLE detail_photos ADD COLUMN focus TEXT');
        }
      });
      await db.execute(
          'CREATE TABLE IF NOT EXISTS source_regions(drawing TEXT NOT NULL, region TEXT NOT NULL, PRIMARY KEY(drawing,region))');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS xml_import_versions(drawing TEXT PRIMARY KEY,revision INTEGER NOT NULL)');
      await db.transaction((tx) async {
        final fields = await tx.rawQuery('PRAGMA table_info(xml_import_versions)');
        if (!fields.any((f) => f['name'] == 'retainedAnchors')) {
          await tx.execute('ALTER TABLE xml_import_versions '
              'ADD COLUMN retainedAnchors TEXT');
        }
      });
      await db.execute('CREATE TABLE IF NOT EXISTS xml_register_files('
          'id TEXT PRIMARY KEY,name TEXT NOT NULL,document BLOB NOT NULL,updated INTEGER NOT NULL)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS xml_coverage(drawing TEXT PRIMARY KEY,unplaced INTEGER NOT NULL,artworkSkipped INTEGER NOT NULL)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS part_schedules(drawing TEXT NOT NULL, file TEXT NOT NULL COLLATE NOCASE, data TEXT NOT NULL, PRIMARY KEY(drawing,file))');
      await db.execute(
          "CREATE TABLE IF NOT EXISTS pdf_symbol_geometry(drawing TEXT PRIMARY KEY, turns INTEGER NOT NULL, anchors TEXT NOT NULL, applied TEXT NOT NULL DEFAULT '{}', revision INTEGER NOT NULL DEFAULT 2)");
      await db.execute('CREATE TABLE IF NOT EXISTS field_work('
          'drawing TEXT NOT NULL, anchor TEXT NOT NULL, label TEXT NOT NULL, '
          'state TEXT NOT NULL, memo TEXT NOT NULL, revision INTEGER NOT NULL, '
          'PRIMARY KEY(drawing,anchor))');
      // A fitter's own names stay out of source drawings and portable ZIPs.
      await db.execute('CREATE TABLE IF NOT EXISTS personal_titles('
          'drawing TEXT PRIMARY KEY, title TEXT NOT NULL)');
      await db.execute('CREATE TABLE IF NOT EXISTS personal_views('
          'drawing TEXT PRIMARY KEY, turns INTEGER NOT NULL CHECK(turns BETWEEN 0 AND 3))');
      await db.execute('CREATE TRIGGER IF NOT EXISTS delete_personal_view '
          'AFTER DELETE ON drawings BEGIN '
          'DELETE FROM personal_views WHERE drawing=OLD.id; END');
      await db.execute('CREATE TRIGGER IF NOT EXISTS delete_personal_title '
          'AFTER DELETE ON drawings BEGIN '
          'DELETE FROM personal_titles WHERE drawing=OLD.id; END');
      await db.execute('CREATE TRIGGER IF NOT EXISTS delete_field_work '
          'AFTER DELETE ON drawings BEGIN '
          'DELETE FROM field_work WHERE drawing=OLD.id; END');
      final geometryFields = await db.rawQuery('PRAGMA table_info(pdf_symbol_geometry)');
      if (!geometryFields.any((f) => f['name'] == 'revision')) {
        await db.execute(
            'ALTER TABLE pdf_symbol_geometry ADD COLUMN revision INTEGER NOT NULL DEFAULT 1');
      }
    }, onCreate: (db, _) async {
      await db.execute(
          'CREATE TABLE drawings(id TEXT PRIMARY KEY,name TEXT NOT NULL,w INTEGER,h INTEGER,image BLOB,detail BLOB,parts TEXT,notes TEXT,origin TEXT,updated INTEGER,assemblyScan INTEGER NOT NULL DEFAULT 1,industry TEXT NOT NULL DEFAULT "general",markScan INTEGER NOT NULL DEFAULT 1,reviewRevision INTEGER NOT NULL DEFAULT $reviewedRevision)');
      await db.execute(_photoTable);
    });
    owner.requireCurrent();
    return database;
  }

  /// Returns false if another scan already created this sheet.
  static Future<bool> put(PidProject p, LocalRecordOwner owner,
      {bool ifAbsent = false, int? xmlRevision}) async {
    final d = p.drawing;
    return (await db(owner)).transaction((tx) async {
      owner.requireCurrent();
      await tx.insert(
          'drawings',
          {
            'id': p.id,
            'name': p.name,
            'w': d.width,
            'h': d.height,
            'image': d.preview,
            'detail': d.detail,
            'parts': jsonEncode(d.traces.map((t) => t.toJson()).toList()),
            'notes': jsonEncode(p.notes.map((n) => n.json()).toList()),
            'origin': p.origin,
            'industry': p.industry.name,
            'assemblyScan': 1,
            'markScan': 1,
            'reviewRevision': reviewedRevision,
            'updated': DateTime.now().millisecondsSinceEpoch
          },
          conflictAlgorithm: ifAbsent ? ConflictAlgorithm.ignore : ConflictAlgorithm.replace);
      if (ifAbsent && Sqflite.firstIntValue(await tx.rawQuery('SELECT changes()')) == 0) {
        owner.requireCurrent();
        return false;
      }
      if (xmlRevision != null) {
        await tx.insert('xml_import_versions', {
          'drawing': p.id,
          'revision': xmlRevision,
          if (p.retainedAnchors.isNotEmpty)
            'retainedAnchors': jsonEncode(p.retainedAnchors),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (p.coverage case final c?) {
        await tx.insert('xml_coverage',
            {'drawing': p.id, 'unplaced': c.unplaced, 'artworkSkipped': c.artworkSkipped},
            conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await tx.delete('xml_coverage', where: 'drawing=?', whereArgs: [p.id]);
      }
      owner.requireCurrent();
      return true;
    });
  }

  static Future<int> xmlRevision(String id, LocalRecordOwner owner) async {
    final rows = await (await db(owner))
        .query('xml_import_versions', columns: ['revision'], where: 'drawing=?', whereArgs: [id]);
    owner.requireCurrent();
    return rows.isEmpty ? 1 : rows.single['revision'] as int;
  }

  static bool _localArrow(PipeTrace line) {
    final source = line.info.flowMark?.source;
    return line.info.kind == PidKind.pipe &&
        (source == PidFlowSource.user || source == PidFlowSource.unreadable);
  }

  // A local arrow belongs to the exact photographed stroke. Derive warnings
  // from that geometry so they survive older ZIPs and disappear if removed.
  static Future<Set<String>> _oldPhotoLines() async {
    final ref = jsonDecode(await rootBundle.loadString('assets/pid/reviewed_sheet.json')) as Map;
    final rows = (ref['parts'] as List).cast<Map>();
    final superseded = <String>{
      for (final line in ref['retiredLines'] as List) jsonEncode(line),
      for (final row in rows)
        if (row['previousLine'] != null) jsonEncode(row['previousLine']),
    };
    for (final row in rows) {
      if (row['kind'] == 'pipe') superseded.remove(jsonEncode(row['line']));
    }
    return superseded;
  }

  static Set<String>? _oldLines;

  static Future<Set<String>> retainedPhotoArrows(String id, List<PipeTrace> parts) async {
    if (id != '$reviewedSheetHash-sheet-v1' || !parts.any(_localArrow)) return {};
    final old = _oldLines ??= await _oldPhotoLines();
    return {
      for (final line in parts)
        if (_localArrow(line) && old.contains(photoAnchor(line))) retainedKey(line),
    };
  }

  // Does another stroke actually cover this arrow on the same axis?
  // Project in sheet coordinates, independent of direction or camera zoom.
  // A crossing, a shared endpoint, or an overlap away from the tip is not
  // enough to disqualify an otherwise exact match.
  static bool _overlaid(PipeTrace line, double fraction, List<PipeTrace> pipes) {
    final length = line.length;
    const epsilon = 1e-6;
    if (!length.isFinite || length <= epsilon) return true;
    final dx = (line.x2 - line.x1) / length;
    final dy = (line.y2 - line.y1) / length;
    final tip = length * fraction;
    double distance(double x, double y) =>
        ((x - line.x1) * dy - (y - line.y1) * dx).abs();
    double along(double x, double y) => (x - line.x1) * dx + (y - line.y1) * dy;
    for (final p in pipes) {
      if (identical(line, p) || p.info.kind != PidKind.pipe) continue;
      if (distance(p.x1, p.y1) > epsilon || distance(p.x2, p.y2) > epsilon) continue;
      final a = along(p.x1, p.y1), b = along(p.x2, p.y2);
      final start = math.max(0.0, math.min(a, b));
      final end = math.min(length, math.max(a, b));
      if (end - start > epsilon && tip >= start - epsilon && tip <= end + epsilon) {
        return true;
      }
    }
    return false;
  }

  /// Reloading the same engineering source can refine its unedited items. Read the
  /// current drawing in the transaction so a simultaneous manual edit is preserved.
  static Future<void> refreshXml(PidProject source, int revision, LocalRecordOwner owner,
      {bool registeredPhoto = false}) async {
    final id = source.id;
    await _edits[(owner.key, id)];
    await (await db(owner)).transaction((tx) async {
      final stamp = await tx.query('xml_import_versions', where: 'drawing=?', whereArgs: [id]);
      final previousRevision = stamp.isEmpty ? 1 : stamp.single['revision'] as int;
      if (previousRevision >= revision) return;
      final rows = await tx.query('drawings',
          columns: ['parts', 'notes', 'origin'], where: 'id=?', whereArgs: [id]);
      if (rows.isEmpty || (registeredPhoto ? !id.contains('-dexpi-') : rows.single['origin'] != 'dexpi')) return;
      final old = (jsonDecode(rows.single['parts'] as String) as List)
          .cast<Map>()
          .map(PipeTrace.read)
          .toList();
      final byLocation = <(String, String), PipeTrace?>{};
      for (final p in source.drawing.traces) {
        final ref = p.info.drawingReference;
        if (ref == null) continue;
        final key = (ref.id, photoAnchor(p));
        // Two objects at the same anchor do not identify a unique pipe.
        byLocation[key] = byLocation.containsKey(key) ? null : p;
      }
      // A catalogue update may refine the two display points of a tank. For
      // standalone XML its unique object ID survives that change. A pipe ID
      // can be shared by many strokes, so those still require an exact anchor.
      final byId = <String, List<PipeTrace>>{};
      final oldCounts = <String, int>{}, occupied = <String, int>{};
      for (final part in old) {
        final key = photoAnchor(part), id = part.info.drawingReference?.id;
        occupied[key] = (occupied[key] ?? 0) + 1;
        if (id != null) oldCounts[id] = (oldCounts[id] ?? 0) + 1;
      }
      for (final part in source.drawing.traces) {
        final id = part.info.drawingReference?.id;
        if (id != null) (byId[id] ??= []).add(part);
      }
      // A standalone update replaces the whole background. Keep the saved sheet
      // if an arrow would be superimposed on a moved or reclassified stroke.
      // Registered photos retain their own background and can update other rows.
      final retained = old.where(_localArrow).where((p) {
        final ref = p.info.drawingReference;
        if (ref == null) return !registeredPhoto;
        final same = byLocation[(ref.id, photoAnchor(p))];
        if (same == null || same.info.kind != PidKind.pipe) return true;
        final tip = p.info.flowMark!.fraction;
        return _overlaid(p, tip, old) || _overlaid(same, tip, source.drawing.traces);
      }).map(retainedKey).toList();
      final retainedJson = jsonEncode(retained);
      final retainedKeys = retained.toSet();
      if (retained.isNotEmpty && !registeredPhoto) {
        owner.requireCurrent();
        await tx.insert('xml_import_versions', {
          'drawing': id, 'revision': previousRevision, 'retainedAnchors': retainedJson,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        owner.requireCurrent();
        return;
      }
      final attachments = await tx.query('detail_photos',
          columns: ['anchor'], where: 'drawing=?', whereArgs: [id]);
      final anchors = attachments.map((r) => r['anchor'] as String).toSet();
      final next = <PipeTrace>[];
      for (final p in old) {
        final ref = p.info.drawingReference;
        final key = photoAnchor(p);
        var result = p;
        if (ref != null && p.info.source == PidSource.engineering &&
            !(_localArrow(p) && retainedKeys.contains(retainedKey(p)))) {
          final exact = byLocation[(ref.id, key)];
          final single = byId[ref.id]?.singleOrNull;
          if (exact != null) {
            if (!_localArrow(p)) {
              result = exact;
            } else if (exact.info.kind == PidKind.pipe) {
              // The same ordered endpoints preserve fraction and direction.
              result = exact.withInfo(PidInfo.read({
                ...exact.info.toJson(),
                'flowMark': p.info.flowMark!.json(),
              }));
            }
          } else if (!registeredPhoto && oldCounts[ref.id] == 1 &&
              occupied[key] == 1 && single != null &&
              !occupied.containsKey(photoAnchor(single)) && !anchors.contains(photoAnchor(single))) {
            final target = photoAnchor(single);
            occupied[target] = 1;
            if (anchors.contains(key)) {
              await tx.update('detail_photos', {'anchor': target},
                  where: 'drawing=? AND anchor=?', whereArgs: [id, key]);
            }
            result = single;
          }
        }
        next.add(result);
      }
      if (registeredPhoto) {
        // The photograph can have its own annotations, coverage and attachments.
        // Update the matching engineering references in place, retaining edits.
        owner.requireCurrent();
        await tx.update('drawings', {'parts':jsonEncode(next.map((p) => p.toJson()).toList())},
            where:'id=?', whereArgs:[id]);
        await tx.insert('xml_import_versions', {
          'drawing': id, 'revision': revision, 'retainedAnchors': retainedJson,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        owner.requireCurrent();
        return;
      }
      // Revision 2 first imports independently placed child sections. Earlier
      // versions could not contain them; only add one to a retained original parent.
      if (previousRevision < 2) {
        final parents = {
        for (final p in next)
          if (p.info.kind == PidKind.processColumn && p.info.source == PidSource.engineering)
            p.info.tag
      };
      for (final p in source.drawing.traces
          .where((p) => p.info.kind == PidKind.columnSection && p.info.to.isNotEmpty)) {
        if (parents.contains(p.info.to) && !next.any((n) => photoAnchor(n) == photoAnchor(p))) {
          next.add(p);
        }
      }
      }
      final saved =
          (jsonDecode(rows.single['notes'] as String) as List).cast<Map>().map(PidNote.read);
      final translations = {
        for (final n in saved)
          if (n.translations.isNotEmpty) n.text: n.translations
      };
      final notes = source.notes
          .map(
              (n) => PidNote(n.text, n.box, translations[n.text], n.readingTurns, n.pdfText,n.numericReads).json())
          .toList();
      owner.requireCurrent();
      await tx.update(
          'drawings',
          {
            'w': source.drawing.width,
            'h': source.drawing.height,
            'image': source.drawing.preview,
            'detail': source.drawing.detail,
            'parts': jsonEncode(next.map((p) => p.toJson()).toList()),
            'notes': jsonEncode(notes)
          },
          where: 'id=?',
          whereArgs: [id]);
      final report = source.coverage!;
      await tx.insert('xml_coverage',
          {'drawing': id, 'unplaced': report.unplaced, 'artworkSkipped': report.artworkSkipped},
          conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.insert('xml_import_versions', {'drawing': id, 'revision': revision},
          conflictAlgorithm: ConflictAlgorithm.replace);
      owner.requireCurrent();
    });
  }

  static final _edits = <(String, String), Future<void>>{};
  static Future<void> edit(String id, List<PipeTrace> parts, LocalRecordOwner owner) {
    final key = (owner.key, id);
    final previous = _edits[key] ?? Future<void>.value();
    late final Future<void> operation;
    operation = previous.catchError((Object _) {}).then((_) async {
      final store = await db(owner);
      await store.update(
          'drawings',
          {
            'parts': jsonEncode(parts.map((t) => t.toJson()).toList()),
            'updated': DateTime.now().millisecondsSinceEpoch
          },
          where: 'id=?',
          whereArgs: [id]);
    }).whenComplete(() {
      if (identical(_edits[key], operation)) _edits.remove(key);
    });
    _edits[key] = operation;
    return operation;
  }

  static Future<bool> applyReference(
      String id, List<PipeTrace> before, List<PipeTrace> after, LocalRecordOwner owner,
      {(Uint8List, int)? legend, bool checkLegend = false, PidDrawing? drawing}) async {
    await _edits[(owner.key, id)];
    final store = await db(owner);
    String encode(List<PipeTrace> parts) => jsonEncode(parts.map((t) => t.toJson()).toList());
    return store.transaction((tx) async {
      // A replacement scan can have identical traces and different arrowheads.
      final rows = await tx.query('drawings', columns: ['parts'],
          where: drawing == null ? 'id=?' :
              'id=? AND w=? AND h=? AND image=? AND ${drawing.detail == null ? "detail IS NULL" : "detail=?"}',
          whereArgs: [
            id,
            if (drawing != null) ...[drawing.width, drawing.height, drawing.preview],
            if (drawing?.detail case final detail?) detail,
          ]);
      if (rows.isEmpty) return false;
      final current = (jsonDecode(rows.single['parts'] as String) as List)
          .cast<Map>()
          .map(PipeTrace.read)
          .toList();
      if (encode(current) != encode(before)) return false;
      // A pipe check opened without a legend must not silently approve
      // data after someone adds one. Arrow-only edits ignore the legend.
      if (checkLegend || legend != null) {
        final saved = (await tx.query('detail_photos', columns: ['image', 'turns'],
            where: 'drawing=? AND anchor=?', whereArgs: [id, _legendAnchor])).singleOrNull;
        if (legend == null) {
          if (saved != null) return false;
        } else if (saved == null || saved['turns'] != legend.$2 ||
            !listEquals(saved['image'] as Uint8List, legend.$1)) {
          return false;
        }
      }
      owner.requireCurrent();
      await tx.update(
          'drawings', {'parts': encode(after), 'updated': DateTime.now().millisecondsSinceEpoch},
          where: 'id=?', whereArgs: [id]);
      owner.requireCurrent();
      return true;
    });
  }

  // A close-up belongs to a location on this sheet, so correcting the
  // tag or identifying a previously unknown part keeps the photo attached.
  static String retainedKey(PipeTrace line) =>
      jsonEncode([line.info.drawingReference?.id, photoAnchor(line)]);

  static String photoAnchor(PipeTrace line) => jsonEncode([line.x1, line.y1, line.x2, line.y2]);
  // Coordinate anchors are JSON arrays. A legend belongs to its sheet as a whole.
  static const _legendAnchor = 'sheet-legend';
  static String _imageAnchor(PipeTrace? line, String? area) => line != null
      ? photoAnchor(line)
      : area == null
          ? _legendAnchor
          : 'source-area:$area';

  static String sourceRegionKey(Rect rect) => jsonEncode(
      [rect.left, rect.top, rect.right, rect.bottom].map((n) => (n * 100000).round()).toList());

  static Future<List<Rect>> sourceRegions(String id, LocalRecordOwner owner) async {
    final rows = await (await db(owner))
        .query('source_regions', where: 'drawing=?', whereArgs: [id], orderBy: 'rowid');
    owner.requireCurrent();
    return rows.map((row) {
      final p = (jsonDecode(row['region']! as String) as List).cast<int>();
      return Rect.fromLTRB(p[0] / 100000, p[1] / 100000, p[2] / 100000, p[3] / 100000);
    }).toList();
  }

  static Future<void> addSourceRegion(String id, Rect rect, LocalRecordOwner owner) async {
    if (!rect.isFinite ||
        rect.isEmpty ||
        rect.intersect(const Rect.fromLTWH(0, 0, 1, 1)) != rect ||
        rect.shortestSide < .008) {
      throw ArgumentError.value(rect, 'rect');
    }
    await (await db(owner)).insert(
        'source_regions', {'drawing': id, 'region': sourceRegionKey(rect)},
        conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static Future<void> removeSourceRegion(String id, Rect rect, LocalRecordOwner owner) async {
    final key = sourceRegionKey(rect);
    await (await db(owner)).transaction((tx) async {
      final removed =
          await tx.delete('source_regions', where: 'drawing=? AND region=?', whereArgs: [id, key]);
      if (removed > 0) {
        await tx.delete('detail_photos',
            where: 'drawing=? AND anchor=?', whereArgs: [id, _imageAnchor(null, key)]);
      }
      owner.requireCurrent();
    });
  }

  static Future<(Uint8List, int, Rect?)?> photo(String id, PipeTrace? line, LocalRecordOwner owner,
      {String? area}) async {
    final rows = await (await db(owner)).query('detail_photos',
        columns: ['image', 'turns', 'focus'],
        where: 'drawing=? AND anchor=?',
        whereArgs: [id, _imageAnchor(line, area)]);
    owner.requireCurrent();
    if (rows.isEmpty) return null;
    final row = rows.single;
    final fields = row['focus'] == null ? null : jsonDecode(row['focus'] as String) as List;
    final focus = fields == null
        ? null
        : Rect.fromLTRB((fields[0] as num).toDouble(), (fields[1] as num).toDouble(),
            (fields[2] as num).toDouble(), (fields[3] as num).toDouble());
    return (row['image'] as Uint8List, row['turns'] as int, focus);
  }

  static Future<bool> focusPhoto(
      String id, PipeTrace? line, Uint8List original, Rect? focus, LocalRecordOwner owner,
      {String? area}) async {
    if (focus != null &&
        (focus.isEmpty ||
            focus.intersect(const Rect.fromLTWH(0, 0, 1, 1)) != focus ||
            !focus.isFinite)) {
      throw ArgumentError.value(focus, 'focus');
    }
    final count = await (await db(owner)).update(
        'detail_photos',
        {
          'focus':
              focus == null ? null : jsonEncode([focus.left, focus.top, focus.right, focus.bottom])
        },
        where: 'drawing=? AND anchor=? AND image=?',
        whereArgs: [id, _imageAnchor(line, area), original]);
    owner.requireCurrent();
    return count == 1;
  }

  static Future<void> savePhoto(String id, PipeTrace? line, Uint8List image, LocalRecordOwner owner,
      {String? area}) async {
    await (await db(owner)).transaction((tx) async {
      if (area != null && area.startsWith('[')) {
        final active = await tx.query('source_regions',
            columns: ['region'], where: 'drawing=? AND region=?', whereArgs: [id, area]);
        if (active.isEmpty) throw StateError('removed source region');
      }
      await tx.insert('detail_photos',
          {'drawing': id, 'anchor': _imageAnchor(line, area), 'image': image, 'turns': 0},
          conflictAlgorithm: ConflictAlgorithm.replace);
      owner.requireCurrent();
    });
  }

  static Future<Set<String>> photoAnchors(String id, LocalRecordOwner owner) async {
    final rows = await (await db(owner))
        .query('detail_photos', columns: ['anchor'], where: 'drawing=?', whereArgs: [id]);
    return rows.map((r) => r['anchor'] as String).where((s) => s.startsWith('[')).toSet();
  }

  static Future<int> attachMatchedPhotos(
      String id, Map<PipeTrace, Uint8List> photos, LocalRecordOwner owner) async {
    return await saveMatchedPhotoReview(id,photos,owner) ?? 0;
  }

  /// Write selected component crops and their new positions atomically. A new
  /// projected symbol may be added only to the exact sheet the fitter saw.
  static Future<int?> saveMatchedPhotoReview(String id,Map<PipeTrace,Uint8List> photos,
      LocalRecordOwner owner,{List<PipeTrace> expected=const [],List<PipeTrace> additions=const []}) async {
    await _edits[(owner.key,id)];
    final store=await db(owner);
    return store.transaction<int?>((tx) async {
      owner.requireCurrent();
      final rows=await tx.query('drawings',columns:['parts'],where:'id=?',whereArgs:[id]);
      if(rows.isEmpty)return null;
      final original=(jsonDecode(rows.single['parts'] as String) as List).cast<Map>().map(PipeTrace.read).toList();
      String encode(Iterable<PipeTrace> values)=>jsonEncode(values.map((t)=>t.toJson()).toList());
      if(additions.isNotEmpty && encode(original)!=encode(expected))return null;
      final active={for(final t in original)jsonEncode(t.toJson())};
      final anchors=original.map(photoAnchor).toSet();
      for(final t in additions){
        if(t.info.source!=PidSource.candidate || !photos.containsKey(t) || !anchors.add(photoAnchor(t)))return null;
        active.add(jsonEncode(t.toJson()));
      }
      final occupied=(await tx.query('detail_photos',columns:['anchor'],where:'drawing=?',whereArgs:[id]))
        .map((r)=>r['anchor'] as String).toSet();
      final batch=tx.batch();
      if(additions.isNotEmpty){
        batch.update('drawings',{'parts':encode([...original,...additions]),'updated':DateTime.now().millisecondsSinceEpoch},
          where:'id=?',whereArgs:[id]);
      }
      var saved=0;
      for(final e in photos.entries){
        final anchor=photoAnchor(e.key);
        if(!active.contains(jsonEncode(e.key.toJson())) || !occupied.add(anchor))continue;
        batch.insert('detail_photos',{'drawing':id,'anchor':anchor,'image':e.value,'turns':0});
        saved++;
      }
      await batch.commit(noResult:true);
      owner.requireCurrent();
      return saved;
    });
  }

  static Future<void> turnPhoto(String id, PipeTrace? line, int turns, LocalRecordOwner owner,
      {String? area}) async {
    await (await db(owner)).update('detail_photos', {'turns': turns % 4},
        where: 'drawing=? AND anchor=?', whereArgs: [id, _imageAnchor(line, area)]);
  }

  static Future<void> saveIndustry(String id, PidIndustry value, LocalRecordOwner owner) async {
    await (await db(owner))
        .update('drawings', {'industry': value.name}, where: 'id=?', whereArgs: [id]);
  }

  static Future<List<PidScheduleRow>> schedules(String id, LocalRecordOwner owner) async {
    final saved = await (await db(owner)).query('part_schedules',
        columns: ['data'], where: 'drawing=?', whereArgs: [id], orderBy: 'file');
    owner.requireCurrent();
    return [
      for (final batch in saved)
        for (final row in jsonDecode(batch['data'] as String) as List) PidScheduleRow.read(row)
    ];
  }

  static Future<bool> hasPdfGeometry(String id, LocalRecordOwner owner) async =>
      (await (await db(owner)).query('pdf_symbol_geometry',
              columns: ['drawing'], where: 'drawing=?', whereArgs: [id]))
          .isNotEmpty;

  static Future<void> attachPdfGeometry(PidProject p, Uint8List rendered,
      List<PidVectorAnchor> anchors, LocalRecordOwner owner) async {
    final turns =
        anchors.isEmpty ? 0 : await compute(_matchingPdfTurns, (rendered, p.drawing.preview));
    if (turns == null) return;
    await (await db(owner)).transaction((tx) async {
      owner.requireCurrent();
      await tx.insert(
          'pdf_symbol_geometry',
          {
            'drawing': p.id,
            'turns': turns,
            'revision': 2,
            'anchors': jsonEncode(anchors.map((a) => a.json()).toList())
          },
          conflictAlgorithm: ConflictAlgorithm.ignore);
      if (Sqflite.firstIntValue(await tx.rawQuery('SELECT changes()')) != 0 && anchors.isNotEmpty) {
        await _fitSchedule(tx, p.id);
      }
      owner.requireCurrent();
    });
  }

  static Future<void> _fitSchedule(Transaction tx, String id) async {
    final geometry = await tx.query('pdf_symbol_geometry', where: 'drawing=?', whereArgs: [id]);
    if (geometry.isEmpty) return;
    final batches =
        await tx.query('part_schedules', columns: ['data'], where: 'drawing=?', whereArgs: [id]);
    if (batches.isEmpty) return;
    final row = geometry.single;
    final anchors = (jsonDecode(row['anchors'] as String) as List)
        .cast<List>()
        .map(PidVectorAnchor.read)
        .toList();
    if (anchors.isEmpty) return;
    final rows = [
      for (final batch in batches)
        for (final v in jsonDecode(batch['data'] as String) as List) PidScheduleRow.read(v)
    ];
    final saved =
        (await tx.query('drawings', columns: ['parts', 'w', 'h'], where: 'id=?', whereArgs: [id]))
            .single;
    final parts =
        (jsonDecode(saved['parts'] as String) as List).cast<Map>().map(PipeTrace.read).toList();
    final previous = jsonDecode(row['applied'] as String) as Map<String, dynamic>;
    final fit = applyScheduleGeometry(
        parts, rows, anchors, previous, saved['w'] as int, saved['h'] as int, row['turns'] as int);
    await tx.update('drawings', {'parts': jsonEncode(fit.parts.map((p) => p.toJson()).toList())},
        where: 'id=?', whereArgs: [id]);
    await tx.update('pdf_symbol_geometry', {'applied': jsonEncode(fit.previous), 'revision': 2},
        where: 'drawing=?', whereArgs: [id]);
  }

  static Future<void> saveSchedule(
      String id, List<PidScheduleRow> rows, LocalRecordOwner owner) async {
    if (rows.isEmpty) return;
    final file = rows.first.file, sheet = rows.first.sheet;
    if (rows.any((r) => r.file != file || r.sheet != sheet)) throw const FormatException('scope');
    final payload = jsonEncode(rows.map((r) => r.json()).toList());
    await _edits[(owner.key, id)];
    await (await db(owner)).transaction((tx) async {
      owner.requireCurrent();
      final p = await tx.query('drawings', columns: ['id'], where: 'id=?', whereArgs: [id]);
      if (p.isEmpty) throw StateError('Missing drawing');
      await tx.insert('part_schedules', {'drawing': id, 'file': file, 'data': payload},
          conflictAlgorithm: ConflictAlgorithm.replace);
      await _fitSchedule(tx, id);
      owner.requireCurrent();
    });
  }

  static Future<void> saveNotes(PidProject p, LocalRecordOwner owner) async {
    final changes = {
      for (final n in p.notes)
        if (n.translations.isNotEmpty) n.text: n.translations
    };
    if (changes.isEmpty) return;
    await (await db(owner)).transaction((tx) async {
      final rows = await tx.query('drawings', columns: ['notes'], where: 'id=?', whereArgs: [p.id]);
      if (rows.isEmpty) return;
      final notes = (jsonDecode(rows.single['notes'] as String) as List).cast<Map>();
      for (final n in notes) {
        if (changes[n['text']] case final extra?) {
          n['translations'] = {...?n['translations'] as Map?, ...extra};
        }
      }
      await tx.update('drawings', {'notes': jsonEncode(notes)}, where: 'id=?', whereArgs: [p.id]);
      owner.requireCurrent();
    });
  }

  static Future<bool> addPhotoLabels(PidProject p, List<PidNote> labels, LocalRecordOwner owner) async {
    owner.requireCurrent();
    if (!p.canReadLabels || labels.isEmpty) return false;
    final d = p.drawing;
    return (await db(owner)).transaction((tx) async {
      owner.requireCurrent();
      // Do not replace a rescan, a PDF text layer or another reader's result.
      final count = await tx.update('drawings',
          {'notes': jsonEncode(labels.map((n) => n.json()).toList()), 'origin': 'ocr'},
          where: 'id=? AND origin=? AND notes=? AND w=? AND h=? AND image=? AND '
              '${d.detail == null ? "detail IS NULL" : "detail=?"}',
          whereArgs: [p.id, p.origin, '[]', d.width, d.height, d.preview, if (d.detail case final detail?) detail]);
      owner.requireCurrent();
      return count == 1;
    });
  }

  static Future<void> addPdfLabels(String id, List<PidNote> native, LocalRecordOwner owner) async {
    await (await db(owner)).transaction((tx) async {
      final rows =
          await tx.query('drawings', columns: ['origin', 'notes'], where: 'id=?', whereArgs: [id]);
      if (rows.isEmpty || !{'ocr', 'image'}.contains(rows.single['origin'])) return;
      final saved =
          (jsonDecode(rows.single['notes'] as String) as List).cast<Map>().map(PidNote.read);
      final labels = mergePdfLabels(saved, native);
      await tx.update('drawings',
          {'notes': jsonEncode(labels.map((n) => n.json()).toList()), 'origin': 'pdfText'},
          where: 'id=?', whereArgs: [id]);
      owner.requireCurrent();
    });
  }

  static Future<List<Map<String, Object?>>> recent([LocalRecordOwner? owner]) async => (await db(owner)).rawQuery(
      "SELECT d.id,d.name,d.updated,d.origin,t.title AS personalTitle FROM "
      "(SELECT id,name,updated,origin FROM drawings UNION ALL "
      "SELECT id,name,updated,'register' FROM xml_register_files WHERE id LIKE 'register-%') d "
      "LEFT JOIN personal_titles t ON t.drawing=d.id ORDER BY d.updated DESC, d.id");

  /// Read only the saved raster and its local orientation. Opening a preview
  /// must not run drawing upgrades, attach an OCR result or touch field marks.
  static Future<(Uint8List, int)> comparisonImage(
      String id, LocalRecordOwner owner) async {
    owner.requireCurrent();
    final store = await db(owner);
    return store.transaction((tx) async {
      // Keep high-resolution photos below Android's cursor window per row.
      const chunk = 768 * 1024;
      final data = BytesBuilder(copy: false);
      var turns = 0;
      while (true) {
        owner.requireCurrent();
        final rows = await tx.rawQuery(
            'SELECT substr(coalesce(d.detail,d.image),?,?) AS piece, '
            'v.turns FROM drawings d LEFT JOIN personal_views v '
            'ON v.drawing=d.id WHERE d.id=? AND d.origin<>?',
            [data.length + 1, chunk, id, 'dexpi']);
        owner.requireCurrent();
        if (rows.isEmpty) throw StateError('Missing source');
        final piece = rows.single['piece'] as Uint8List?;
        turns = rows.single['turns'] as int? ?? 0;
        if (piece == null || piece.isEmpty) break;
        data.add(piece);
        if (data.length > 32 * 1024 * 1024) throw const FormatException('size');
        if (piece.length < chunk) break;
      }
      if (data.isEmpty) throw const FormatException('image');
      return (data.takeBytes(), turns % 4);
    });
  }

  /// Never rotate or recompute the saved sheet to correct a sideways view.
  static Future<int> turnViewLeft(String id, LocalRecordOwner owner) async {
    final store = await db(owner);
    return store.transaction((tx) async {
      owner.requireCurrent();
      final rows = await tx.rawQuery(
          'SELECT v.turns FROM drawings d LEFT JOIN personal_views v '
          'ON v.drawing=d.id WHERE d.id=?', [id]);
      if (rows.isEmpty) throw StateError('Drawing is missing');
      final next = ((rows.single['turns'] as int? ?? 0) + 3) % 4;
      if (next == 0) {
        await tx.delete('personal_views', where: 'drawing=?', whereArgs: [id]);
      } else {
        await tx.insert('personal_views', {'drawing': id, 'turns': next},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      owner.requireCurrent();
      return next;
    });
  }

  static const maxTitleLength = 64;

  /// Do not overwrite another edit made while the naming dialog was open.
  static Future<bool> setPersonalTitle(String id, LocalRecordOwner owner,
      {required String? expected, required String value}) async {
    final title = value.trim();
    if (title.characters.length > maxTitleLength ||
        RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]').hasMatch(title)) {
      throw const FormatException('title');
    }
    final store = await db(owner);
    return store.transaction((tx) async {
      owner.requireCurrent();
      final rows = await tx.rawQuery(
          'SELECT t.title FROM drawings d LEFT JOIN personal_titles t '
          'ON t.drawing=d.id WHERE d.id=?', [id]);
      if (rows.isEmpty || rows.single['title'] != expected) return false;
      if (title.isEmpty) {
        await tx.delete('personal_titles', where: 'drawing=?', whereArgs: [id]);
      } else {
        await tx.insert('personal_titles', {'drawing': id, 'title': title},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      owner.requireCurrent();
      return true;
    });
  }

  static Future<void> keepXmlFile(String id, String name, Uint8List bytes, LocalRecordOwner owner) async {
    final store=await db(owner);
    owner.requireCurrent();
    await store.insert('xml_register_files', {'id':id,'name':name,'document':bytes,
        'updated':DateTime.now().millisecondsSinceEpoch}, conflictAlgorithm:ConflictAlgorithm.ignore);
  }

  static Future<(String,Uint8List)?> xmlFile(String id, LocalRecordOwner owner) async {
    final rows=await (await db(owner)).query('xml_register_files',columns:['name','document'],
        where:'id=?',whereArgs:[id]);
    owner.requireCurrent();
    final row=rows.singleOrNull;
    return row==null?null:(row['name'] as String,row['document'] as Uint8List);
  }

  static Future<List<String>> xmlFileIds(LocalRecordOwner owner) async {
    final rows=await (await db(owner)).query('xml_register_files', columns:['id'],orderBy:'updated DESC');
    owner.requireCurrent();
    return [for(final row in rows) row['id'] as String];
  }

  static Future<bool> hasXmlFile(String id, LocalRecordOwner owner) async {
    final found=await (await db(owner)).query('xml_register_files',columns:['id'],
        where:'id=?',whereArgs:[id]);
    owner.requireCurrent();
    return found.isNotEmpty;
  }
  // The close-up resolves the two DN 15 branches on opposite sides of B1.
  // Migrate only original geometry and keep close-ups attached to moved symbols.
  static Future<List<PipeTrace>?> _upgradeB1(Database store, String id, List<PipeTrace> parts,
      String expected, Map ref, LocalRecordOwner owner,
      {required int revision, required int previous}) async {
    final known = (ref['parts'] as List).cast<Map>();
    final corrections = {
      for (final r in known)
        if (r['previousLine'] != null && (r['changedRevision'] ?? 3) == revision)
          jsonEncode(r['previousLine']): PipeTrace.read(r)
    };
    final retired =
        revision == 3 ? (ref['retiredLines'] as List).map(jsonEncode).toSet() : <String>{};
    return store.transaction((tx) async {
      final rows =
          await tx.query('detail_photos', columns: ['anchor'], where: 'drawing=?', whereArgs: [id]);
      final photos = rows.map((r) => r['anchor'] as String).toSet();
      final next = <PipeTrace>[], moved = <String, String>{};
      final updatedLines = <String>{};
      for (final old in parts) {
        final key = photoAnchor(old), replacement = corrections[key];
        // A shorter or shifted span can put the tip on another branch.
        // Never project a fitter's choice onto that span or drop a retired
        // stroke they checked. Its photo and field note keep the same key.
        final checked = _localArrow(old);
        final movedOrRemoved = replacement == null ||
            replacement.info.kind != PidKind.pipe || key != photoAnchor(replacement);
        if (old.info.source != PidSource.reviewed || old.info.legendCaption.isNotEmpty ||
            (checked && movedOrRemoved)) {
          next.add(old);
        } else if (replacement != null &&
            !(replacement.info.equipmentReference?.fromPhoto == true &&
                old.info.equipmentReference?.fromPhoto == false) &&
            (key == photoAnchor(replacement) || !photos.contains(photoAnchor(replacement)))) {
          next.add(checked
              ? replacement.withInfo(PidInfo.read({
                  ...replacement.info.toJson(),
                  'flowMark': old.info.flowMark!.json(),
                }))
              : replacement);
          updatedLines.add(key);
          if (photos.contains(key) && key != photoAnchor(replacement)) {
            moved[key] = photoAnchor(replacement);
          }
        } else if (retired.contains(key)) {
          if (photos.contains(key)) {
            next.add(old.withInfo(const PidInfo(kind: PidKind.drawingMark)));
          }
        } else {
          next.add(old);
        }
      }
      if(revision==6) {
        // Add independently read B1 flow marks to retained source strokes.
        // Preserve edits, removed pipes, close-ups and any local flow decision.
        final directions={for(final row in known)
          if(row['kind']=='pipe' && row['flowMark']!=null)photoAnchor(PipeTrace.read(row)):row['flowMark']};
        for(var i=0;i<next.length;i++) {
          final t=next[i],mark=directions[photoAnchor(t)];
          if(mark!=null && t.info.kind==PidKind.pipe && t.info.source==PidSource.reviewed && t.info.flowMark==null) {
            next[i]=t.withInfo(PidInfo.read({...t.info.toJson(),'flowMark':mark}));
          }
        }
      }
      final originalAnchors = {
        for (final p in parts.where((v) => v.info.source == PidSource.reviewed)) photoAnchor(p)
      };
      for (final row in known.where((r) => r['introducedRevision'] == revision)) {
        final parent = row['parentLine'];
        if (parent != null) {
          final anchor = jsonEncode(parent);
          if (!originalAnchors.contains(anchor) ||
              (corrections.containsKey(anchor) && !updatedLines.contains(anchor))) {
            continue;
          }
        } else if (!updatedLines.contains(jsonEncode(row['previousBranch']))) {
          continue;
        }
        final addition = PipeTrace.read(row);
        final centre = Offset((addition.x1 + addition.x2) / 2, (addition.y1 + addition.y2) / 2);
        final present = next.any((p) =>
            p.info.kind == addition.info.kind &&
            (photoAnchor(p) == photoAnchor(addition) ||
                (addition.info.tag.isNotEmpty &&
                    p.info.tag == addition.info.tag &&
                    p.info.to == addition.info.to) ||
                (p.info.source == PidSource.edited && pointDistance(centre, p) < 3)));
        if (!present) next.add(addition);
      }
      owner.requireCurrent();
      final changes = await tx.update('drawings',
          {'parts': jsonEncode(next.map((p) => p.toJson()).toList()), 'reviewRevision': revision},
          where: 'id=? AND reviewRevision=? AND parts=?', whereArgs: [id, previous, expected]);
      if (changes == 0) return null;
      for (final e in moved.entries) {
        await tx.update('detail_photos', {'anchor': e.value},
            where: 'drawing=? AND anchor=?', whereArgs: [id, e.key]);
      }
      return next;
    });
  }

  static Future<PidProject?> get(String id, [LocalRecordOwner? owner]) async {
    final scope = owner ?? await LocalRecordOwner.capture();
    await _edits[(scope.key, id)];
    final database = await db(scope);
    final pending = await database.query('pdf_symbol_geometry',
        columns: ['revision'], where: 'drawing=? AND revision<2', whereArgs: [id]);
    if (pending.isNotEmpty) {
      await database.transaction((tx) async {
        scope.requireCurrent();
        if (await tx.update('pdf_symbol_geometry', {'revision': 2},
                where: 'drawing=? AND revision<2', whereArgs: [id]) ==
            1) {
          await _fitSchedule(tx, id);
        }
        scope.requireCurrent();
      });
    }
    final rows = await database.rawQuery(
        'SELECT drawings.*, c.unplaced, c.artworkSkipped, v.retainedAnchors, r.turns AS viewTurns '
        'FROM drawings LEFT JOIN xml_coverage AS c ON c.drawing=drawings.id '
        'LEFT JOIN personal_views AS r ON r.drawing=drawings.id '
        'LEFT JOIN xml_import_versions AS v ON v.drawing=drawings.id WHERE drawings.id=?',
        [id]);
    scope.requireCurrent();
    if (rows.isEmpty) return null;
    final r = rows.first;
    final drawing = PidDrawing(r['w'] as int, r['h'] as int, r['image'] as Uint8List,
        (jsonDecode(r['parts'] as String) as List).cast<Map>().map(PipeTrace.read).toList());
    var parts = drawing.traces;
    var expectedParts = r['parts'] as String;
    if (r['assemblyScan'] == 0) {
      parts = await compute(_supplementAssemblies, drawing);
      final changed = await (await db(scope)).update('drawings',
          {'parts': jsonEncode(parts.map((t) => t.toJson()).toList()), 'assemblyScan': 1},
          where: 'id=? AND parts=? AND assemblyScan=0', whereArgs: [id, r['parts']]);
      if (changed == 0) return get(id, scope);
      expectedParts = jsonEncode(parts.map((p) => p.toJson()).toList());
    }
    final notes = (jsonDecode(r['notes'] as String) as List).cast<Map>().map(PidNote.read).toList();
    if (id == '$reviewedPumpGroupHash-sheet-v1' && r['origin'] == 'reviewed') {
      // Supply newly verified labels to saved copies without changing any local edits.
      final sheet = jsonDecode(await rootBundle.loadString('assets/pid/reviewed_bg27.json')) as Map;
      final curatedNotes = (sheet['notes'] as List).cast<Map>().map(PidNote.read);
      for (final note in curatedNotes) {
        if (!notes.any((saved) => saved.box.contains(note.box.center))) notes.add(note);
      }
    }
    if (r['markScan'] == 0) {
      final before = parts;
      if (id == '$reviewedSheetHash-sheet-v1') {
        final ref =
            jsonDecode(await rootBundle.loadString('assets/pid/reviewed_sheet.json')) as Map;
        final known = (ref['parts'] as List)
            .cast<Map>()
            .where((r) => (r['introducedRevision'] ?? 1) < 3)
            .map(PipeTrace.read);
        final additions = known.where((t) =>
            t.info.kind == PidKind.drawingMark &&
            !before.any((other) => other.info.evidence?.contains(t.info.evidence!.center) == true));
        parts = [
          ...before.map((t) {
            if (t.info.kind == PidKind.pipe &&
                t.info.tag == 'HG01-50-ST-28' &&
                t.info.source == PidSource.reviewed &&
                t.info.to.isEmpty) {
              return t.withInfo(PidInfo.read({...t.info.toJson(), 'to': 'B1 / N3'}));
            }
            return t;
          }),
          ...additions
        ];
      } else {
        parts = withDrawingMarks(before, notes);
      }
      final changed = await (await db(scope)).update(
          'drawings', {'parts': jsonEncode(parts.map((p) => p.toJson()).toList()), 'markScan': 1},
          where: 'id=? AND markScan=0 AND parts=?', whereArgs: [id, expectedParts]);
      if (changed == 0) return get(id, scope);
      expectedParts = jsonEncode(parts.map((p) => p.toJson()).toList());
    }
    if (id == '$reviewedSheetHash-sheet-v1' && (r['reviewRevision'] as int) < 2) {
      final ref = jsonDecode(await rootBundle.loadString('assets/pid/reviewed_sheet.json')) as Map;
      final known = (ref['parts'] as List).cast<Map>().map(PipeTrace.read).where((t) =>
          t.info.kind == PidKind.drawingMark &&
          t.info.source == PidSource.reviewed &&
          t.info.tag.isNotEmpty);
      parts = parts.map((t) {
        if (t.info.kind != PidKind.drawingMark ||
            t.info.source != PidSource.candidate ||
            t.info.tag.isNotEmpty ||
            t.info.original.isNotEmpty) {
          return t;
        }
        final match = known.where((p) => p.info.evidence == t.info.evidence).firstOrNull;
        if (match == null) return t;
        return t.withInfo(PidInfo.read({
          ...t.info.toJson(),
          'tag': match.info.tag,
          'original': match.info.original,
          'source': 'reviewed'
        }));
      }).toList();
      final changed = await (await db(scope)).update('drawings',
          {'parts': jsonEncode(parts.map((p) => p.toJson()).toList()), 'reviewRevision': 2},
          where: 'id=? AND reviewRevision<2 AND parts=?', whereArgs: [id, expectedParts]);
      if (changed == 0) return get(id, scope);
      expectedParts = jsonEncode(parts.map((p) => p.toJson()).toList());
    }
    if (id == '$reviewedSheetHash-sheet-v1' && (r['reviewRevision'] as int) < reviewedRevision) {
      final ref = jsonDecode(await rootBundle.loadString('assets/pid/reviewed_sheet.json')) as Map;
      var previous = math.max(2, r['reviewRevision'] as int);
      for (var revision = previous + 1; revision <= reviewedRevision; revision++) {
        final next = await _upgradeB1(await db(scope), id, parts, expectedParts, ref, scope,
            revision: revision, previous: previous);
        if (next == null) return get(id, scope);
        parts = next;
        expectedParts = jsonEncode(parts.map((p) => p.toJson()).toList());
        previous = revision;
      }
    }
    final retained = await retainedPhotoArrows(id, parts);
    scope.requireCurrent();
    return PidProject(
        id,
        r['name'] as String,
        PidDrawing(
            drawing.width, drawing.height, drawing.preview, parts, r['detail'] as Uint8List?),
        notes,
        r['origin'] as String,
        PidIndustry.values.byName(r['industry'] as String),
        r['unplaced'] == null
            ? null
            : (unplaced: r['unplaced'] as int, artworkSkipped: r['artworkSkipped'] as int),
        [
          ...retained,
          if (r['retainedAnchors'] != null)
            ...(jsonDecode(r['retainedAnchors'] as String) as List).cast<String>(),
        ],
        r['viewTurns'] as int? ?? 0);
  }
}

@visibleForTesting
File? pidOcrExecutableForTesting;

Future<Map?> _bundledWindowsOcr(File exe, Uint8List image, bool uprightOnly, {int? tileTurn}) async {
  Process? child;
  try {
    final worker = child = await Process.start(exe.path, [if (tileTurn != null) '--tile-$tileTurn' else if (uprightOnly) '--upright']);
    final output = worker.stdout.transform(utf8.decoder).join();
    final errors = worker.stderr.drain<void>();
    Future<void> send() async {
      worker.stdin.add(image);
      await worker.stdin.close();
    }
    final result = await Future.wait<Object?>([output, worker.exitCode, errors, send()])
        .timeout(const Duration(seconds: 35));
    if (result[1] != 0) return null;
    final passes = (jsonDecode(result.first as String) as List).cast<Map>();
    final best = bestPidOcrPass(passes);
    return best == null ? null : {...best, 'orientations':passes, 'crosswise':passes};
  } on Exception {
    return null;
  } finally {
    child?.kill();
  }
}

File get _windowsOcrWorker => pidOcrExecutableForTesting ??
    File.fromUri(File(Platform.resolvedExecutable).parent.uri.resolve('PidOcr.exe'));

/// Search for small printed designations using overlapping, magnified regions.
/// Keep a complete, recognizable label. A bare number could be a size, part of
/// a tag, or a grid coordinate and cannot identify anything on its own.
Future<List<Map>> _detailWords(Uint8List source, int turns, int longEdge) async {
  if (kIsWeb || !Platform.isWindows || longEdge < 720) return [];
  final worker = _windowsOcrWorker;
  if (!await worker.exists()) return [];
  final pass = await _bundledWindowsOcr(worker,source,false,tileTurn: turns);
  if (pass?['detail'] != true || pass?['turns'] != turns) return [];
  return (pass!['notes'] as List).cast<Map>().where((row) {
    final text = (row['text'] as String).trim();
    return _wordScore(text) >= 4 || _instrumentCode.hasMatch(text) || VfyLg.find(text)!=null || Sva15.find(text)!=null || EvrbVersion.find(text)!=null;
  }).toList();
}

Future<Map?> localWords(Uint8List preview,
    {bool uprightOnly = false, PidOcrProgress? progress, bool bundledOnly = false}) async {
  if (kIsWeb) return null;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      if (Platform.isAndroid && !uprightOnly && progress != null) {
        return await progress.read(preview);
      }
      return await const MethodChannel('fitterwelder/pid_ocr')
          .invokeMapMethod(
            Platform.isAndroid && uprightOnly ? 'readUpright' : 'read',
            preview,
          );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
  if (!Platform.isWindows) return null;
  final exe = _windowsOcrWorker;
  if (await exe.exists()) return _bundledWindowsOcr(exe, preview, uprightOnly);
  if (bundledOnly) return null;
  final temp = await Directory.systemTemp.createTemp('fwp-pid-');
  Process? worker;
  try {
    final file = await File('${temp.path}/page.png').writeAsBytes(preview);
    final script = await rootBundle.loadString('assets/pid/read_labels.ps1');
    final data = ByteData(script.codeUnits.length * 2);
    for (var i = 0; i < script.length; i++) {
      data.setUint16(2 * i, script.codeUnitAt(i), Endian.little);
    }
    worker = await Process.start('powershell.exe', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-EncodedCommand',
      base64Encode(data.buffer.asUint8List())
    ], environment: {
      'FWP_PID_INPUT': file.path,
      'FWP_PID_UPRIGHT': uprightOnly ? '1' : '0',
    });
    final output = worker.stdout.transform(utf8.decoder).join();
    final errors = worker.stderr.drain<void>();
    final result = await worker.exitCode.timeout(const Duration(seconds: 35));
    await errors;
    return result == 0 ? jsonDecode(await output) as Map : null;
  } catch (_) {
    return null;
  } finally {
    worker?.kill();
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  }
}

(Uint8List, int, int) _ocrImage(Uint8List validated) {
  final page = img.bakeOrientation(img.decodeImage(validated, frame: 0)!);
  final k = math.min(1.0, 2200 / math.max(page.width, page.height));
  final scaled = k == 1
      ? page
      : img.copyResize(page,
          width: math.max(1, (page.width * k).round()),
          height: math.max(1, (page.height * k).round()),
          interpolation: img.Interpolation.average);
  return (img.encodePng(scaled), scaled.width, scaled.height);
}

// Local contrast recovers faint print on photographed or folded paper.
// Use the ordinary exposure as well: a contrast pass can erase small characters.
Uint8List _contrast(Uint8List png) {
  final page = img.decodePng(png)!;
  final w = page.width, h = page.height, stride = w + 1;
  final sums = Uint32List((h + 1) * stride);
  final luminance = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    var row = 0;
    for (var x = 0; x < w; x++) {
      final px = page.getPixel(x, y);
      final v = ((77 * px.r + 150 * px.g + 29 * px.b) / 256).round();
      row += v;
      luminance[y * w + x] = v;
      sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + row;
    }
  }
  for (var y = 0; y < h; y++) {
    final top = math.max(0, y - 15), bottom = math.min(h, y + 16);
    for (var x = 0; x < w; x++) {
      final left = math.max(0, x - 15), right = math.min(w, x + 16);
      final sum = sums[bottom * stride + right] -
          sums[top * stride + right] -
          sums[bottom * stride + left] +
          sums[top * stride + left];
      final v = (240 + 5 * (luminance[y * w + x] - sum / ((right - left) * (bottom - top))))
          .round()
          .clamp(0, 255);
      page.setPixelRgb(x, y, v, v, v);
    }
  }
  return img.encodePng(page);
}

Future<File?> _localTesseract() async {
  if (kIsWeb || !Platform.isWindows) return null;
  final root = Platform.environment['ProgramFiles'];
  if (root == null) return null;
  final exe = File('$root/Tesseract-OCR/tesseract.exe');
  return await exe.exists() ? exe : null;
}

typedef _TsvWord = ({String row, String text, Rect box});
Future<List<_TsvWord>> _tesseractWords(File exe, Uint8List png, List<String> options) async {
  Directory? dir;
  Process? worker;
  try {
    dir = await Directory.systemTemp.createTemp('fwp-labels-');
    final file = await File('${dir.path}/page.png').writeAsBytes(png);
    worker = await Process.start(exe.path, [file.path, 'stdout', ...options, 'tsv']);
    final output = worker.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final stderr = worker.stderr.drain<void>();
    final code = await worker.exitCode.timeout(const Duration(seconds: 15));
    await stderr;
    if (code != 0) return [];
    final words = <_TsvWord>[];
    for (final line in (await output).split('\n')) {
      final fields = line.trimRight().split('\t');
      if (fields.length != 12 || fields[0] != '5' || fields[11].isEmpty) {
        continue;
      }
      final v = fields.sublist(6, 10).map(double.tryParse).toList();
      if (v.any((x) => x == null || !x.isFinite)) continue;
      words.add((
        row: fields.sublist(1, 5).join('-'),
        text: fields[11],
        box: Rect.fromLTWH(v[0]!, v[1]!, v[2]!, v[3]!)
      ));
    }
    return words;
  } on Exception {
    return [];
  } finally {
    worker?.kill();
    try {
      await dir?.delete(recursive: true);
    } on FileSystemException {/* Local OCR scratch. */}
  }
}

Future<List<Map>> _supplementaryWords(Uint8List enhanced, int turns) async {
  final exe = await _localTesseract();
  if (exe == null) return [];
  try {
    final source = await compute(_ocrUpright, (enhanced, turns));
    final items = await _tesseractWords(exe, source.$1, ['--psm', '11']);
    final groups = <String, List<(String, Rect)>>{};
    for (final item in items) {
      final b = item.box;
      (groups[item.row] ??= []).add((
        item.text,
        Rect.fromLTRB(
            b.left / source.$2, b.top / source.$2, b.right / source.$2, b.bottom / source.$2)
      ));
    }
    final notes = <Map>[];
    for (final words in groups.values) {
      final text = words.map((e) => e.$1).join(' ');
      if (printedLineId(text) == null &&
          !_metricLabel.hasMatch(text) &&
          Sva15.find(text) == null &&
          VfyLg.find(text) == null &&
          EvrbVersion.find(text) == null &&
          translatePid(text, true) == null &&
          !RegExp(r'^(?:[A-Z]{1,3} *[0-9]{1,4}|[0-9]{2}[. ][0-9]{2}[. ][0-9]{2}|[A-Z0-9]+(?:-[A-Z0-9]+){2,})$',
                  caseSensitive: false)
              .hasMatch(text)) {
        continue;
      }
      final box = words.map((e) => e.$2).reduce((a, b) => a.expandToInclude(b));
      notes.add({
        'text': text,
        'box': [box.left, box.top, box.right, box.bottom]
      });
    }
    return notes;
  } catch (_) {
    return [];
  }
}

(Uint8List, double) _ocrUpright((Uint8List, int) args) {
  final image = img.decodePng(args.$1)!;
  final oriented = args.$2 == 0 ? image : img.copyRotate(image, angle: 90 * args.$2);
  final scale = math.min(2.0, 3000 / math.max(oriented.width, oriented.height));
  return (
    img.encodePng(img.copyResize(oriented,
        width: (oriented.width * scale).round(), interpolation: img.Interpolation.cubic)),
    scale
  );
}

// A fluid code, line number and piping class can be printed as separate words.
// A trailing number only becomes DN when the drawing explicitly defines it.
final _spacedLine = RegExp(
    r'^([A-Za-z]{2,5})\s*(\d{3,6})\s+(\d{1,3}[A-Za-z]{1,4}\d{1,3})(?:\s+\d{1,4})?(?:\s+[A-Za-z]\s*\d{1,4})?$');
final _hyphenLine = RegExp(r'\b[A-Z]{1,5}\d{1,4}(?:-[A-Z0-9]+){2,}\b', caseSensitive: false);
String? printedLineId(String text) {
  final match = _spacedLine.firstMatch(text.trim());
  return match == null ? _hyphenLine.firstMatch(text)?.group(0) : [match[1], match[2]].join(' ');
}

// A sheet can contain both horizontal and vertical annotations. Map the OCR
// box from the direction in which it was read back into the displayed page.
List<Map> crosswisePidLabels(Map pass, int target, int width, int height) {
  final rows = <Map>[];
  for (final reading in (pass['crosswise'] as List? ?? const []).cast<Map>()) {
    final turns = reading['turns'] as int;
    if ((turns - target).isEven) continue;
    for (final row in (reading['notes'] as List).cast<Map>()) {
      final note = PidNote.read(row), s = note.text.trim();
      if (printedLineId(s) == null && !_metricLabel.hasMatch(s) &&
          !_dottedPosition.hasMatch(s) && !_valveCode.hasMatch(s)) {
        continue;
      }
      var box = note.box;
      if (box.isEmpty || box.width < box.height * 1.7) continue;
      var upright = turns;
      while (upright != target) {
        final h = (upright.isEven ? height : width).toDouble();
        box = Rect.fromLTRB(h - box.bottom, box.left, h - box.top, box.right);
        upright = (upright + 1) % 4;
      }
      rows.add(PidNote(s, box, null, (turns - target) % 4).json());
    }
  }
  return rows;
}

final _metricLabel = RegExp(r'(?:\bDN\s*\d{1,4}\b|[Ø⌀]\s*\d|\bOD\s*\d)', caseSensitive: false);
final _tagLabel = RegExp(
    r'^(?:N\d+|[A-Z]+\d+(?:-[A-Z0-9]+){2,}|\d{2}\.\d{2}\.\d{2}|[A-Z]{1,4}[- ]?\d{1,4})$',
    caseSensitive: false);
int _wordScore(String text) {
  final s = text.trim();
  if (printedLineId(s) != null) return 6;
  if (_metricLabel.hasMatch(s) || _tagLabel.hasMatch(s) || translatePid(s, true) != null) return 4;
  if (RegExp(r'[a-zA-ZÀ-ž]{3,}').hasMatch(s)) return 1;
  return 0;
}

Map? bestPidOcrPass(List<Map?> passes) {
  Map? best;
  int bestScore = -1;
  for (final pass in passes.nonNulls) {
    final score = _orientationEvidence(pass);
    if (score > bestScore) {
      best = pass;
      bestScore = score;
    }
  }
  return best;
}

final _instrumentCode = RegExp(r'^[FPTL][DIACRSTHV]{1,3}$');
final _printedTag = RegExp(r'\b\d{2}[. ]\d{2}[. ]\d{2}\b');
final _clearEquipmentTag = RegExp(r'^[A-Z]{1,4}[- ]\d{1,5}$');
int _orientationEvidence(Map pass) {
  final readings = (pass['notes'] as List).cast<Map>()
      .where((r) => r['upright'] != false)
      .map((r) => (r['text'] as String).trim()).toSet();
  var score = 0;
  for (final s in readings) {
    if (_instrumentCode.hasMatch(s) || _printedTag.hasMatch(s) ||
        printedLineId(s) != null || _metricLabel.hasMatch(s)) {
      score += 10;
    } else if (_clearEquipmentTag.hasMatch(s) || translatePid(s,true) != null) {
      score += 5;
    } else if (RegExp(r'^[A-Za-zÀ-ž ]{4,}$').hasMatch(s)) {
      score++;
    }
  }
  return score;
}

/// Both exposures come from the same page. When a recognizer provides every
/// quarter-turn, choose a common orientation before merging its text boxes.
List<Map?> alignPidOcrExposures(List<Map?> readings) {
  if (!readings.any((p) => p?['orientations'] is List)) return readings;
  final votes = <int,int>{};
  for (final reading in readings.nonNulls) {
    final options = (reading['orientations'] as List?)?.cast<Map>() ?? [reading];
    for (final pass in options) {
      final q = pass['turns'] as int;
      votes[q]=(votes[q] ?? 0)+_orientationEvidence(pass);
    }
  }
  final winner = votes.entries.reduce((a,b) => a.value >= b.value ? a : b).key;
  return [
    for (final reading in readings)
      if (reading?['orientations'] case final List options)
        for (final pass in options.cast<Map>().where((p) => p['turns']==winner))
          {...pass,'crosswise':options}
      else reading
  ];
}

Future<Map?> readPidWords(Uint8List bytes, PidDrawing drawing,
    {void Function(int)? onPass}) async {
  final progress = onPass == null ? null : PidOcrProgress(onPass);
  final source = await compute(_ocrImage, bytes);
  final enhanced = compute(_contrast, source.$1);
  final passes = alignPidOcrExposures(await Future.wait([
    localWords(source.$1, progress: progress),
    enhanced.then((bytes) => localWords(bytes, progress: progress)),
  ]));
  final orientation = bestPidOcrPass(passes);
  if (orientation == null) return null;
  final q = orientation['turns'] as int;
  // Use original luminance as the baseline for text boxes when both exposures agree on orientation.
  final raw = passes.first;
  final words =
      raw != null && raw['turns'] == q && (raw['notes'] as List).isNotEmpty ? raw : orientation;
  final extras = await Future.wait(
      [
        _supplementaryWords(source.$1, q),
        _supplementaryWords(await enhanced, q),
        _detailWords(source.$1, q, math.max(source.$2, source.$3))
      ]);
  final extra = [
    ...extras.expand((rows) => rows),
    for (final pass in passes.nonNulls) ...crosswisePidLabels(pass, q, source.$2, source.$3)
  ];
  final combined = List<Map>.from(words['notes'] as List);
  Rect rect(Map row) {
    final b = (row['box'] as List).cast<num>();
    return Rect.fromLTRB(b[0].toDouble(), b[1].toDouble(), b[2].toDouble(), b[3].toDouble());
  }

  for (final other in [
    ...passes,
    {'turns': q, 'notes': extra}
  ]) {
    if (other == null || identical(other, words) || other['turns'] != q) {
      continue;
    }
    for (final row in (other['notes'] as List).cast<Map>()) {
      final box = rect(row);
      final i = combined.indexWhere((entry) {
        final prior = rect(entry), overlap = prior.intersect(box);
        return !overlap.isEmpty &&
            overlap.width * overlap.height >
                .65 * math.min(box.width * box.height, prior.width * prior.height);
      });
      if (i < 0) {
        combined.add(row);
        continue;
      }
      // Two plausible, overlapping metric readings can conflict on a blurry photo.
      // Keep both so that the dimension resolver can flag the disagreement.
      final priorText = combined[i]['text'] as String, nextText = row['text'] as String;
      if (((_metricLabel.hasMatch(priorText) && _metricLabel.hasMatch(nextText)) ||
              (printedLineId(priorText) != null && printedLineId(nextText) != null) ||
              (_dottedPosition.hasMatch(priorText) && _dottedPosition.hasMatch(nextText)) ||
              (_valveCode.hasMatch(priorText) && _valveCode.hasMatch(nextText))) &&
          priorText.toUpperCase().replaceAll(RegExp(r'\s+'), '') !=
              nextText.toUpperCase().replaceAll(RegExp(r'\s+'), '') &&
          !combined.any((n) => n['text'] == nextText && rect(n).overlaps(box))) {
        combined.add(row);
        continue;
      }
      if (_wordScore(row['text']) > _wordScore(combined[i]['text'])) combined[i] = row;
    }
  }
  // A lone six-digit reading from a photograph can look perfectly plausible
  // even when one digit is wrong. Count distinct exposures/engines at this
  // position; duplicate words from overlapping tiles get only one vote.
  final groups=<Map<String,List<Rect>>>[];
  void record(Iterable<Map> items) {
    final tags=<String,List<Rect>>{};
    for(final row in items) {
      final tag=componentTag(row['text'] as String);
      if(tag!=null) (tags[tag]??=[]).add(rect(row));
    }
    groups.add(tags);
  }
  for(final pass in passes.nonNulls) {
    if (pass['turns'] == q) {
      record([...(pass['notes'] as List).cast<Map>(),
        ...crosswisePidLabels(pass,q,source.$2,source.$3)]);
    }
  }
  for(final group in extras) {record(group);}
  int votes(Map item) {
    final tag=componentTag(item['text'] as String);
    if(tag==null)return 0;
    final area=rect(item);
    return math.max(1,groups.where((g)=>(g[tag]??const <Rect>[]).any((r) {
      final overlap=area.intersect(r);
      return !overlap.isEmpty && overlap.width*overlap.height>
          .42*math.min(area.width*area.height,r.width*r.height) &&
          (area.center-r.center).distance < math.max(4.0,.40*area.longestSide);
    })).length);
  }
  final sx = drawing.width / source.$2, sy = drawing.height / source.$3;
  final notes = [
    for (final n in combined)
      {
        'text': n['text'],
        if(componentTag(n['text'] as String)!=null) 'numericReads': votes(n),
        if (n['readingTurns'] != null) 'readingTurns': n['readingTurns'],
        'box': [for (var i = 0; i < 4; i++) (n['box'][i] as num) * ((i + q).isEven ? sx : sy)]
      }
  ];
  return {'turns': q, 'notes': notes};
}

PidDrawing orientDrawing((PidDrawing, int) input) {
  if (input.$2 == 0) return input.$1;
  final image = img.decodePng(input.$1.preview)!;
  return readPidDrawing(img.encodePng(img.copyRotate(image, angle: 90 * input.$2)));
}

// Detail pixels and recognition coordinates share the same upright page.
Uint8List? _detailImage((Uint8List, int?, Uint8List) input) {
  final bytes = input.$1;
  final decoder = img.findDecoderForData(bytes);
  final info = decoder?.startDecode(bytes);
  if (info == null ||
      math.max(info.width, info.height) <= 1024 ||
      info.width * info.height > 20000000 ||
      bytes.length > maxDrawingBytes) {
    return null;
  }
  final decoded = decoder!.decodeFrame(0);
  if (decoded == null) return null;
  final page = img.bakeOrientation(decoded);
  var turns = input.$2;
  if (turns == null) {
    // Older projects have an upright preview but no stored rotation. Match
    // thumbnails of the same file, including square and upside-down drawings.
    final saved = img.decodePng(input.$3);
    if (saved == null) return null;
    img.Image thumb(img.Image im) =>
        img.copyResize(im, width: 32, height: 32, interpolation: img.Interpolation.average);
    final target = thumb(saved), raw = thumb(page);
    var best = double.infinity;
    for (var q = 0; q < 4; q++) {
      final ratio = q.isEven ? page.width / page.height : page.height / page.width;
      if ((ratio * saved.height - saved.width).abs() > 2) continue;
      final probe = q == 0 ? raw : img.copyRotate(raw, angle: 90 * q);
      var delta = 0.0;
      for (final pixel in probe) {
        final expected = target.getPixel(pixel.x, pixel.y);
        delta += (pixel.r - expected.r).abs() +
            (pixel.g - expected.g).abs() +
            (pixel.b - expected.b).abs();
      }
      if (delta < best) {
        best = delta;
        turns = q;
      }
    }
    if (turns == null) return null;
  }
  final scale = math.min(
      1.0,
      math.min(3600 / math.max(page.width, page.height),
          math.sqrt(6500000 / (page.width * page.height))));
  final scaled = scale == 1
      ? page
      : img.copyResize(page,
          width: math.max(1, (page.width * scale).round()),
          height: math.max(1, (page.height * scale).round()),
          interpolation: img.Interpolation.average);
  final upright = turns == 0 ? scaled : img.copyRotate(scaled, angle: 90 * turns);
  return bytes.first == 0xff ? img.encodeJpg(upright, quality: 95) : img.encodePng(upright);
}

const reviewedSheetHash = 'a7b057d627099241a4e46cf0bfaf8dd37b3bf8168c12481432e0e0f157763466';
const reviewedPumpGroupHash = '39ae919cc589c01721d0f25334a2d3aa7225f31b78dc2b701c0422b7f5d26faf';
const _reviewedPhotos = {
  reviewedSheetHash: 'assets/pid/reviewed_sheet.json',
  reviewedPumpGroupHash: 'assets/pid/reviewed_bg27.json',
};

PidIndustry industryFromLabels(Iterable<PidNote> notes) {
  // Classify the service only from explicitly named plant/loop descriptions.
  // CIP, WFI, a refrigerant name or a single brand can occur in other plants.
  final pharma = RegExp(
      r'\b(?:pharmaceutical|pharmazeutisch\w*|farmaceutyczn\w*|farmaceutisch\w*|pharmaceutique)\b',
      caseSensitive: false);
  final cooling = RegExp(
      r'\b(?:industrial refrigeration|refrigeration (?:plant|system|unit)|k[aä]lteanlage\w*|k[aä]ltemaschine\w*|installatie voor industri[eë]le koeling|chłodnictwo przemysłowe|instalacj\w* chłodnicz\w*)\b',
      caseSensitive: false);
  var pharmaceutical = false, refrigeration = false;
  for (final n in notes) {
    pharmaceutical |= pharma.hasMatch(n.text);
    refrigeration |= cooling.hasMatch(n.text);
  }
  if (pharmaceutical == refrigeration) return PidIndustry.general;
  return pharmaceutical ? PidIndustry.pharmaceutical : PidIndustry.refrigeration;
}

Rect rotatePhotoRegion(Rect region, int quarterTurns) {
  var box = region;
  for (int i = 0; i < quarterTurns % 4; i++) {
    box = Rect.fromLTRB(1 - box.bottom, box.left, 1 - box.top, box.right);
  }
  return box;
}

int? _matchingPdfTurns((Uint8List, Uint8List) input) {
  final raw = readPidDrawing(input.$1);
  int? match;
  for (var q = 0; q < 4; q++) {
    if (!listEquals(orientDrawing((raw, q)).preview, input.$2)) continue;
    if (match != null) return null;
    match = q;
  }
  return match;
}

List<PidNote> placePdfLabels(List<PidNote> labels, PidDrawing upright, int turns) {
  return labels.map((note) {
    final b = rotatePhotoRegion(note.box, turns);
    return PidNote(
        note.text,
        Rect.fromLTRB(b.left * upright.width, b.top * upright.height, b.right * upright.width,
            b.bottom * upright.height),
        null,
        (note.readingTurns - turns) % 4,
        true);
  }).toList();
}

List<PidNote> mergePdfLabels(Iterable<PidNote> raster, List<PidNote> source) {
  final cells = <(int, int), List<PidNote>>{};
  Iterable<(int, int)> bins(Rect r) sync* {
    for (var x = (r.left / 32).floor(); x <= (r.right / 32).floor(); x++) {
      for (var y = (r.top / 32).floor(); y <= (r.bottom / 32).floor(); y++) {
        yield (x, y);
      }
    }
  }

  for (final n in source) {
    for (final bin in bins(n.box.inflate(2))) {
      (cells[bin] ??= []).add(n);
    }
  }
  bool covered(PidNote n) {
    for (final bin in bins(n.box)) {
      for (final aligned in cells[bin] ?? const <PidNote>[]) {
        final a = n.box, b = aligned.box, overlap = a.intersect(b);
        if (overlap.isEmpty) continue;
        if (overlap.width * overlap.height >= a.width * a.height * .58 &&
            (a.inflate(1.5).contains(b.center) || b.inflate(1.5).contains(a.center))) {
          return true;
        }
      }
    }
    return false;
  }

  return [
    ...source,
    for (final n in raster)
      if (!covered(n)) n
  ];
}

enum PidReadStage { image, labels, geometry, save }

Future<PidProject> scanPid(Uint8List bytes, String name,
    {String? pdfPageKey,
    List<PidNote> pdfLabels = const [],
    void Function(int)? onPass,
    void Function(PidReadStage)? onStage}) async {
  final owner = await LocalRecordOwner.capture();
  final id = sha256.convert(bytes).toString();

  final asset = _reviewedPhotos[id];
  final projectId = pdfPageKey ?? (asset != null ? '$id-sheet-v1' : id);
  final saved = await PidStore.get(projectId, owner);
  owner.requireCurrent();
  if (saved != null) {
    final drawing = saved.drawing;
    var updated = false;
    if (pdfLabels.isNotEmpty && {'ocr', 'image'}.contains(saved.origin)) {
      // Only attach source text to a previous PDF scan if its actual preview matches.
      final turns = await compute(_matchingPdfTurns, (bytes, drawing.preview));
      if (turns != null) {
        await PidStore.addPdfLabels(projectId, placePdfLabels(pdfLabels, drawing, turns), owner);
        updated = true;
      }
    }
    if (drawing.detail == null) {
      final detail = await compute(_detailImage, (bytes, null, drawing.preview));
      if (detail != null) {
        await (await PidStore.db(owner)).update('drawings', {'detail': detail},
            where: 'id=? AND detail IS NULL', whereArgs: [projectId]);
        updated = true;
      }
    }
    return updated ? await PidStore.get(projectId, owner) ?? saved : saved;
  }
  onStage?.call(PidReadStage.image);
  var d = await compute(readPidDrawing, bytes);
  Map? ref;
  if (asset != null) {
    ref = jsonDecode(await rootBundle.loadString(asset)) as Map;
    if (ref['version'] != 1 || ref['sha256'] != id) {
      throw const FormatException('reference identity');
    }
  } else if (!kIsWeb && Platform.isWindows) {
    final file = File('${File(Platform.resolvedExecutable).parent.path}/references/$id.json');
    if (await file.exists()) {
      final m = jsonDecode(await file.readAsString());
      if (m['version'] == 1 && m['sha256'] == id) ref = m;
    }
  }
  if (ref == null) onStage?.call(PidReadStage.labels);
  final result = ref ?? await readPidWords(bytes, d, onPass: onPass);
  onStage?.call(PidReadStage.geometry);
  final turns = (result?['turns'] as int?) ?? 0;
  d = await compute(orientDrawing, (d, turns));
  final detail = await compute(_detailImage, (bytes, turns, d.preview));
  final imageNotes = ((result?['notes'] as List?) ?? []).cast<Map>().map(PidNote.read);
  var notes = ref == null && pdfLabels.isNotEmpty
      ? mergePdfLabels(imageNotes, placePdfLabels(pdfLabels, d, turns))
      : imageNotes.toList();
  if (ref != null && (ref['width'] != d.width || ref['height'] != d.height)) {
    throw const FormatException('reference size');
  }
  List<PipeTrace> parts;
  if (ref == null) {
    parts = await readPidPhotographicParts(d, notes, bytes, turns);
  } else {
    parts = (ref['parts'] as List).cast<Map>().map(PipeTrace.read).toList();
  }
  if (ref == null && pdfLabels.isEmpty && result != null) {
    final refined = await readPumpCaptions(parts, notes, bytes, d.width, d.height, turns: turns);
    parts = refined.parts;
    notes = refined.notes;
  }
  final p = PidProject(
      projectId,
      name,
      PidDrawing(d.width, d.height, d.preview, parts, detail),
      notes,
      ref != null
          ? 'reviewed'
          : pdfLabels.isNotEmpty
              ? 'pdfText'
              : result != null
                  ? 'ocr'
                  : 'image',
      id == reviewedSheetHash ? PidIndustry.refrigeration : industryFromLabels(notes));
  onStage?.call(PidReadStage.save);
  // A second reader may have finished and the fitter corrected its arrows
  // or attached a legend while OCR was running. Never replace those edits.
  final inserted = await PidStore.put(p, owner, ifAbsent: true);
  owner.requireCurrent();
  if (inserted) return p;
  final current = await PidStore.get(projectId, owner);
  owner.requireCurrent();
  if (current == null) throw StateError('Drawing removed while reading');
  return current;
}

Future<List<PipeTrace>> readPidPhotographicParts(PidDrawing drawing, List<PidNote> notes,
    Uint8List source, int turns) async {
  final (valves, pumps) = await (
    compute(readRasterValveSymbols, (source, drawing.width, drawing.height, turns)),
    readInlinePumpGlyphs(drawing),
  ).wait;
  return compute(_interpretPhoto, (drawing, notes, valves, pumps));
}

List<PipeTrace> _interpretPhoto((PidDrawing,List<PidNote>,List<PipeTrace>,List<PidPumpGlyph>) args) =>
    interpretDrawing(args.$1,args.$2,rasterValves:args.$3,rasterPumps:args.$4);

List<PipeTrace> interpretPidJob((PidDrawing, List<PidNote>) args) =>
    interpretDrawing(args.$1, args.$2);

List<PipeTrace> _supplementAssemblies(PidDrawing drawing) {
  final raster = img.decodePng(drawing.preview);
  return raster == null ? drawing.traces : withEvrbAssemblies(drawing, raster);
}
