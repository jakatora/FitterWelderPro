import '../database/component_heat_dao.dart';
import '../database/project_dao.dart';
import '../models/project.dart';
import 'bar_nesting.dart' show splitCutLengths;
import '../database/component_library_dao.dart';
import '../models/component_heat.dart';
import '../models/library_component.dart';
import '../models/segment.dart';
import '../models/iso_fitting.dart';
import 'cut_list_summary.dart' show segmentLabel;
import 'material_list_builder.dart';

/// One place of a CUT project a heat number (material certificate) can be
/// written for: the fitting a segment starts on, its pipe, or the fitting it
/// ends on.
///
/// Every place hangs on the segment's stable id ([Segment.id]) — never on
/// seq_no, which is reused after the last segment is deleted.
class TracePoint {
  const TracePoint({
    required this.segment,
    required this.side,
    this.shared = const [],
    this.piece,
    this.pieceCount = 1,
  });

  final Segment segment;
  final HeatPiece? piece;
  final int pieceCount;
  final TraceSide side;

  /// Other ends touching this physical fitting. A tee may have two
  /// additional legs, either way round, separated by unrelated segments.
  final List<(Segment, TraceSide)> shared;
  Iterable<(Segment, TraceSide)> get locations sync* {
    yield (segment, side);
    yield* shared;
  }

  Segment? get joinedNext => shared.length == 1 &&
          side == TraceSide.end &&
          shared.single.$2 == TraceSide.start
      ? shared.single.$1
      : null;

  IsoFitting? get symbol => side == TraceSide.pipe
      ? null
      : segment
          .fittingsAt(side == TraceSide.start ? IsoSide.start : IsoSide.end)
          .singleOrNull;

  String get key => piece == null
      ? '${segment.id}|${side.code}'
      : '${segment.id}|${side.code}|${piece!.part}';

  String? get libraryId => switch (side) {
        TraceSide.start => segment.startLibraryId,
        TraceSide.end => segment.endLibraryId,
        TraceSide.pipe => null,
      };

  /// Stored end kind (`axial`, `nonAxial`); null for the pipe.
  String? get kind => switch (side) {
        TraceSide.start => segment.startKind,
        TraceSide.end => segment.endKind,
        TraceSide.pipe => null,
      };

  /// `S03`, `S03 → S04` for a fitting shared by two segments.
  String get segmentsLabel {
    if (piece case final part?) {
      return '${segmentLabel(segment)} · ${part.part}/$pieceCount';
    }
    if (shared.isNotEmpty && symbol != null) {
      return locations.map((l) => segmentLabel(l.$1)).join(' / ');
    }
    final next = joinedNext;
    final own = segmentLabel(segment);
    return next == null ? own : '$own → ${segmentLabel(next)}';
  }
}

FittingKey? _fittingAt(Segment s, TraceSide side) => switch (side) {
      TraceSide.start => MaterialListBuilder.fittingKeyOf(
          libraryId: s.startLibraryId,
          kind: s.startKind,
          diameterMm: s.diameterMm,
          valueMm: s.startValueMm,
        ),
      TraceSide.end => MaterialListBuilder.fittingKeyOf(
          libraryId: s.endLibraryId,
          kind: s.endKind,
          diameterMm: s.diameterMm,
          valueMm: s.endValueMm,
        ),
      TraceSide.pipe => null,
    };

