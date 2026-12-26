part of 'iso_notebook_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// ISO NOTEBOOK — sketch <-> JSON.
//
// The notebook's drawing is a list of private model objects (`_Seg`, `_Comp`,
// `_Note`) that used to exist only in RAM. This file turns them into one JSON
// document for `iso_drawings.json` (see `lib/database/iso_drawing_dao.dart`)
// and back. It is a `part` of the screen library because the model classes
// are private to it; nothing here touches widgets, the database or the
// screen state.
//
// FORMAT (kIsoSketchFormatVersion = 7):
//   {
//     "format": 1, 2, 3, 4, 5 or 6,
//     "name": "6\"-CWS-1234",
//     "gapMm": 3,             (format 2 only — see below)
//     "items": [
//       {"kind": "seg",  "tool": "pipe", "a": [x, y], "b": [x, y],
//        "slope": "", "insulated": false,
//        "calc": null | {"iso": "2000", "ref": "centreToCentre",
//                        "deducts": [{"name": "...", "value": "..."}]}},
//       {"kind": "comp", "tool": "elbow90", "pos": [x, y], "dir": 0,
//        "dir2": 1 | null, "label": "", "dn": 100 | null,
//        "elbowSubtype": "lr90" | null, "cteMm": 152 | null,
//        "physicalLengthMm": null, "dnOut": null,
//        "endA": "buttWeld" | null, "endB": null},
//       {"kind": "note", "pos": [x, y], "text": "EL +12.500"}
//     ],
//     "takeoutMemory": {
//       "values": [{"tool": "elbow90", "dn": 100, "mm": 152}],
//       "lastDn": {"elbow90": 100}
//     }
//   }
//
// Coordinates are canvas world units (grid step 32), exactly as stored in the
// model. Enums are written by `.name` — `_Tool.name` is already a de-facto
// stable identifier (ComponentClassification keys on it).
//
// FORMAT 2 adds "gapMm", the sketch's root gap per weld. A sketch with no
// gap (0, the default) is still written as format 1 without the field — an
// older build reads it completely, so there is nothing for it to lose. Only a
// sketch that HAS a gap is written as format 2, which an older build refuses
// instead of opening it and quietly saving it back without the gap (its CUTs
// would grow by gap × welds).
//
// FORMAT 3 adds "stopA" / "stopB" to a calc: where the dimension stops at
// the pipe's end `a` / `b` (`centre` | `face` | `end`), picked per end in the
// dimension window. A DimRef cannot say which end is which and has no code
// for "through the body at both ends"; an older build would drop the stops
// and cut from the DimRef instead, so a sketch that has them is written as
// format 3 (refused by older builds); one without them keeps format 1 / 2.
//
// FORMAT 4 adds spatialDirection to pipe segments and spatialBend (incoming /
// outgoing unit vectors) to elbows. Older builds cannot preserve these rays;
// only sketches carrying them use format 4, leaving legacy encodings stable.
//
// FORMAT 5 adds spatialDirection to axial fittings and weld markers. Only
// sketches carrying these fields use format 5; older builds refuse them.
//
// FORMAT 6 stores spatialTee: its unit run ray and an optional perpendicular
// branch ray. Unknown roll stays explicit; older builds refuse this format.
//
// FORMAT 7 marks measurements awaiting verification. A reader that drops
// needsCheck would turn a preliminary value into a cut on the shop floor.
//
// FORMAT 8 retains the nominal size of a standalone scanned pipe.
// Earlier readers infer the size from fittings and would lose this DN.
//
// EVOLVING THE FORMAT: a new field that an older build would drop on its
// next autosave MUST bump [kIsoSketchFormatVersion]. An older build refuses a
// newer format (it starts a fresh sketch and leaves the stored one alone),
// which is the only way to guarantee it never overwrites data it cannot
// represent. Items this build cannot read inside a known format are counted
// in [_IsoSketch.skippedItems]; the screen then works on a copy so the
// original row stays intact.
// ═══════════════════════════════════════════════════════════════════════════

/// Version of the JSON document written into `iso_drawings.json`.
const int kIsoSketchFormatVersion = 8;

/// The stored sketch cannot be opened by this build.
class IsoSketchFormatException implements Exception {
  final String message;

  /// True when the sketch was written by a NEWER app version.
  final bool tooNew;

  const IsoSketchFormatException(this.message, {this.tooNew = false});

  @override
  String toString() => 'IsoSketchFormatException: $message';
}

/// Everything the notebook needs to put a drawing back on screen.
class _IsoSketch {
  final String name;
  final List<_Item> items;

