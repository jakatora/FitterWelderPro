import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;
import 'package:flutter/foundation.dart' show listEquals;
import '../utils/decimal_parse.dart';
import 'iso_scanner_ai.dart';
import 'iso_dimension_marks.dart' show IsoManualSpan;
import 'iso_dimension_dots.dart' show IsoDotLine, isoPrintedSpan;
import 'takeout_catalog.dart' show TakeoutCatalog;

typedef LocalIsoLeg = ({double? mm, Rect box, IsoDotLine span});

enum LocalIsoLabel { printed, missing, corrected, partial }

/// Drawing-space evidence. No projection is an independent pipe and no
/// compass direction can be inferred from its unsigned printed length.
final class LocalIsoWitness {
  const LocalIsoWitness(
      {required this.span,
      required this.pipe,
      this.sourcePrint,
      this.endsAtHeader = false,
      this.label = LocalIsoLabel.printed})
      : legs = const [];
  LocalIsoWitness._offset(this.pipe, this.legs)
      : endsAtHeader = false, sourcePrint = null,
        span = legs.first.span,
        label = LocalIsoLabel.printed;

  /// A line is an address on the page, not evidence that OCR read a number.
  final LocalIsoLabel label;

  /// Optional transient ink for the zoomed offline review. Never written
  /// to a draft or used as an alternative to the original photo.
  final Uint8List? sourcePrint;
  // The plotted run terminates at a transverse pipe. Confirm the fitting.
  final bool endsAtHeader;
  bool get partial => label == LocalIsoLabel.partial;
  bool get unread => label == LocalIsoLabel.missing || partial;
  bool get entered => label != LocalIsoLabel.printed;
  Rect get lineBounds => Rect.fromPoints(span.a, span.b)
      .inflate(.001)
      .intersect(const Rect.fromLTRB(0, 0, 1, 1));

  // A fragment can sit away from the midpoint, but must be on the
  // actual dimension axis. Never use a nearby OCR label as its address.
  static bool containsFragment(IsoDotLine line, Rect box) {
    if (box.isEmpty || !box.isFinite ||
        isoPrintedSpan([line], box.center) != line) {
      return false;
    }
    final u = line.b - line.a, v = box.center - line.a;
    return (u.dx * v.dy - u.dy * v.dx).abs() <= u.distance * .001;
  }

  final IsoDotLine span, pipe;
  final List<LocalIsoLeg> legs;
  bool get isOffset => legs.isNotEmpty;

  static LocalIsoWitness? offset(IsoDotLine pipe, List<LocalIsoLeg> legs) {
    if ((legs.length != 2 && legs.length != 3) ||
        legs.where((l) => l.mm == null).length > 1) {
      return null;
    }
    bool valid(IsoDotLine v) =>
        (v.a - v.b).distance > .012 &&
        [v.a, v.b].every((p) =>
            p.isFinite && p.dx >= 0 && p.dy >= 0 && p.dx <= 1 && p.dy <= 1);
    if (!valid(pipe)) return null;
    final lines = [for (final leg in legs) leg.span];
    for (final leg in legs) {
      final box = leg.box;
      if (!valid(leg.span) ||
          lines
                  .where((line) =>
                      line == leg.span ||
                      (line.a == leg.span.b && line.b == leg.span.a))
                  .length !=
              1) {
        return null;
      }
      if (leg.mm != null && localIsoMm(localIsoNumber(leg.mm!)) != leg.mm) {
        return null;
      }
      // The line may be known without a readable label. Never fabricate
      // a crop or let a missing projection disappear from the sum.
      if (box == Rect.zero) continue;
      if (box.isEmpty ||
          !box.isFinite ||
          box.left < 0 ||
          box.top < 0 ||
          box.right > 1 ||
          box.bottom > 1 ||
          legs.where((l) => l.box.overlaps(box)).length != 1 ||
          isoPrintedSpan(lines, box.center) != leg.span) {
        return null;
      }
    }
    final result = LocalIsoWitness._offset(pipe, List.unmodifiable(legs));
    if (result.total != null &&
        localIsoMm(localIsoNumber(result.total!)) == null) {
      return null;
    }
    return result;
  }

