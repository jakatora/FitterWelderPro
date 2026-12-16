import 'package:flutter/foundation.dart' show listEquals;
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../domain/quotes/iso_issue.dart';
import '../models/project.dart';
import '../models/scan_sheet.dart';
import 'iso_scan_dao.dart';
import 'local_record_owner.dart';

class ScanProjectsChanged implements Exception {
  const ScanProjectsChanged();
}

typedef RunSize = ({double cut, double od, double wall});

/// Compare quantities, never infer which physical piece has changed.
class RunComparison {
  final Map<RunSize, int> previousOnly = {};
  final Map<RunSize, int> incomingOnly = {};
  final Map<RunSize, int> common = {};
  int matching = 0;

  RunComparison(Iterable<RunSize> previous, Iterable<RunSize> incoming) {
    for (final measure in previous) {
      previousOnly[measure] = (previousOnly[measure] ?? 0) + 1;
    }
    for (final measure in incoming) {
      final left = previousOnly[measure] ?? 0;
      if (left == 0) {
        incomingOnly[measure] = (incomingOnly[measure] ?? 0) + 1;
      } else {
        matching++;
        common[measure] = (common[measure] ?? 0) + 1;
        if (left == 1) {
          previousOnly.remove(measure);
        } else {
          previousOnly[measure] = left - 1;
        }
      }
    }
  }
}

typedef PriorCut = ({
  String id,
  String name,
  String drawing,
  String revision,
  String line,
  String client,
  String spec,
  String? sourceSheet,
  String? printedSheet,
  bool sheetEdited,
  List<RunSize> runs,
  bool sameScan,
  int updated,
});

/// Snapshot of the projects shown before saving a scan as a separate list.
/// Similar identifiers warrant a review only. Never copy a heat, tick or
/// journal entry by the order of the runs or the name of the project.
class ScanCutHistory {
  const ScanCutHistory._(this._owner, this._sheet, this._number, this.projects);
  final String _owner;
  final String? _sheet;
  final String? _number;
  final List<PriorCut> projects;

  static Future<ScanCutHistory> read(DatabaseExecutor db,
      LocalRecordOwner owner, String? scanRef, String? isoNo) async {
    owner.requireCurrent();
    final sheet = ScanNumberDraft.sheetFor(scanRef);
    final number = IsoIssue.from(isoNo, null)?.key;
    final matches = <PriorCut>[];
    if (sheet != null || number != null) {
      final rows = await db.rawQuery('''
        SELECT p.id, p.name, p.iso_no, p.iso_rev, p.line_no, p.client, p.spec, p.scan_ref, p.scan_sheet, p.updated_at
        FROM projects p
        WHERE p.owner_scope = ? AND (p.iso_no IS NOT NULL OR p.scan_ref IS NOT NULL)
        ORDER BY p.updated_at DESC, p.id
      ''', [owner.key]);
      owner.requireCurrent();
      for (final row in rows) {
        final drawing = ProjectIdentity.fromRow(row);
        final ref = row['scan_ref'] as String?;
        final source = ScanNumberDraft.sheetFor(ref);
        final sameScan = sheet != null && sheet == source;
        if (!sameScan &&
            (number == null ||
                number != IsoIssue.from(drawing.isoNo, null)?.key)) {
          continue;
        }
        final snapshot = savedScanSheet(row);
        var printedSheet = snapshot?.label;
        // Pre-v44 backups can still have the referenced scan but no snapshot.
        if (snapshot == null && ref != null && source != null) {
          final reading = await IsoScanDao.forProjectIn(
              db, owner, row['id'] as String, ref);
          printedSheet = printedScanSheet(reading?.envelope);
        }
        final sizes = await db.query('segments',
            columns: ['diameter_mm', 'wall_thickness_mm', 'cut_mm'],
            where: 'project_id = ?',
            whereArgs: [row['id']],
            orderBy: 'seq_no, id');
        owner.requireCurrent();
        matches.add((
          id: row['id'] as String,
          name: (row['name'] as String?)?.trim() ?? '',
          drawing: drawing.isoNo ?? '',
          revision: drawing.isoRev ?? '',
          line: drawing.lineNo ?? '',
          client: drawing.client ?? '',
          spec: drawing.spec ?? '',
          sourceSheet: source,
          printedSheet: printedSheet,
          sheetEdited: snapshot?.edited ?? false,
          runs: List<RunSize>.unmodifiable([
            for (final s in sizes)
              (
                od: (s['diameter_mm'] as num).toDouble(),
                wall: (s['wall_thickness_mm'] as num).toDouble(),
                cut: (s['cut_mm'] as num).toDouble()
              ),
          ]),
          sameScan: sameScan,
          updated: row['updated_at'] as int,
        ));
      }
    }
    return ScanCutHistory._(
        owner.key, sheet, number, List.unmodifiable(matches));
  }

  /// Only the selected row must still match to open it. Saving a new
  /// project, by contrast, must recheck the complete comparison.
  bool stillContains(PriorCut selected) =>
      projects.any((p) => _same(p, selected));

  static bool _same(PriorCut a, PriorCut b) =>
      a.id == b.id &&
      a.updated == b.updated &&
      a.name == b.name &&
      a.drawing == b.drawing &&
      a.revision == b.revision &&
      a.line == b.line &&
      a.client == b.client &&
      a.spec == b.spec &&
      a.sourceSheet == b.sourceSheet &&
      a.printedSheet == b.printedSheet &&
      a.sheetEdited == b.sheetEdited &&
      a.sameScan == b.sameScan &&
      listEquals(a.runs, b.runs);

  /// Even an initially empty comparison can become stale before INSERT.
  Future<void> check(
      DatabaseExecutor txn, LocalRecordOwner owner, Project project) async {
    final fresh = await read(txn, owner, project.scanRef, project.isoNo);
    if (_owner != fresh._owner ||
        _sheet != fresh._sheet ||
        _number != fresh._number ||
        projects.length != fresh.projects.length) {
      throw const ScanProjectsChanged();
    }
    for (var i = 0; i < projects.length; i++) {
      if (!_same(projects[i], fresh.projects[i])) {
        throw const ScanProjectsChanged();
      }
    }
  }
}