  /// `_IsoState._compDimCache`: (tool, DN) → take-out typed for this drawing.
  final Map<(_Tool, int), int> takeoutByDn;

  /// `_IsoState._lastDnByTool`.
  final Map<_Tool, int> lastDnByTool;

  /// Items present in the document that this build could not read.
  final int skippedItems;

  /// Root gap per weld (mm); 0 = none.
  final double gapMm;

  const _IsoSketch({
    required this.name,
    required this.items,
    this.gapMm = 0,
    this.takeoutByDn = const {},
    this.lastDnByTool = const {},
    this.skippedItems = 0,
  });
}

// ── encode ──────────────────────────────────────────────────────────────────

List<double> _encodeOffset(Offset o) => [
      o.dx.isFinite ? o.dx : 0.0,
      o.dy.isFinite ? o.dy : 0.0,
    ];

Map<String, Object?> _encodeCalc(_CutCalc c) => {
      'iso': c.iso,
      if (c.needsCheck) 'needsCheck': true,
      'ref': c.ref.name,
      if (c.hasStops) 'stopA': c.stopA!.name,
      if (c.hasStops) 'stopB': c.stopB!.name,
      'deducts': [
        for (final d in c.deducts) {'name': d.name, 'value': d.value},
      ],
    };

bool _sketchHasStops(_IsoSketch s) =>
    s.items.any((it) => it is _Seg && (it.calc?.hasStops ?? false));

Map<String, Object?> _encodeItem(_Item it) {
  if (it is _Seg) {
    return {
      'kind': 'seg',
      'tool': it.t.name,
      'a': _encodeOffset(it.a),
      'b': _encodeOffset(it.b),
      'slope': it.slope,
      if (it.scanWall case final wall?)
        'scanWall': {'dn': wall.dn, 'od': wall.od, 'mm': wall.mm,
          'individual': wall.individual},
      if (it.photoNumber != null) 'photoNumber': it.photoNumber,
      'insulated': it.insulated,
      if (it.pipeDn != null) 'pipeDn': it.pipeDn,
      'calc': it.calc == null ? null : _encodeCalc(it.calc!),
      if (it.spatialDirection != null)
        'spatialDirection': it.spatialDirection!.toJson(),
    };
  }
  if (it is _Comp) {
    return {
      'kind': 'comp',
      'tool': it.t.name,
      'pos': _encodeOffset(it.pos),
      'dir': it.dir,
      'dir2': it.dir2,
      'label': it.label,
      if (it.scanRef.isNotEmpty) 'scanRef': it.scanRef,
      'dn': it.dn,
      'elbowSubtype': it.elbowSubtype?.name,
      'cteMm': it.cteMm,
      'physicalLengthMm': it.physicalLengthMm,
      'dnOut': it.dnOut,
      if (it.reducerWeld) 'reducerWeld': true,
      'endA': it.endA?.name,
      'endB': it.endB?.name,
      if (it.spatialTee != null) 'spatialTee': it.spatialTee!.toJson(),
      if (it.spatialBend != null) 'spatialBend': it.spatialBend!.toJson(),
      if (it.spatialDirection != null)
        'spatialDirection': it.spatialDirection!.toJson(),
    };
  }
  if (it is _Note) {
    return {
      'kind': 'note',
      'pos': _encodeOffset(it.pos),
      'text': it.text,
    };
  }
  // A new _Item subtype has to be taught to this codec; failing the save is
  // loud, while writing nothing for it would lose it on the next reopen.
  throw StateError('ISO sketch codec does not know ${it.runtimeType}');
}

Map<String, Object?> _encodeIsoSketch(_IsoSketch s) => {
      'format': s.items.whereType<_Seg>().any((it) => it.pipeDn != null)
          ? 8
          : s.items.whereType<_Seg>().any((it) => it.calc?.needsCheck == true)
          ? 7
          : s.items.any((it) => it is _Comp && it.spatialTee != null)
              ? 6
              : s.items.any((it) => it is _Comp && it.spatialDirection != null)
                  ? 5
                  : s.items.any((it) =>
                          (it is _Seg && it.spatialDirection != null) ||
                          (it is _Comp && it.spatialBend != null))
                      ? 4
                      : _sketchHasStops(s)
                          ? 3
                          : (s.gapMm > 0 ? 2 : 1),
      'name': s.name,
      if (s.gapMm > 0) 'gapMm': s.gapMm,
      'items': [for (final it in s.items) _encodeItem(it)],
      'takeoutMemory': {
        'values': [
          for (final e in s.takeoutByDn.entries)
            {'tool': e.key.$1.name, 'dn': e.key.$2, 'mm': e.value},
        ],
        'lastDn': {
          for (final e in s.lastDnByTool.entries) e.key.name: e.value,
        },
      },
    };

