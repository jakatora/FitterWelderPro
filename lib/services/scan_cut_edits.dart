import 'dart:convert';
import 'package:flutter/widgets.dart' show StringCharacters;
import '../data/pipe_schedules.dart';
import '../models/scan_sheet.dart';
import '../utils/decimal_parse.dart';
import 'iso_scanner_ai.dart';
import 'iso_dimension_marks.dart';
import 'prefab_engine.dart' show SideStop;
import 'scan_to_project.dart';
import 'scan_directions.dart';
import 'scan_geometry.dart';

/// Both a fresh edit and a restored draft must put the same signed legs in
/// the scene and in the length check. Never trust a saved direction vector.
AiSegment withCheckedProjections(AiSegment s, Map<String, double> legs) {
  const keys = {'E', 'W', 'N', 'S', 'UP', 'DOWN'};
  final v = projectionVector(legs);
  if (s.auxiliary || s.id.isEmpty || v == null || skewLengthMm(legs) == null ||
      !keys.containsAll(legs.keys) || legs.values.any((n) => n <= 0)) {
    throw const FormatException('Invalid offset projections');
  }
  return s.copyWith(
    projections: Map.unmodifiable(legs),
    projectionsConfirmed: true,
    direction: {'x': v.x, 'y': v.y, 'z': v.z},
  );
}

/// Use the same replacement rule in the picker and when resuming the drawing.
/// Keep location and weld data, discard the previous fitting's dimensions.
AiComponent correctedScanFitting(
        String id, String type, String? valveType, AiComponent? keep) =>
    AiComponent(
      id: id,
      type: type,
      valveType: valveType,
      supportType: keep?.supportType,
      label: keep?.label,
      weldNo: keep?.weldNo,
      weldType: keep?.weldType,
      weldNde: keep?.weldNde,
      weldPwht: keep?.weldPwht,
      weldPosition: keep?.weldPosition,
      throatA: keep?.throatA,
      isField: keep?.isField,
      instrumentTag: keep?.instrumentTag,
      confidence: AiConfidence.high,
      // What the drawing says about the place, not about the old
      // fitting's own type, stays.
      sizeLarge: keep?.sizeLarge,
      sizeSmall: keep?.sizeSmall,
      rating: keep?.rating,
      connectedTo: keep?.connectedTo ?? const [],
      runIds: keep?.runIds ?? const [],
      branchId: keep?.branchId,
      bomItem: keep?.bomItem,
      spoolId: keep?.spoolId,
    );

/// Keep the original reading reversible, including inch labels and end types.
typedef ReducerSize = ({int large, int small});

AiScanResult withReducerSizes(
    AiScanResult scan, Map<String, ReducerSize> sizes) {
  if (sizes.isEmpty) return scan;
  return scan.copyWith(components: [
    for (final c in scan.components)
      if (sizes[c.id] case final size? when scanToolName(c) == 'reducer')
        c.copyWith(sizeLarge: 'DN${size.large}', sizeSmall: 'DN${size.small}')
      else
        c,
  ]);
}

/// Inputs only. The cut length, review gate, totals and journal are rebuilt
/// from the original reading. The original photograph and response stay intact.
class ScanCutEdits {
  final AiScanResult scan;
  final String diameter, wall, gap;

  /// Old drafts stored prefilled values and manual entries identically.
  /// Only new drafts use pipe-only BOM rows scoped to the matching DN.
  final bool usesScopedPipeDefaults;

  /// Only untouched suggestions can follow a shared DN correction. A draft
  /// predating these flags may contain measurements, so keep its values.
  final bool automaticSize;
  final bool automaticMaterial;
  final String? material;

  /// Only explicit overrides belong to this draft. Untouched fields should
  /// follow a later archive rename or the original title block.
  final Map<String, String> identification;
  final Map<String, int> dn;
  final Map<String, ReducerSize> reducers;
  final ScanDirections directions;
  final Map<String, double> thickness, takeouts;
  final Map<String, String> measuredSizes;
  final Map<String, String> spools, weldSpools, weldSizes, headers;
  final Map<String, ScanStops> stops;