  Rect get bounds => legs
      .map((l) =>
          l.box == Rect.zero ? Rect.fromPoints(l.span.a, l.span.b) : l.box)
      .reduce((a, b) => a.expandToInclude(b));
  double? get total => !isOffset || legs.any((l) => l.mm == null)
      ? null
      : (math.sqrt(legs.fold<double>(0, (sum, l) => sum + l.mm! * l.mm!)) * 10)
              .roundToDouble() /
          10;
  String get formula {
    final parts = legs
        .map((l) => l.mm == null ? '?²' : '${localIsoNumber(l.mm!)}²')
        .join(' + ');
    return total == null
        ? '√($parts)'
        : '√($parts) ≈ ${localIsoNumber(total!)} mm';
  }

  LocalIsoWitness? withLength(int index, double mm) {
    if (index < 0 || index >= legs.length) return null;
    final next = List.of(legs);
    next[index] = (mm: mm, box: legs[index].box, span: legs[index].span);
    return offset(pipe, next);
  }

  Object encode(String id, String hash, double mm) {
    if (!isOffset) {
      final raw = IsoManualSpan(hash, span, pipe).encode(id, mm);
      return switch (label) {
        LocalIsoLabel.printed => raw,
        LocalIsoLabel.missing => {'lineOnly': raw},
        LocalIsoLabel.partial => {'partial': raw},
        LocalIsoLabel.corrected => {'corrected': raw},
      };
    }
    if (total != mm) throw ArgumentError('Unverified offset length');
    return {
      'run': id,
      'photo': hash,
      'mm': mm,
      'pipe': [pipe.a.dx, pipe.a.dy, pipe.b.dx, pipe.b.dy],
      'legs': [
        for (final l in legs)
          [
            l.mm,
            l.box.left,
            l.box.top,
            l.box.right,
            l.box.bottom,
            l.span.a.dx,
            l.span.a.dy,
            l.span.b.dx,
            l.span.b.dy
          ]
      ],
    };
  }

  static LocalIsoWitness? restoreGroup(Map raw, String id, LocalIsoPin pin) {
    if (raw.containsKey('lineOnly') || raw.containsKey('corrected') ||
        raw.containsKey('partial')) {
      if (raw.length != 1) return null;
      final w = IsoManualSpan.restore(raw.values.single, id, pin.hash, pin.mm);
      if (w == null) return null;
      if (raw.containsKey('corrected')) {
        if (isoPrintedSpan([w.span], pin.box.center) != w.span) return null;
        return LocalIsoWitness(
            span: w.span, pipe: w.pipe, label: LocalIsoLabel.corrected);
      }
      final value = LocalIsoWitness(
          span: w.span, pipe: w.pipe,
          label: raw.containsKey('partial')
              ? LocalIsoLabel.partial : LocalIsoLabel.missing);
      if (value.partial && containsFragment(w.span, pin.box)) return value;
      return value.lineBounds == pin.box ? value : null;
    }
    final path = raw['pipe'], rows = raw['legs'];
    if (raw['run'] != id ||
        raw['photo'] != pin.hash ||
        raw['mm'] != pin.mm ||
        path is! List ||
        path.length != 4 ||
        !path.every((n) => n is num) ||
        rows is! List ||
        (rows.length != 2 && rows.length != 3)) {
      return null;
    }
    IsoDotLine line(List v, int i) => (
          a: Offset((v[i] as num).toDouble(), (v[i + 1] as num).toDouble()),
          b: Offset((v[i + 2] as num).toDouble(), (v[i + 3] as num).toDouble())
        );
    final legs = <LocalIsoLeg>[];
    for (final row in rows) {
      if (row is! List || row.length != 9 || !row.every((n) => n is num)) {
        return null;
      }
      double n(int i) => (row[i] as num).toDouble();
      legs.add((
        mm: n(0),
        box: Rect.fromLTRB(n(1), n(2), n(3), n(4)),
        span: line(row, 5)
      ));
    }
    final value = offset(line(path, 0), legs);
    return value != null && value.bounds == pin.box && value.total == pin.mm
        ? value
        : null;
  }