// ── decode ──────────────────────────────────────────────────────────────────

/// Thrown inside the item decoder; the item is skipped and counted.
class _UnreadableItem implements Exception {
  const _UnreadableItem();
}

final Map<String, _Tool> _toolByName = _Tool.values.asNameMap();
final Map<String, DimRef> _dimRefByName = DimRef.values.asNameMap();
final Map<String, SideStop> _stopByName = SideStop.values.asNameMap();
final Map<String, _ElbowSubtype> _elbowByName =
    _ElbowSubtype.values.asNameMap();
final Map<String, EndConnection> _endByName = EndConnection.values.asNameMap();

T _enumOrThrow<T>(Map<String, T> byName, Object? raw) {
  final v = raw is String ? byName[raw] : null;
  if (v == null) throw const _UnreadableItem();
  return v;
}

T? _optionalEnum<T>(Map<String, T> byName, Object? raw) =>
    raw == null ? null : _enumOrThrow(byName, raw);

Offset _decodeOffset(Object? raw) {
  if (raw is! List || raw.length != 2) throw const _UnreadableItem();
  final x = raw[0];
  final y = raw[1];
  if (x is! num || y is! num) throw const _UnreadableItem();
  final o = Offset(x.toDouble(), y.toDouble());
  if (!o.dx.isFinite || !o.dy.isFinite) throw const _UnreadableItem();
  return o;
}

int? _wholeNumber(Object? raw) {
  if (raw is int) return raw;
  if (raw is! double || !raw.isFinite) return null;
  final value = raw.toInt();
  return value == raw ? value : null;
}

int? _optionalInt(Object? raw) {
  if (raw == null) return null;
  return _wholeNumber(raw) ?? (throw const _UnreadableItem());
}

int? _decodeHeading(Object? raw) {
  final heading = _optionalInt(raw);
  if (heading != null && (heading < 0 || heading >= _isoHeadings.length)) {
    throw const _UnreadableItem();
  }
  return heading;
}

String _string(Object? raw) {
  if (raw == null) return '';
  if (raw is! String) throw const _UnreadableItem();
  return raw;
}

_CutCalc _decodeCalc(Object? raw) {
  if (raw is! Map) throw const _UnreadableItem();
  final deductsRaw = raw['deducts'] ?? const [];
  if (deductsRaw is! List) throw const _UnreadableItem();
  final deducts = <_Deduct>[
    for (final d in deductsRaw)
      if (d is Map)
        _Deduct(_string(d['name']), _string(d['value']))
      else
        throw const _UnreadableItem(),
  ];
  final stopA = _optionalEnum(_stopByName, raw['stopA']);
  final stopB = _optionalEnum(_stopByName, raw['stopB']);
  // Both or neither: a half pair cannot be cut from.
  if ((stopA == null) != (stopB == null)) throw const _UnreadableItem();
  if (raw.containsKey('needsCheck') && raw['needsCheck'] is! bool) {
    throw const _UnreadableItem();
  }
  return _CutCalc(
    _string(raw['iso']),
    needsCheck: raw['needsCheck'] == true,
    deducts: deducts,
    ref: raw['ref'] == null
        ? DimRef.centreToCentre
        : _enumOrThrow(_dimRefByName, raw['ref']),
    stopA: stopA,
    stopB: stopB,
  );
}

IsoSpatialVector? _decodeSpatialDirection(
    Object? raw, Offset a, Offset b, _Tool tool) {
  if (raw == null) return null;
  final v = IsoSpatialVector.fromJson(raw);
  if (v == null || tool != _Tool.pipe || (v.magnitude - 1).abs() > 1e-8) {
    throw const _UnreadableItem();
  }
  final p = v.projected;
  final projected = Offset(p.x, p.y), line = b - a;
  if (projected.distance < 1e-10 || line.distance < 1e-10) {
    throw const _UnreadableItem();
  }
  final alignment = (projected.dx * line.dx + projected.dy * line.dy) /
      (projected.distance * line.distance);
  if (!alignment.isFinite || alignment < 1 - 1e-8) {
    throw const _UnreadableItem();
  }
  return v;
}

