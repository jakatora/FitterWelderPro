import '../database/cut_mark_dao.dart';
import '../database/db.dart';
import '../database/local_record_owner.dart';
import '../domain/weld_journal/weld_entry.dart';
import '../domain/weld_journal/weld_ndt.dart';
import '../models/component_heat.dart';
import '../models/project.dart';
import '../models/iso_fitting.dart';
import '../models/segment.dart';
import 'cut_list_summary.dart';
import 'heat_traceability.dart';
import 'material_list_builder.dart';

/// One snapshot of work recorded against a CUT id. This is not a release
/// certificate. In particular we have no expected total number of welds.
class CutHandover {
  CutHandover._(this.project, this.segments, this._types, this._heats,
      this.welds, Map<String, double> marks) {
    for (final segment in segments) {
      final progress = SawSource(project, segment).progress(marks);
      pieces += progress.total;
      cut += progress.done;
      if (!progress.complete) {
        outstandingCuts.add(
            '${segmentLabel(segment)} · ${progress.done}/${progress.total}');
      }
    }
    final points = traceabilityPoints(segments,project:project,
        portsOf: (key) => key.libraryId == null
            ? 2
            : MaterialListBuilder.portsForType(_types[key.libraryId]));
    // A symbol inside a segment or stacked on another symbol may lack an
    // addressable trace point. Count the physical symbol once, even on a tee.
    final accounted =
        points.map((point) => point.symbol?.index).whereType<int>().toSet();
    for (final segment in segments) {
      for (final fitting in segment.isoFittings) {
        if (accounted.add(fitting.index)) {
          untracked.add((segmentLabel(segment), fitting));
        }
      }
    }
    places = points.length;
    unplaced = _heats.unplaced(points).length;
    for (final point in points) {
      if (!_heats
          .forPoint(point)
          .any((heat) => heat.heatNo.trim().isNotEmpty)) {
        missingHeats.add(point);
      }
    }
    for (final weld in welds) {
      switch (weld.status) {
        case WeldStatus.ok:
          ok++;
          if (weld.ndt.values.any((n) => n.isRejected)) {
            conflicts.add(weld.weldNo);
          }
        case WeldStatus.nok:
          rejected.add(weld.weldNo);
        case WeldStatus.pending:
          pending.add(weld.weldNo);
        default:
          unknown.add(weld.weldNo);
      }
      for (final entry in weld.ndt.entries) {
        final state = entry.value;
        final label = '${weld.weldNo} · ${entry.key.code}';
        if (state.isRejected) {
          failedTests.add(label);
        } else if (state.isAwaiting) {
          dueTests.add(label);
        } else if (state.hasResult) {
          passedTests++;
        } else if (!state.isEmpty) {
          incompleteTests.add(label);
        }
      }
    }
  }

  final Project project;
  final List<Segment> segments;
  final Map<String, String> _types;
  final HeatIndex _heats;
  final List<WeldEntry> welds;
  int pieces = 0, cut = 0, places = 0, unplaced = 0, ok = 0, passedTests = 0;
  final outstandingCuts = <String>[], missingHeats = <TracePoint>[];
  final pending = <String>[], rejected = <String>[], unknown = <String>[];
  final conflicts = <String>[];
  final untracked = <(String, IsoFitting)>[];
  final dueTests = <String>[],
      failedTests = <String>[],
      incompleteTests = <String>[];

  static Future<CutHandover> load(String id, LocalRecordOwner owner) async {
    owner.requireCurrent();
    final db = await AppDatabase.get();
    final review = await db.transaction((tx) async {
      owner.requireCurrent();
      final rows = await tx.query('projects',
          where: 'id = ? AND owner_scope = ?', whereArgs: [id, owner.key]);
      if (rows.isEmpty) throw StateError('Project unavailable');
      final Project project;
      try {
        project = Project.fromRow(rows.single);
      } catch (_) {
        throw StateError('Project unavailable');
      }
      Future<List<Map<String, Object?>>> children(String table,
              {String? orderBy}) =>
          tx.query(table,
              where: 'project_id = ?', whereArgs: [id], orderBy: orderBy);
      final List<Segment> segments;
      try {
        segments = (await children('segments', orderBy: 'seq_no'))
            .map(Segment.fromRow)
            .toList();
      } catch (_) {
        throw StateError('Project unavailable');
      }
      final marks = <String, double>{
        for (final row in await children('cut_marks'))
          if (row['segment_id'] is String &&
              row['part'] is num &&
              row['cut_mm'] is num &&
              (row['cut_mm'] as num).isFinite)
            CutMarkDao.keyOf(row['segment_id'] as String, (row['part'] as num).toInt()):
                (row['cut_mm'] as num).toDouble()
      };
      final library = await tx.rawQuery(
          'SELECT id, type FROM component_library WHERE owner_scope = ? AND id IN ('
          'SELECT start_library_id FROM segments WHERE project_id = ? UNION '
          'SELECT end_library_id FROM segments WHERE project_id = ?)',
          [owner.key, id, id]);
      final types = {
        for (final row in library) row['id'] as String: row['type'] as String
      };
      final heats = HeatIndex(
          (await children('component_heats')).map(ComponentHeat.fromMap));
      // Shared names and legacy entries without a link are not project evidence.
      final entries = await tx.query('weld_journal',
          where: 'project_id = ? AND owner_scope = ? AND deleted_at IS NULL',
          whereArgs: [id, owner.key],
          orderBy: 'weld_no, id');
      return CutHandover._(project, segments, types, heats,
          entries.map(WeldEntry.fromRow).toList(), marks);
    });
    owner.requireCurrent();
    return review;
  }