  @override
  bool operator ==(Object other) =>
      other is LocalIsoWitness &&
      other.label == label &&
      other.span == span &&
      other.pipe == pipe &&
      listEquals(legs, other.legs);
  @override
  int get hashCode => Object.hash(span, pipe, label, Object.hashAll(legs));
}

enum LocalIsoEnd { open, elbow90, elbow45, tee, valve, reducer, flange, other }

typedef LocalIsoRun = ({double mm, int dn, LocalIsoEnd start, LocalIsoEnd end});

/// Whether a segment's printed length is measured center-to-center (do osi)
/// or directly face-to-face / spool length (do lica / korpus).
enum LocalIsoDimensionMode { axis, face }

/// Transparent breakdown of a single pipe segment CUT calculation.
final class LocalIsoCutBreakdown {
  const LocalIsoCutBreakdown({
    required this.isoMm,
    required this.dn,
    required this.mode,
    required this.start,
    required this.end,
    required this.startDeductionMm,
    required this.endDeductionMm,
    required this.weldCount,
    required this.gapMm,
    required this.cutMm,
    this.startOtherDn,
    this.endOtherDn,
  });

  final double isoMm;
  final int dn;
  final LocalIsoDimensionMode mode;
  final LocalIsoEnd start;
  final LocalIsoEnd end;
  final int? startDeductionMm;
  final int? endDeductionMm;
  final int weldCount;
  final double gapMm;
  final double? cutMm;
  final int? startOtherDn;
  final int? endOtherDn;

  double get totalGapMm => weldCount * gapMm;
  bool get isValid => cutMm != null && cutMm! > 0;
}

int? _localIsoEndDeduction(LocalIsoEnd end, int dn, {int? otherDn}) =>
    switch (end) {
      LocalIsoEnd.open || LocalIsoEnd.valve => 0,
      LocalIsoEnd.elbow90 => TakeoutCatalog.elbow90LR[dn],
      LocalIsoEnd.elbow45 => TakeoutCatalog.elbow45LR[dn],
      LocalIsoEnd.tee => TakeoutCatalog.tee[dn],
      // ASME B16.9 Table 6.1-11 tabulates reducer end-to-end H by the larger DN.
      LocalIsoEnd.reducer =>
        TakeoutCatalog.reducer[otherDn != null && otherDn > dn ? otherDn : dn],
      LocalIsoEnd.flange => TakeoutCatalog.flangeWN150Y[dn],
      LocalIsoEnd.other => null,
    };

/// Compute the pipe cut length and itemized deductions for a single segment.
/// In [LocalIsoDimensionMode.face] mode, fitting takeouts are not subtracted
/// (preventing double-subtraction on face-to-face / spool dimensions), while
/// weld root gaps still apply when [gapMm] > 0.
LocalIsoCutBreakdown calculateLocalIsoCut({
  required double isoMm,
  required int dn,
  required LocalIsoEnd start,
  required LocalIsoEnd end,
  LocalIsoDimensionMode mode = LocalIsoDimensionMode.axis,
  double gapMm = 0,
  int? startOtherDn,
  int? endOtherDn,
}) {
  final safeGap = gapMm.isFinite && gapMm > 0 ? gapMm : 0.0;
  final weldCount =
      (start != LocalIsoEnd.open ? 1 : 0) + (end != LocalIsoEnd.open ? 1 : 0);
  final int? startDed;
  final int? endDed;
  if (mode == LocalIsoDimensionMode.face) {
    startDed = 0;
    endDed = 0;
  } else {
    startDed = _localIsoEndDeduction(start, dn, otherDn: startOtherDn);
    endDed = _localIsoEndDeduction(end, dn, otherDn: endOtherDn);
  }
  final cutMm = startDed == null || endDed == null
      ? null
      : isoMm - startDed - endDed - (weldCount * safeGap);
  return LocalIsoCutBreakdown(
    isoMm: isoMm,
    dn: dn,
    mode: mode,
    start: start,
    end: end,
    startDeductionMm: startDed,
    endDeductionMm: endDed,
    weldCount: weldCount,
    gapMm: safeGap,
    cutMm: cutMm,
    startOtherDn: startOtherDn,
    endOtherDn: endOtherDn,
  );
}