/// Every heat-number place of [segments], in run order (seq_no).
///
/// For each segment: its START fitting — unless it is the END fitting of the
/// previous segment (a joint: listed once, there) — then its pipe, then its
/// END fitting. An open end has no fitting and no place. Unlike the old list
/// this does not assume one continuous run: a branch, a second spool or a
/// segment that starts on an OPEN END after a fitting gets its own START.
///
/// [portsOf] gives a fitting's weld ports (library type); a flange (1 port)
/// at the end of one segment and the start of the next is a bolted PAIR —
/// two places.
List<TracePoint> traceabilityPoints(
  List<Segment> segments, {
  int Function(FittingKey key)? portsOf,
  Project? project,
}) {
  final ordered = [...segments]..sort((a, b) => a.seqNo.compareTo(b.seqNo));
  final out = <TracePoint>[];
  final bySymbol = <(String, int), List<(Segment, TraceSide)>>{};
  final sidePairs = {
    TraceSide.start: IsoSide.start,
    TraceSide.end: IsoSide.end
  };
  for (final s in ordered) {
    for (final entry in sidePairs.entries) {
      final fitting = s.fittingsAt(entry.value).singleOrNull;
      if (fitting != null) {
        (bySymbol[(s.projectId, fitting.index)] ??= []).add((s, entry.key));
      }
    }
  }

  bool joined(int i) {
    if (i + 1 >= ordered.length) {
      return false;
    }
    final left = ordered[i].fittingsAt(IsoSide.end);
    final right = ordered[i + 1].fittingsAt(IsoSide.start);
    if (left.isNotEmpty ||
        right.isNotEmpty ||
        ordered[i].projectId != ordered[i + 1].projectId) {
      return false;
    }
    final end = _fittingAt(ordered[i], TraceSide.end);
    if (end == null) {
      return false;
    }
    return MaterialListBuilder.isSameFittingAtJoint(
      end,
      _fittingAt(ordered[i + 1], TraceSide.start),
      ports: portsOf?.call(end) ?? 2,
    );
  }

  void addEnd(int i, TraceSide side) {
    final s = ordered[i];
    final symbols = s.fittingsAt(sidePairs[side]!);
    if (symbols.isNotEmpty) {
      // More than one symbol on the same side cannot be distinguished
      // by the stored (segment, side). Never guess which is certified.
      if (symbols.length != 1) return;
      final legs = bySymbol[(s.projectId, symbols.single.index)]!;
      if (legs.first != (s, side)) return;
      out.add(TracePoint(
          segment: s, side: side, shared: List.unmodifiable(legs.skip(1))));
      return;
    }
    if (_fittingAt(s, side) == null) return;
    if (side == TraceSide.start && i > 0 && joined(i - 1)) return;
    out.add(TracePoint(segment: s, side: side, shared: [
      if (side == TraceSide.end && joined(i)) (ordered[i + 1], TraceSide.start),
    ]));
  }

  for (var i = 0; i < ordered.length; i++) {
    addEnd(i, TraceSide.start);
    final s = ordered[i];
    final parts = project == null ||
            !s.cutMm.isFinite ||
            !project.stockLengthMm.isFinite ||
            project.stockLengthMm <= 0
        ? [s.cutMm]
        : splitCutLengths(s.cutMm,
            stockLengthMm: project.stockLengthMm, joinGapMm: project.gapMm);
    for (final (index, length) in parts.indexed) {
      out.add(TracePoint(
          segment: s,
          side: TraceSide.pipe,
          pieceCount: parts.length,
          piece:
              parts.length == 1 ? null : (part: index + 1, lengthMm: length)));
    }
    addEnd(i, TraceSide.end);
  }
  return out;
}

/// Heat entries of a project, looked up by place.
class HeatIndex {
  HeatIndex(Iterable<ComponentHeat> heats) {
    for (final h in heats) {
      final id = h.segmentId;
      final side = h.side;
      if (id == null || side == null) {
        _unplaced.add(h);
        continue;
      }
      _byPlace.putIfAbsent((id, side, h.piece), () => []).add(h);
    }
  }

  final _byPlace = <(String, TraceSide, HeatPiece?), List<ComponentHeat>>{};
  final _unplaced = <ComponentHeat>[];

  List<ComponentHeat> at(String segmentId, TraceSide side,
          {HeatPiece? piece}) =>
      _byPlace[(segmentId, side, piece)] ?? const [];