  const ScanCutEdits({
    required this.scan,
    this.usesScopedPipeDefaults = true,
    this.automaticSize = false,
    this.automaticMaterial = false,
    required this.diameter,
    required this.wall,
    required this.gap,
    required this.material,
    this.identification = const {},
    required this.dn,
    this.reducers = const {},
    this.directions = const ScanDirections(),
    required this.thickness,
    required this.takeouts,
    required this.measuredSizes,
    required this.spools,
    required this.weldSpools,
    required this.weldSizes,
    required this.headers,
    required this.stops,
  });

  /// Rebuild the same geometry for the workbench and the archive. Consumers
  /// must still apply the review gate before displaying or saving any CUT.
  ({AiScanResult geometry, ScanPlan plan, List<PlannedSegment> segments})
      rebuild() {
    double? positive(String raw) {
      final mm = parseDecimal(raw);
      return mm != null && mm.isFinite && mm > 0 ? mm : null;
    }

    final geometry = withReducerSizes(directions.apply(scan), reducers);
    final plan = planFromScan(
      geometry,
      diameterMm: positive(diameter),
      wallThicknessMm: positive(wall),
      gapMm: positive(gap) ?? 0,
      fitter: ScanFitterInput(
        segmentDn: Map.of(dn),
        segmentSpool: Map.of(spools),
        segmentWallMm: Map.of(thickness),
        takeoutMm: Map.of(takeouts),
        measuredSizes: Map.of(measuredSizes),
      ),
    );
    final segments = plan.segments.map((s) {
      // Replacing a fitting can invalidate a previously chosen reference.
      final choice = stops[s.sourceId];
      return choice == null || !referenceOptions(s).contains(choice)
          ? s
          : s.withStops(choice);
    }).toList(growable: false);
    return (geometry: geometry, plan: plan, segments: segments);
  }

  int get _draftVersion {
    if (scan.segments.any((s) => s.projectionsConfirmed)) return 6;
    if (directions.checkedSlopes.isNotEmpty) return 5;
    if (directions.travelMm.isNotEmpty) return 4;
    return directions.outlets.isEmpty ? 2 : 3;
  }

  String encode(AiScanResult original) {
    final unchanged = original.components.toSet();
    return jsonEncode({
      if (directions.checkedSlopes.isNotEmpty)
        'checkedSlopes': directions.checkedSlopes,
      'version': _draftVersion,
      if (directions.travelMm.isNotEmpty) 'travelMm': directions.travelMm,
      if (usesScopedPipeDefaults) 'pipeBasis': 1,
      if (automaticSize) 'automaticSize': true,
      if (automaticMaterial) 'automaticMaterial': true,
      if (identification.isNotEmpty) 'identification': identification,
      'pipe': [diameter, wall, gap, material],
      if (scan.segments.any((s) => s.manualSpan != null))
        'manualSpans': {
          for (final s in scan.segments)
            if (s.manualSpan case final span? when s.userConfirmed &&
                s.dimensionMm != null && !s.projectionsConfirmed && s.printLink == null)
              s.id: span.encode(s.id, s.dimensionMm!),
        },
      if (scan.segments.any((s) => s.printLink != null))
        'photoLines': {
          for (final s in scan.segments)
            if (s.printLink case final link? when s.userConfirmed && !s.projectionsConfirmed)
              s.id: link.encode(s.id),
        },
      'segments': {
        for (final (i, s) in scan.segments.indexed)
          if (!identical(s, original.segments[i]))
            s.id: [
              s.fromId,
              s.toId,
              if (s.userConfirmed) ...[s.dimensionMm, s.rawDimension],
              if (s.projectionsConfirmed) s.projections,
            ],
      },
      'fittings': {
        for (final c in scan.components)
          if (!unchanged.contains(c)) c.id: [c.type, c.valveType],
      },
      'dn': dn,
      if (directions.runs.isNotEmpty) 'axes': directions.runs,
      if (directions.ports.isNotEmpty) 'ports': directions.ports,
      if (directions.outlets.isNotEmpty) 'outlets': directions.outlets,
      if (reducers.isNotEmpty)
        'reducers': {
          for (final e in reducers.entries)
            e.key: [e.value.large, e.value.small],
        },
      't': thickness,
      'takeouts': takeouts,
      'measuredSizes': measuredSizes,
      'spools': spools,
      'weldSpools': weldSpools,
      'sizes': weldSizes,
      'headers': headers,
      'stops': {
        for (final e in stops.entries)
          e.key: [e.value.start.name, e.value.end.name]
      },
    });
  }