String _localIsoEndShortLabel(LocalIsoEnd end, {required bool polish}) =>
    switch (end) {
      LocalIsoEnd.open => polish ? 'koniec otwarty' : 'open end',
      LocalIsoEnd.elbow90 => polish ? 'kolano 90°' : '90° elbow',
      LocalIsoEnd.elbow45 => polish ? 'kolano 45°' : '45° elbow',
      LocalIsoEnd.tee => polish ? 'trójnik' : 'tee',
      LocalIsoEnd.valve => polish ? 'zawór' : 'valve',
      LocalIsoEnd.reducer => polish ? 'redukcja' : 'reducer',
      LocalIsoEnd.flange => polish ? 'kołnierz WN' : 'WN flange',
      LocalIsoEnd.other => polish ? 'inna kształtka' : 'other fitting',
    };

/// Format a human-readable, transparent CUT calculation breakdown for the fitter.
String formatLocalIsoCutBreakdown(
  LocalIsoCutBreakdown b, {
  bool polish = true,
}) {
  final prefix = b.mode == LocalIsoDimensionMode.axis
      ? (polish ? 'Wymiar do osi' : 'Centreline dim')
      : (polish ? 'Wymiar do lica' : 'Face-to-face dim');
  final buf = StringBuffer('$prefix: ${localIsoNumber(b.isoMm)} mm');
  if (b.mode == LocalIsoDimensionMode.axis) {
    if (b.startDeductionMm != null && b.startDeductionMm! > 0) {
      final side = polish ? 'lewy' : 'start';
      buf.write(
          ' − $side (${_localIsoEndShortLabel(b.start, polish: polish)}: ${b.startDeductionMm})');
    }
    if (b.endDeductionMm != null && b.endDeductionMm! > 0) {
      final side = polish ? 'prawy' : 'end';
      buf.write(
          ' − $side (${_localIsoEndShortLabel(b.end, polish: polish)}: ${b.endDeductionMm})');
    }
  }
  if (b.weldCount > 0 && b.gapMm > 0) {
    final gapsLabel = polish ? 'szczeliny' : 'gaps';
    buf.write(
        ' − $gapsLabel (${b.weldCount} × ${localIsoNumber(b.gapMm)} = ${localIsoNumber(b.totalGapMm)})');
  }
  if (b.cutMm != null) {
    buf.write(' = CUT ${localIsoNumber(b.cutMm!)} mm');
  }
  return buf.toString();
}

typedef LocalIsoCutSummaryItem = ({
  int number,
  String branch,
  LocalIsoCutBreakdown breakdown,
  String? direction,
});