  /// A certificate may have been entered from any leg, including
  /// the branch of a tee. Show each stored entry once.
  List<ComponentHeat> forPoint(TracePoint p) => [
        for (final (segment, side) in p.locations)
          ...at(segment.id, side, piece: p.piece),
      ];

  /// Entries that match no place of [points]: rows migrated from a deleted
  /// segment (no segment id), or a place that no longer exists (the segment
  /// was deleted, its end turned into an open end). Shown, never dropped.
  List<ComponentHeat> unplaced(List<TracePoint> points) {
    final shown = <(String, TraceSide, HeatPiece?)>{
      for (final p in points)
        for (final (s, side) in p.locations) (s.id, side, p.piece),
    };
    return [
      ..._unplaced,
      for (final e in _byPlace.entries)
        if (!shown.contains(e.key)) ...e.value,
    ];
  }

  bool get isEmpty => _byPlace.isEmpty && _unplaced.isEmpty;
}

/// Heat numbers of one segment for the cut-list export: the fitting it
/// starts on (its own START or the previous END it shares), its pipe and
/// the fitting it ends on.
class SegmentHeats {
  const SegmentHeats({
    this.start = const [],
    this.pipe = const [],
    this.parts = const {},
    this.end = const [],
  });

  final List<String> start;
  final List<String> pipe;
  final Map<HeatPiece, List<String>> parts;
  List<String> forPiece(int part, int total, double lengthMm) =>
      total == 1 ? pipe : parts[(part: part, lengthMm: lengthMm)] ?? const [];
  final List<String> end;

  bool get isEmpty =>
      start.isEmpty &&
      pipe.isEmpty &&
      end.isEmpty &&
      parts.values.every((v) => v.isEmpty);
}

/// Segment id → [SegmentHeats], for the CSV / PDF of the cut list.
Map<String, SegmentHeats> segmentHeats(
  List<TracePoint> points,
  HeatIndex index,
) {
  final start = <String, List<String>>{};
  final pipe = <String, List<String>>{};
  final parts = <String, Map<HeatPiece, List<String>>>{};
  final end = <String, List<String>>{};
  List<String> nums(TracePoint p) =>
      [for (final h in index.forPoint(p)) if (h.heatNo.trim().isNotEmpty) h.heatNo];
  for (final p in points) {
    final numbers = nums(p);
    if (p.piece case final part?) {
      (parts[p.segment.id] ??= {})[part] = numbers;
      continue;
    }
    for (final (s, side) in p.locations) {
      final map = switch (side) {
        TraceSide.start => start,
        TraceSide.pipe => pipe,
        TraceSide.end => end,
      };
      map[s.id] = numbers;
    }
  }
  final ids = {...start.keys, ...pipe.keys, ...parts.keys, ...end.keys};
  return {
    for (final id in ids)
      id: SegmentHeats(
        start: start[id] ?? const [],
        pipe: pipe[id] ?? const [],
        parts: parts[id] ?? const {},
        end: end[id] ?? const [],
      ),
  };
}

/// One line of the heat-number report (PDF table, BOM text).
class HeatReportRow {
  const HeatReportRow({
    required this.segments,
    required this.place,
    required this.heats,
  });

  /// `S03` or `S03 → S04`.
  final String segments;

  /// What the heat is of, in the chosen language (`Rura Ø114.3 × 3.05`,
  /// `ELB90 Ø114.3`, `Kształtka (skan) Ø60.3`).
  final String place;

  /// Heat numbers, `, `-joined.
  final String heats;

  String get line => '$segments · $place: $heats';
}