IsoSpatialVector? _decodeSpatialComponentDirection(Object? raw, _Tool tool) {
  if (raw == null) return null;
  final v = IsoSpatialVector.fromJson(raw);
  final allowed =
      IsoNotebookController._kFittings.containsValue(tool) && tool != _Tool.tee;
  if (!allowed || v == null || (v.magnitude - 1).abs() > 1e-8) {
    throw const _UnreadableItem();
  }
  final p = v.projected;
  if (p.x * p.x + p.y * p.y < 1e-20) throw const _UnreadableItem();
  return v;
}

IsoSpatialTee? _decodeSpatialTee(Object? raw, _Tool tool) {
  if (raw == null) return null;
  final tee = IsoSpatialTee.fromJson(raw);
  if (tool != _Tool.tee || tee == null) throw const _UnreadableItem();
  return tee;
}

IsoSpatialElbow? _decodeSpatialBend(
    Object? raw, _Tool tool, _ElbowSubtype? subtype) {
  if (raw == null) return null;
  final bend = IsoSpatialElbow.fromJson(raw);
  if (bend == null || (tool != _Tool.elbow45 && tool != _Tool.elbow90)) {
    throw const _UnreadableItem();
  }
  final angle = tool == _Tool.elbow45 ? 45 : 90;
  if ((bend.degrees - angle).abs() > 1e-7) throw const _UnreadableItem();
  if (subtype != null &&
      ((subtype == _ElbowSubtype.lr45 || subtype == _ElbowSubtype.sr45)
              ? 45
              : 90) !=
          angle) {
    throw const _UnreadableItem();
  }
  return bend;
}

_Item _decodeItem(Object? raw) {
  if (raw is! Map) throw const _UnreadableItem();
  switch (raw['kind']) {
    case 'seg':
      final tool = _enumOrThrow(_toolByName, raw['tool']);
      if (!tool.isLine) throw const _UnreadableItem();
      final insulated = raw['insulated'] ?? false;
      if (insulated is! bool) throw const _UnreadableItem();
      final a = _decodeOffset(raw['a']), b = _decodeOffset(raw['b']);
      final dn = raw['pipeDn'];
      if (raw.containsKey('pipeDn') &&
          (tool != _Tool.pipe || dn is! int || dn <= 0)) {
        throw const _UnreadableItem();
      }
      SketchScanWall? wall;
      if (raw.containsKey('scanWall')) {
        final data = raw['scanWall'];
        if (tool != _Tool.pipe || data is! Map || data['dn'] is! int ||
            data['od'] is! num || data['mm'] is! num || data['individual'] is! bool) {
          throw const _UnreadableItem();
        }
        wall = SketchScanWall(data['dn'] as int, (data['od'] as num).toDouble(),
            (data['mm'] as num).toDouble(), individual: data['individual'] as bool);
        if (!wall.standardOd) throw const _UnreadableItem();
      }
      return _Seg(
        a,
        b,
        tool,
        calc: raw['calc'] == null ? null : _decodeCalc(raw['calc']),
        slope: _string(raw['slope']),
        photoNumber: switch (raw['photoNumber']) {
          final int n when tool == _Tool.pipe && n > 0 && n <= 100 => n,
          _ => null,
        },
        insulated: insulated,
        pipeDn: dn as int?,
        scanWall: wall,
        spatialDirection:
            _decodeSpatialDirection(raw['spatialDirection'], a, b, tool),
      );
    case 'comp':
      final tool = _enumOrThrow(_toolByName, raw['tool']);
      if (!tool.isComp) throw const _UnreadableItem();
      final subtype = _optionalEnum(_elbowByName, raw['elbowSubtype']);
      return _Comp(
        _decodeOffset(raw['pos']),
        tool,
        dir: _decodeHeading(raw['dir']) ?? 0,
        dir2: _decodeHeading(raw['dir2']),
        label: _string(raw['label']),
        scanRef: _scanFittingTag(raw['scanRef']),
        dn: _optionalInt(raw['dn']),
        elbowSubtype: subtype,
        cteMm: _optionalInt(raw['cteMm']),
        physicalLengthMm: _optionalInt(raw['physicalLengthMm']),
        dnOut: _optionalInt(raw['dnOut']),
        reducerWeld: tool == _Tool.weld && raw['reducerWeld'] == true,
        endA: _optionalEnum(_endByName, raw['endA']),
        endB: _optionalEnum(_endByName, raw['endB']),
        spatialTee: _decodeSpatialTee(raw['spatialTee'], tool),
        spatialBend: _decodeSpatialBend(raw['spatialBend'], tool, subtype),
        spatialDirection:
            _decodeSpatialComponentDirection(raw['spatialDirection'], tool),
      );
    case 'note':
      return _Note(_decodeOffset(raw['pos']), _string(raw['text']));
    default:
      throw const _UnreadableItem();
  }
}