/// Format verified/edited pipe runs grouped by branch in sequential route
/// order, with per-segment CUT breakdown, per-DN subtotals, grand total
/// pipe length, and any excluded inline valve bodies (non-pipe).
String formatLocalIsoCutListSummary(
  List<LocalIsoCutSummaryItem> items, {
  List<double> excludedValveBodyMms = const [],
  String? drawingNumber,
  bool polish = true,
}) {
  if (items.isEmpty && excludedValveBodyMms.isEmpty) return '';
  final buf = StringBuffer();
  final title = polish ? 'Lista cięć ISO (CUT)' : 'ISO Cut List (CUT)';
  final dwg = drawingNumber?.trim() ?? '';
  buf.writeln(dwg.isEmpty ? title : '$title — $dwg');

  // Group by branch preserving first-seen route order (Główna, Gałąź 1, ...).
  final byBranch = <String, List<LocalIsoCutSummaryItem>>{};
  for (final item in items) {
    final key = item.branch.trim().isEmpty
        ? (polish ? 'Główna' : 'Main')
        : item.branch.trim();
    (byBranch[key] ??= []).add(item);
  }

  final dnSums = <int, double>{};
  final dnCounts = <int, int>{};
  final dnPending = <int, int>{};
  var grandTotal = 0.0;
  var validCount = 0;
  var pendingCount = 0;

  for (final entry in byBranch.entries) {
    buf.writeln('');
    buf.writeln('[${entry.key}]');
    for (final item in entry.value) {
      final b = item.breakdown;
      final dir =
          item.direction != null && item.direction!.trim().isNotEmpty
              ? ' · ${item.direction!.trim()}'
              : '';
      buf.writeln(
          '#${item.number} · DN${b.dn}$dir · ${formatLocalIsoCutBreakdown(b, polish: polish)}');
      if (b.cutMm != null && b.cutMm! > 0) {
        dnSums[b.dn] = (dnSums[b.dn] ?? 0) + b.cutMm!;
        dnCounts[b.dn] = (dnCounts[b.dn] ?? 0) + 1;
        grandTotal += b.cutMm!;
        validCount++;
      } else {
        dnPending[b.dn] = (dnPending[b.dn] ?? 0) + 1;
        pendingCount++;
      }
    }
  }

  if (items.isNotEmpty) {
    buf.writeln('');
    final dns = {...dnSums.keys, ...dnPending.keys}.toList()..sort();
    for (final dn in dns) {
      final sum = dnSums[dn] ?? 0;
      final cnt = dnCounts[dn] ?? 0;
      final pend = dnPending[dn] ?? 0;
      final unitCount = polish ? '$cnt odc.' : '$cnt runs';
      final pendNote = pend > 0
          ? (polish ? ' (+$pend do ustalenia)' : ' (+$pend pending)')
          : '';
      final label = polish ? 'Suma' : 'Subtotal';
      buf.writeln(
          '$label DN$dn ($unitCount): ${localIsoNumber(sum)} mm$pendNote');
    }
    final totalLabel = polish ? 'Razem rura' : 'Total pipe';
    final totalCount = polish ? '$validCount odc.' : '$validCount runs';
    final totalPend = pendingCount > 0
        ? (polish ? ' (+$pendingCount do ustalenia)' : ' (+$pendingCount pending)')
        : '';
    buf.writeln(
        '$totalLabel ($totalCount): ${localIsoNumber(grandTotal)} mm$totalPend');
  }

  if (excludedValveBodyMms.isNotEmpty) {
    final grouped = <double, int>{};
    for (final mm in excludedValveBodyMms) {
      if (mm.isFinite && mm > 0) {
        grouped[mm] = (grouped[mm] ?? 0) + 1;
      }
    }
    if (grouped.isNotEmpty) {
      final parts = [
        for (final e in grouped.entries)
          '${e.value} × ${localIsoNumber(e.key)} mm'
      ].join(', ');
      final valveLabel = polish
          ? 'Wyłączone zawory (nie rura)'
          : 'Excluded valves (non-pipe)';
      buf.writeln('$valveLabel: $parts');
    }
  }
  return buf.toString().trimRight();
}

final _printed = RegExp(
  r'^(?:(?:S[1-9][0-9]{0,2}\s*[:=]\s*|S[1-9][0-9]{0,2}\s+|L\s*=\s*))?([1-9][0-9]{0,5}(?:[.,][0-9]{1,2})?)\s*mm$',
  caseSensitive: false,
);

/// Only a shortlist. A printed length might still be an overall dimension.
/// No automatic DN, material, endpoints, connections or unit conversion.
List<double> localDimensions(Iterable<String> text) {
  final values = <double>{};
  for (final line in text) {
    final hit = _printed.firstMatch(line.trim());
    if (hit == null) continue;
    final mm = parseDecimal(hit[1]);
    if (mm != null) values.add(mm);
  }
  return values.take(60).toList();
}

double? localIsoMm(String text) {
  final value = text.trim();
  if (!RegExp(r'^[1-9][0-9]{0,5}(?:[.,][0-9]{1,2})?$').hasMatch(value)) {
    return null;
  }
  return parseDecimal(value);
}

String localIsoNumber(double mm) => mm.isFinite
    ? mm.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')
    : '—';