  List<ReviewSection> sections(bool en) {
    String tr(String pl, String eng) => en ? eng : pl;
    String number(String label, int n) => '$label $n';
    final noData = tr('Brak odcinków', 'No segments');
    final waiting = tr('Oczekujące', 'Pending');
    final check = tr('Do sprawdzenia', 'Check');
    return [
      ReviewSection(
          tr('Cięcie rur', 'Pipe cutting'),
          pieces == 0
              ? noData
              : tr('Odcięte sztuki $cut z $pieces',
                  'Pieces cut $cut of $pieces'),
          tr('Lista cięć', 'Cut list'),
          outstandingCuts,
          hint: outstandingCuts.isEmpty
              ? null
              : tr('Odcięte sztuki na odcinku', 'Pieces cut per segment')),
      ReviewSection(
          tr('Numery wytopów', 'Heat numbers'),
          [
            places == 0
                ? noData
                : tr('Wpisano ${places - missingHeats.length} z $places',
                    'Recorded ${places - missingHeats.length} of $places'),
            if (unplaced > 0)
              number(tr('Nieprzypisane', 'Unassigned'), unplaced),
            if (untracked.isNotEmpty)
              number(tr('Poza rejestrem ISO', 'Untracked ISO fittings'),
                  untracked.length)
          ].join(' · '),
          tr('Otwórz rejestr', 'Open heat records'),
          [
            for (final p in missingHeats)
              '${p.segmentsLabel} · ${tracePlaceLabel(p, english: en, typeOf: (id) => _types[id])}',
            for (final (piece, fitting) in untracked)
              "${tr('Sprawdź ISO', 'Check ISO')} · $piece · ${fitting.describe(en)}",
          ],
          hint: missingHeats.isEmpty
              ? null
              : tr('Do sprawdzenia (mm)', 'To check (mm)')),
      ReviewSection(
          tr('Przypisane spoiny', 'Linked welds'),
          welds.isEmpty
              ? tr('Brak przypisanych spoin', 'No linked welds')
              : [
                  'OK $ok',
                  'NOK ${rejected.length}',
                  number(waiting, pending.length),
                  if (unknown.isNotEmpty) number(check, unknown.length),
                  if (conflicts.isNotEmpty)
                    number(tr('OK z NDT NOK', 'OK with failed NDT'),
                        conflicts.length)
                ].join(' · '),
          tr('Dziennik spoin', 'Weld journal'),
          [
            for (final no in conflicts) 'OK · NDT NOK · $no',
            for (final no in rejected) 'NOK · $no',
            for (final no in unknown) '$check · $no',
            for (final no in pending) '$waiting · $no'
          ],
          alert: rejected.isNotEmpty || conflicts.isNotEmpty),
      ReviewSection(
          tr('Badania NDT', 'NDT examinations'),
          passedTests == 0 &&
                  failedTests.isEmpty &&
                  dueTests.isEmpty &&
                  incompleteTests.isEmpty
              ? tr('Brak wpisów o badaniach', 'No examinations recorded')
              : [
                  'OK $passedTests',
                  'NOK ${failedTests.length}',
                  number(waiting, dueTests.length),
                  if (incompleteTests.isNotEmpty)
                    number(check, incompleteTests.length)
                ].join(' · '),
          tr('Sprawdź w dzienniku', 'Review in journal'),
          [
            for (final no in failedTests) 'NOK · $no',
            for (final no in dueTests) '$waiting · $no',
            for (final no in incompleteTests) '$check · $no'
          ],
          alert: failedTests.isNotEmpty),
    ];
  }

  static String notice(bool en) => en
      ? 'Recorded data only. This summary does not certify acceptance.'
      : 'Podsumowanie wpisów nie potwierdza odbioru instalacji.';

  /// Only generated totals go to the clipboard. All free text stays local.
  String report(bool en) => [
        en ? 'CUT · Work summary' : 'CUT · Stan prac',
        if (project.scanOmissions case final skipped?)
          skipped.description(english: en),
        for (final section in sections(en))
          '${section.title} — ${section.summary}',
        notice(en),
      ].join('\n');

  /// Compare exactly the displayed scope and counts before copying.
  String snapshot(bool en) => [
        project.id,
        project.name,
        project.lineNo,
        project.isoNo,
        project.isoRev,
        report(en),
        for (final section in sections(en)) ...section.details,
      ].join('\u0000');
}

class ReviewSection {
  const ReviewSection(this.title, this.summary, this.link, this.details,
      {this.hint, this.alert = false});
  final String title, summary, link;
  final List<String> details;
  final String? hint;
  final bool alert;
}