/// Reads a decoded JSON document back into a sketch.
///
/// Throws [IsoSketchFormatException] when the document is not a sketch at
/// all or comes from a newer format. Individual unreadable items do NOT
/// throw: they are skipped and counted, so one odd element never costs the
/// fitter the rest of the drawing.
_IsoSketch _decodeIsoSketch(Object? raw) {
  if (raw is! Map) {
    throw const IsoSketchFormatException('not a JSON object');
  }
  final format = raw['format'];
  if (format is! int) {
    throw const IsoSketchFormatException('missing format version');
  }
  if (format > kIsoSketchFormatVersion) {
    throw IsoSketchFormatException(
      'format $format is newer than $kIsoSketchFormatVersion',
      tooNew: true,
    );
  }
  final itemsRaw = raw['items'] ?? const [];
  if (itemsRaw is! List) {
    throw const IsoSketchFormatException('items is not a list');
  }

  if (format < 8 &&
      itemsRaw.any((it) => it is Map && it.containsKey('pipeDn'))) {
    throw const IsoSketchFormatException('pipe DN requires format 8');
  }
  if (format < 7 && itemsRaw.any((it) =>
      it is Map && it['calc'] is Map && (it['calc'] as Map).containsKey('needsCheck'))) {
    throw const IsoSketchFormatException('measurement review requires format 7');
  }
  if (format < 6 &&
      itemsRaw.any((it) => it is Map && it['spatialTee'] != null)) {
    throw const IsoSketchFormatException('spatial tee requires format 6');
  }
  if (format < 5 &&
      itemsRaw.any((it) =>
          it is Map &&
          it['kind'] == 'comp' &&
          it['spatialDirection'] != null)) {
    throw const IsoSketchFormatException(
        'spatial component orientation requires format 5');
  }
  if (format < 4 &&
      itemsRaw.any((it) =>
          it is Map &&
          (it['spatialDirection'] != null || it['spatialBend'] != null))) {
    throw const IsoSketchFormatException('spatial geometry requires format 4');
  }
  final items = <_Item>[];
  var skipped = 0;
  for (final r in itemsRaw) {
    try {
      items.add(_decodeItem(r));
    } on _UnreadableItem {
      skipped++;
    }
  }

  // The take-out memory is a typing convenience, not drawing data: an entry
  // this build cannot read is dropped without counting against the sketch.
  final takeoutByDn = <(_Tool, int), int>{};
  final lastDn = <_Tool, int>{};
  final memory = raw['takeoutMemory'];
  if (memory is Map) {
    final values = memory['values'];
    if (values is List) {
      for (final v in values) {
        if (v is! Map) continue;
        final tool = v['tool'] is String ? _toolByName[v['tool']] : null;
        final dn = _wholeNumber(v['dn']);
        final mm = _wholeNumber(v['mm']);
        if (tool == null || dn == null || mm == null) continue;
        takeoutByDn[(tool, dn)] = mm;
      }
    }
    final last = memory['lastDn'];
    if (last is Map) {
      for (final e in last.entries) {
        final tool = e.key is String ? _toolByName[e.key] : null;
        final dn = _wholeNumber(e.value);
        if (tool == null || dn == null) continue;
        lastDn[tool] = dn;
      }
    }
  }

  final name = raw['name'];
  // A gap that is not a finite, positive number is read as 0 — it must never
  // LENGTHEN a pipe, and 0 is what every sketch had before gaps existed.
  final gapRaw = raw['gapMm'];
  final gap = (gapRaw is num && gapRaw.isFinite && gapRaw > 0)
      ? gapRaw.toDouble()
      : 0.0;
  return _IsoSketch(
    name: name is String ? name : '',
    gapMm: gap,
    items: items,
    takeoutByDn: takeoutByDn,
    lastDnByTool: lastDn,
    skippedItems: skipped,
  );
}

/// JSON text → model → JSON text. The round trip the autosave relies on,
/// exposed so a test can prove every field of every element survives it.
@visibleForTesting
String isoSketchRoundTripForTesting(String json) =>
    jsonEncode(_encodeIsoSketch(_decodeIsoSketch(jsonDecode(json))));

/// How many items of [json] this build cannot read.
@visibleForTesting
int isoSketchSkippedItemsForTesting(String json) =>
    _decodeIsoSketch(jsonDecode(json)).skippedItems;