  static ScanCutEdits decode(String encoded, AiScanResult original,
      {required bool Function(String, String?) validFitting}) {
    try {
      return _decode(encoded, original, validFitting: validFitting);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Incompatible cut review');
    }
  }

  static ScanCutEdits _decode(String encoded, AiScanResult original,
      {required bool Function(String, String?) validFitting}) {
    Never invalid() => throw const FormatException('Incompatible cut review');
    final decoded = jsonDecode(encoded);
    if (decoded is! Map) invalid();
    final m = Map<String, dynamic>.from(decoded);
    final v5 = m['version'] == 5;
    final v6 = m['version'] == 6;
    if (!const {1, 2, 3, 4, 5, 6}.contains(m['version']) ||
        (!v6 && v5 != m.containsKey('checkedSlopes')) ||
        (!v6 && !v5 && (m['version'] == 4) != m.containsKey('travelMm')) ||
        (!v6 && !v5 &&
            m['version'] != 4 &&
            (m['version'] == 3) != m.containsKey('outlets'))) {
      invalid();
    }
    final pipe = m['pipe'] as List;
    if (pipe.length != 4 || !const {null, 'SS', 'CS'}.contains(pipe.last)) {
      invalid();
    }
    Map<String, dynamic> field(String key) => m[key] as Map<String, dynamic>;
    Map<String, String> strings(String key) =>
        Map<String, String>.from(field(key));
    Map<String, double> lengths(String key) => field(key).map((k, v) {
          final n = (v as num).toDouble();
          if (!n.isFinite || n <= 0) invalid();
          return MapEntry(k, n);
        });
    final identification = m.containsKey('identification')
        ? strings('identification')
        : const <String, String>{};
    for (final entry in identification.entries) {
      if (!const {'name', 'line', 'iso', 'revision', 'client', 'spec', 'sheet'}
              .contains(entry.key) ||
          (entry.key == 'sheet' && !validSheetInput(entry.value)) ||
          entry.value.characters.length > 80 ||
          RegExp(r'[\r\n]').hasMatch(entry.value)) {
        invalid();
      }
    }
    final changes = field('segments');
    // A damaged optional location must not erase the fitter's typed edits.
    final manualSpans = m['manualSpans'] is Map ? m['manualSpans'] as Map : const {};
    final photoLines = m['photoLines'] is Map ? m['photoLines'] as Map : const {};
    final replacements = field('fittings');
    // A replacement removes every matching row below. Never let a saved
    // edit collapse two fittings and bypass the planner's duplicate-ID gate.
    final originals = <String, AiComponent>{};
    for (final c in original.components) {
      if (replacements.containsKey(c.id) && originals.containsKey(c.id)) {
        invalid();
      }
      originals[c.id] = c;
    }
    final components = [
      ...original.components.where((c) => !replacements.containsKey(c.id)),
      for (final e in replacements.entries)
        if (e.value case [String type, String? valve]
            when validFitting(type, valve))
          correctedScanFitting(e.key, type, valve, originals[e.key])
        else
          invalid(),
    ];
    final reducers = <String, ReducerSize>{};
    if (m.containsKey('reducers')) {
      final known = kPipeWalls.map((r) => r.dn).toSet();
      for (final e in field('reducers').entries) {
        final c = components.where((c) => c.id == e.key).singleOrNull;
        if (c == null || scanToolName(c) != 'reducer') invalid();
        if (e.value case [int large, int small]
            when large > small &&
                known.contains(large) &&
                known.contains(small)) {
          reducers[e.key] = (large: large, small: small);
        } else {
          invalid();
        }
      }
    }
    final ids = components.map((c) => c.id).toSet();
    final seen = <String>{};
    AiSegment apply(AiSegment s) {
      if (!changes.containsKey(s.id)) return s;
      final data = changes[s.id] as List;
      if (!seen.add(s.id) ||
          !(data.length == 2 || data.length == 4 || (v6 && data.length == 5))) {
        invalid();
      }
      final from = data[0] as String?, to = data[1] as String?;
      if (from != null && from != s.fromId && !ids.contains(from)) invalid();
      if (to != null && to != s.toId && !ids.contains(to)) invalid();
      var linked = s.copyWith(fromId: from, toId: to);
      if (data.length == 2) return linked;
      if (data.length == 5) {
        final legs = (data[4] as Map<String, dynamic>).map(
            (key, value) => MapEntry(key, (value as num).toDouble()));
        linked = withCheckedProjections(linked, legs);
      }
      final mm = (data[2] as num).toDouble();
      final expr = data[3] as String;
      if (!mm.isFinite || mm <= 0 || expr.trim().isEmpty) invalid();
      final sameRun = data.length == 4 && !s.auxiliary && from == s.fromId && to == s.toId;
      return linked.copyWith(
          manualSpan: sameRun && !photoLines.containsKey(s.id) &&
                  s.dimensionMm == null && (s.rawDimension?.trim().isEmpty ?? true) &&
                  s.projections.isEmpty && s.partialProjections.isEmpty
              ? IsoManualSpan.restore(manualSpans[s.id], s.id, original.sourceHash, mm)
              : null,
          printLink: sameRun
              ? IsoPrintLink.restore(photoLines[s.id], s.id, original.sourceHash, mm)
              : null,
          dimensionMm: mm,
          rawDimension: expr,
          userConfirmed: true,
          confidence: AiConfidence.high);
    }

    final segments = original.segments.map(apply).toList();
    final marked = segments.where((s) => s.printLink != null).toList();
    final manual = segments.where((s) => s.manualSpan != null).toList();
    for (final (i, part) in segments.indexed) {
      final span = part.manualSpan;
      if (span != null && (manual.any((s) => s != part && span.matches(s.manualSpan!.span)) ||
          marked.any((s) => span.matches((a: s.printLink!.mark.a, b: s.printLink!.mark.b))))) {
        segments[i] = part.copyWith(manualSpan: null);
      }
      final link = part.printLink;
      if (link != null && marked.any((p) => p != part && link.sameLine(p.printLink!.mark))) {
        segments[i] = part.copyWith(printLink: null);
      }
    }
    if (seen.length != changes.length ||
        (v6 && !segments.any((s) => s.projectionsConfirmed))) {
      invalid();
    }
    final linked =
        original.copyWith(segments: segments, components: components);
    final travel = m.containsKey('travelMm')
        ? lengths('travelMm')
        : const <String, double>{};
    if (m.containsKey('travelMm') && travel.isEmpty) invalid();
    final checked = m.containsKey('checkedSlopes') ? strings('checkedSlopes') : const <String, String>{};
    if (m.containsKey('checkedSlopes') && checked.isEmpty) invalid();
    final directions = ScanDirections(
      checkedSlopes: checked,
      travelMm: travel,
      runs: m.containsKey('axes') ? strings('axes') : const {},
      ports: m.containsKey('ports') ? strings('ports') : const {},
      outlets: m.containsKey('outlets') ? strings('outlets') : const {},
    );
    if (!directions.validFor(linked)) invalid();
    return ScanCutEdits(
        scan: linked,
        directions: directions,
        identification: identification,
        reducers: reducers,
        usesScopedPipeDefaults: m['pipeBasis'] == 1,
        automaticSize: m['pipeBasis'] == 1 && m['automaticSize'] == true,
        automaticMaterial:
            m['pipeBasis'] == 1 && m['automaticMaterial'] == true,
        diameter: pipe[0] as String,
        wall: pipe[1] as String,
        gap: pipe[2] as String,
        material: pipe[3] as String?,
        dn: Map<String, int>.from(field('dn')),
        thickness: lengths('t'),
        takeouts: lengths('takeouts'),
        // Older drafts kept the value but not the size it was measured for.
        measuredSizes: m['version'] == 1 ? {} : strings('measuredSizes'),
        spools: strings('spools'),
        weldSpools: strings('weldSpools'),
        weldSizes: strings('sizes'),
        headers: strings('headers'),
        stops: field('stops').map((id, sides) {
          if (sides case [String start, String end]) {
            return MapEntry(
                id,
                ScanStops(SideStop.values.byName(start),
                    SideStop.values.byName(end)));
          }
          invalid();
        }));
  }
}