AiScanResult localIsoDraft(List<LocalIsoRun> runs,
    {String? photoHash,
    Map<int, Rect> pins = const {},
    List<Rect> photoOrder = const [],
    Map<int, LocalIsoWitness> witnesses = const {},
    Map<int, String> directions = const {},
    Map<int, LocalIsoDimensionMode> dimensionModes = const {},
    double gapMm = 0,
    String drawing = '',
    String sheet = '',
    String revision = ''}) {
  if (runs.isEmpty) throw ArgumentError('Empty drawing');
  if (gapMm != 0 && gapMm != 2 && gapMm != 3) {
    throw ArgumentError.value(gapMm, 'gapMm');
  }
  final segments = <Map<String, dynamic>>[],
      components = <Map<String, dynamic>>[];
  for (final (index, run) in runs.indexed) {
    if (!run.mm.isFinite ||
        run.mm < 1 ||
        run.mm >= 1000000 ||
        localIsoMm(localIsoNumber(run.mm)) != run.mm ||
        run.dn < 1 ||
        run.dn > 9999) {
      throw ArgumentError('Invalid ISO run');
    }
    final id = 'S${index + 1}';
    String? component(String side, LocalIsoEnd end) {
      if (end == LocalIsoEnd.open) return null;
      final key = '$id-$side';
      components.add({
        'id': key,
        'type': end.name,
        if (end == LocalIsoEnd.tee) ...{
          'sizeLarge': 'DN${run.dn}',
          'sizeSmall': 'DN${run.dn}',
          'endType': 'BW',
        } else if (end == LocalIsoEnd.flange) ...{
          'flangeType': 'WN',
          'pipeClass': '150',
          'endType': 'WN',
        } else if (end == LocalIsoEnd.reducer) ...{
          'endType': 'BW',
        } else if (end == LocalIsoEnd.valve) ...{
          'type': 'gateValve',
          'pipeClass': '150',
          'endType': 'RF',
        },
      });
      return key;
    }

    segments.add({
      'id': id,
      'dimensionMm': run.mm,
      'rawDimension': '${localIsoNumber(run.mm)} mm',
      'dn': run.dn,
      'confidence': 'low',
      'fromId': component('A', run.start),
      'toId': component('B', run.end),
      if (run.start == LocalIsoEnd.valve ||
          dimensionModes[index] == LocalIsoDimensionMode.face)
        'refFrom': 'FACE',
      if (run.end == LocalIsoEnd.valve ||
          dimensionModes[index] == LocalIsoDimensionMode.face)
        'refTo': 'FACE',
      if (directions[index]?.trim().isNotEmpty == true)
        'direction': directions[index]!.trim(),
    });
  }
  // Holes retain the positions of pipes left out of a partial draft.
  // Never identify a pipe by its length or renumber the stable segment IDs.
  final selected = {
    for (final (i, _) in runs.indexed)
      if (pins[i] case final box?) box: 'S${i + 1}',
  };
  final order = [for (final box in photoOrder) selected[box]];
  final scan = AiScanResult.fromEnvelope({
    'localIso': true,
    if (gapMm != 0) 'localGapMm': gapMm,
    if (pins.isNotEmpty && photoHash != null)
      'localPins': {
        'sha256': photoHash,
        if (order.any((id) => id != null) &&
            selected.length == pins.length &&
            order.whereType<String>().length == pins.length &&
            photoOrder.toSet().length == photoOrder.length)
          'photoOrder': order,
        if (witnesses.isNotEmpty)
          'spans': {
            for (final (i, run) in runs.indexed)
              if (witnesses[i] case final w? when pins[i] != null)
                'S${i + 1}': w.encode('S${i + 1}', photoHash, run.mm),
          },
        'byId': {
          for (final (i, run) in runs.indexed)
            if (pins[i] case final box?)
              'S${i + 1}': [run.mm, box.left, box.top, box.right, box.bottom],
        }
      },
    'result': {
      'schemaVersion': 2,
      'sizeNotation': 'DN',
      'titleBlock': {
        'units': 'mm',
        if (runs.any((r) =>
            r.start == LocalIsoEnd.valve ||
            r.end == LocalIsoEnd.valve ||
            r.start == LocalIsoEnd.flange ||
            r.end == LocalIsoEnd.flange))
          'pipeClass': '150',
        if (drawing.trim().isNotEmpty) 'drawingNumber': drawing.trim(),
        if (sheet.trim().isNotEmpty) 'sheet': sheet.trim(),
        if (revision.trim().isNotEmpty) 'revision': revision.trim(),
      },
      'segments': segments,
      'components': components,
    }
  });
  // Keep the original close-up only while this verified photo is in use.
  // Linked drafts retain the same pins. JSON, archived scans and unrelated
  // projects never carry the pixels or look them up by measurement.
  final group = scan.envelope?['localPins'];
  if (group is Map) {
    for (final entry in witnesses.entries) {
      final image = entry.value.sourcePrint;
      if (entry.key < 0 || entry.key >= runs.length || image == null || entry.value.entered) continue;
      final id = 'S${entry.key + 1}';
      final pin = localIsoPin(scan, id, runs[entry.key].mm);
      if (pin != null) (_details[group] ??= {})[(id, pin)] = image;
    }
  }
  return scan;
}