/// Report rows for every place that HAS a heat number, then the unplaced
/// entries. [typeOf] names a library id (`ELB90`); null when unknown.
List<HeatReportRow> heatReportRows(
  List<TracePoint> points,
  HeatIndex index, {
  required bool english,
  required String? Function(String libraryId) typeOf,
}) {
  final rows = <HeatReportRow>[];
  for (final p in points) {
    final heats = index.forPoint(p).where((h) => h.heatNo.trim().isNotEmpty);
    if (heats.isEmpty) continue;
    rows.add(HeatReportRow(
      segments: p.segmentsLabel,
      place: tracePlaceLabel(p, english: english, typeOf: typeOf),
      heats: heats.map((h) => h.heatNo).join(', '),
    ));
  }
  for (final h in index.unplaced(points)) {
    if (h.heatNo.trim().isEmpty) continue;
    rows.add(HeatReportRow(
      segments: '—',
      place: english
          ? 'unassigned (check component)'
          : 'bez miejsca (sprawdź element)',
      heats: h.heatNo,
    ));
  }
  return rows;
}

/// What a place is, in words: the pipe with its size, a library fitting by
/// its type, a scanned fitting by its kind (never "OPEN END" — an elbow from
/// the scan has no library id but is still an elbow).
String tracePlaceLabel(
  TracePoint p, {
  required bool english,
  required String? Function(String libraryId) typeOf,
}) {
  final s = p.segment;
  final d = 'Ø${s.diameterMm.toStringAsFixed(1)}';
  if (p.side == TraceSide.pipe) {
    final name = english ? 'Pipe' : 'Rura';
    final size = '$name $d × ${s.wallThicknessMm.toStringAsFixed(2)}';
    final item = p.piece;
    if (item == null) return size;
    final mm =
        item.lengthMm.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    return '$size · $mm mm';
  }
  final side = p.side == TraceSide.start
      ? (english ? 'start' : 'początek')
      : (english ? 'end' : 'koniec');
  final fitting = p.symbol;
  if (fitting != null) {
    final description = fitting.describe(english);
    return p.shared.isEmpty ? '$description · $side' : description;
  }
  final id = p.libraryId;
  final type = id == null ? null : typeOf(id);
  final String what;
  if (type != null) {
    what = type;
  } else if (p.kind == 'axial') {
    what = english ? 'Fitting (scan)' : 'Kształtka (skan)';
  } else {
    what = english ? 'Component (scan)' : 'Element (skan)';
  }
  return '$what $d · $side';
}

/// Everything the heat screens and exports need, read in one go.
class HeatTrace {
  const HeatTrace({
    required this.points,
    required this.index,
    required this.library,
  });

  final List<TracePoint> points;
  final HeatIndex index;

  /// Library entries referenced by the segments (id → entry, null = gone).
  final Map<String, LibraryComponent?> library;

  String? typeOf(String libraryId) => library[libraryId]?.type;

  Map<String, SegmentHeats> get bySegment => segmentHeats(points, index);

  List<HeatReportRow> report({required bool english}) =>
      heatReportRows(points, index, english: english, typeOf: typeOf);
}

/// Reads the heat entries and the library types of [segments] (one project)
/// and builds the places. Library entries are looked up once each.
Future<HeatTrace> loadHeatTrace(
  String projectId,
  List<Segment> segments, {
  ComponentHeatDao? heats,
  ComponentLibraryDao? library,
}) async {
  if (segments.any((s) => s.projectId != projectId)) {
    throw StateError('Heat trace cannot combine projects');
  }
  final heatDao = heats ?? ComponentHeatDao();
  final libDao = library ?? ComponentLibraryDao();
  final lib = <String, LibraryComponent?>{};
  for (final s in segments) {
    for (final id in [s.startLibraryId, s.endLibraryId]) {
      if (id != null && !lib.containsKey(id)) {
        lib[id] = await libDao.getById(id);
      }
    }
  }
  final project = await ProjectDao().getById(projectId);
  if (project == null) throw StateError('Heat project unavailable');
  final points = traceabilityPoints(
    segments,
    project: project,
    portsOf: (key) => key.libraryId == null
        ? 2
        : MaterialListBuilder.portsForType(lib[key.libraryId]?.type),
  );
  final index = HeatIndex(await heatDao.listForProject(projectId));
  return HeatTrace(points: points, index: index, library: lib);
}
