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
              if (s['diameter_mm'] is num &&
                  (s['diameter_mm'] as num).isFinite &&
                  s['wall_thickness_mm'] is num &&
                  (s['wall_thickness_mm'] as num).isFinite &&
                  s['cut_mm'] is num &&
                  (s['cut_mm'] as num).isFinite)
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

  /// Sheet numbers can have leading zeroes, optional totals or a letter
  /// prefix. Do not treat different formatting or totals as another page.
  static (String, int)? _page(String? label) {
    final match = RegExp(
            r'^(?:([A-Z]{1,4})-?)?(\d{1,8})(?:\s*(?:/|OF|Z|VON)\s*(\d{1,8}))?$')
        .firstMatch(label?.trim().toUpperCase() ?? '');
    if (match == null) return null;
    final n = int.parse(match[2]!);
    if (n == 0 || (match[3] != null && n > int.parse(match[3]!))) return null;
    return (match[1] ?? '', n);
  }

  /// Every existing occurrence must resolve to a different known sheet.
  /// A manual journal row or a second save of the same scan is ambiguous.
  List<String> distinctSources(String incoming, Set<String?>? links) {
    final page = _page(incoming);
    if (page == null ||
        _sheet == null ||
        _number == null ||
        links == null ||
        links.isEmpty ||
        links.contains(null)) {
      return const [];
    }
    final labels = <String>[];
    for (final p in projects.where((p) => links.contains(p.id))) {
      final prior = _page(p.printedSheet);
      if (p.sameScan ||
          p.sourceSheet == null ||
          prior == null ||
          prior.$1 != page.$1 ||
          prior.$2 == page.$2) {
        return const [];
      }
      labels.add(p.printedSheet!);
    }
    return labels.length == links.length ? labels : const [];
  }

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