final _details = Expando<Map<(String, LocalIsoPin), Uint8List>>();

typedef LocalIsoPin = ({double mm, Rect box, String hash});

/// A user-selected reference, never a measurement or an approval.
/// Resolve by the original unique part ID, never by position or length.
LocalIsoPin? localIsoPin(AiScanResult scan, String partId, double? currentMm) {
  final envelope = scan.envelope;
  if (envelope?['localIso'] != true ||
      currentMm == null ||
      !currentMm.isFinite ||
      currentMm <= 0) {
    return null;
  }
  final pins = envelope?['localPins'];
  if (pins is! Map) return null;
  final hash = pins['sha256'], byId = pins['byId'];
  if (hash is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
      byId is! Map) {
    return null;
  }
  final values = byId[partId];
  if (values is! List ||
      values.length != 5 ||
      values.first != currentMm ||
      !values
          .skip(1)
          .every((n) => n is num && n.isFinite && n >= 0 && n <= 1)) {
    return null;
  }
  final segment = scan.segments.where((s) => s.id == partId).singleOrNull;
  if (segment == null ||
      segment.auxiliary ||
      segment.dimensionMm != currentMm) {
    return null;
  }
  final v = values.cast<num>();
  final box = Rect.fromLTRB(
      v[1].toDouble(), v[2].toDouble(), v[3].toDouble(), v[4].toDouble());
  if (box.isEmpty) return null;
  final pin = (mm: currentMm, box: box, hash: hash);
  final spans = pins['spans'];
  // The bounds of a line or an offset must never be treated as an
  // OCR label if the source geometry failed to restore.
  if (spans is Map &&
      spans[partId] is Map &&
      LocalIsoWitness.restoreGroup(spans[partId], partId, pin) == null) {
    return null;
  }
  return pin;
}

/// Review can point back to a corrected *line*, never claim the new number
/// was printed there. Keep localIsoPin strict for exports, CUT and geometry.
LocalIsoPin? localIsoReviewPin(AiScanResult scan, AiSegment row) {
  final id = row.id, mm = row.dimensionMm;
  final exact = localIsoPin(scan, id, mm);
  if (exact != null || scan.envelope?['localIso'] != true ||
      !row.userConfirmed || row.auxiliary || mm == null ||
      !mm.isFinite || mm <= 0 || row.manualSpan != null || row.printLink != null) {
    return exact;
  }
  final original = scan.segments.where((s) => s.id == id).singleOrNull;
  if (original == null || original.fromId != row.fromId ||
      original.toId != row.toId) {
    return null;
  }
  final source = localIsoPin(scan, id, original.dimensionMm);
  if (source == null) return null;
  final line = localIsoWitness(scan, id, source.mm);
  return line != null && !line.isOffset ? source : null;
}

/// Optional drawing overlay only. Old drafts remain valid with just a box.
LocalIsoWitness? localIsoWitness(AiScanResult scan, String id, double? mm) {
  final pin = localIsoPin(scan, id, mm);
  if (pin == null) return null;
  final spans = scan.envelope!['localPins']['spans'];
  if (spans is! Map) return null;
  if (spans[id] is Map) {
    return LocalIsoWitness.restoreGroup(spans[id], id, pin);
  }
  final w = IsoManualSpan.restore(spans[id], id, pin.hash, pin.mm);
  if (w == null || isoPrintedSpan([w.span], pin.box.center) != w.span) {
    return null;
  }
  final pixels = _details[scan.envelope!['localPins']]?[(id,pin)];
  return LocalIsoWitness(span: w.span, pipe: w.pipe, sourcePrint: pixels);
}

