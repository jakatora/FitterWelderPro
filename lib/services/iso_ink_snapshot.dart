part of 'iso_dimension_locations.dart';

/// Local, disposable measurements of image features, never reviewed inputs.
/// Bump when changing the OCR passes, line detector or their coordinates.
/// Routing and all conflict checks run again on every use.
class _IsoInk {
  // v5 added blank lines, v6 also records regions with incomplete digits.
  // Both previous formats can reuse the OCR with a fresh geometry check.
  // Detailed sheets add a flag, never cropped photos. Unchanged v6
  // sheets remain readable by clients without the detail pass.
  static const _version = 7;
  static const _limit = 128 * 1024;
  final IsoSheetLines sheet;
  final IsoLocations observed, clear, page;
  final Map<IsoDotLine, bool> printForward;
  final List<Rect> angles;
  final List<IsoDotLine> starts;
  final List<IsoOffsetPath> offsets;
  final Map<IsoDotLine, IsoDotLine> blankSpans;
  final List<Rect> partialLabels;
  final bool legacy, detailed;
  _IsoInk(this.sheet, this.observed, this.clear, this.page, this.angles,
      this.starts, this.offsets, this.printForward, this.blankSpans,
      {this.partialLabels = const [], this.legacy = false, this.detailed = false});

  static String _digest(String hash, String body, [int version = _version]) =>
      sha256.convert(utf8.encode('iso-ink:$version:$hash:$body')).toString();

  String? pack(String hash) {
    if (sheet.lines.isEmpty || !observed.values.any((v) => v.isNotEmpty)) {
      return null;
    }
    List<double> line(IsoDotLine l) => [l.a.dx, l.a.dy, l.b.dx, l.b.dy];
    List<double> rect(Rect b) => [b.left, b.top, b.right, b.bottom];
    // Preserve insertion order, duplicate numbers, and empty lists left
    // by disputed or unlocatable prints. Never serialize OCR prose.
    List<Object> labels(IsoLocations m) => [
          for (final e in m.entries) [e.key, e.value.map(rect).toList()]
        ];
    try {
      final body = jsonEncode([
        sheet.lines.map(line).toList(),
        [
          for (final e in sheet.pipes.entries) [line(e.key), line(e.value)]
        ],
        labels(observed),
        labels(clear),
        labels(page),
        angles.map(rect).toList(),
        starts.map(line).toList(),
        [
          for (final e in offsets) [e.legs.map(line).toList(), line(e.pipe)]
        ],
        [
          for (final (i, span) in sheet.lines.indexed)
            if (printForward[span] case final forward?)
              forward ? i + 1 : -i - 1,
        ],
        [
          for (final e in blankSpans.entries) [line(e.key), line(e.value)]
        ],
        partialLabels.map(rect).toList(),
        if (detailed) true,
      ]);
      if (body.length + 64 > _limit) return null;
      return _digest(hash, body, detailed ? _version : 6) + body;
    } catch (_) {
      return null;
    }
  }

  static _IsoInk? unpack(String hash, String? encoded) {
    if (encoded == null || encoded.length <= 64 || encoded.length > _limit) {
      return null;
    }
    try {
      final body = encoded.substring(64);
      if (!body.startsWith('[')) return null;
      final digest = encoded.substring(0, 64);
      final data = jsonDecode(body) as List;
      final version = data.length - 5;
      if (version < 4 || version > _version ||
          _digest(hash, body, version) != digest) {
        return null;
      }
      List<double> coords(dynamic value) {
        final n = (value as List).cast<num>().map((v) => v.toDouble()).toList();
        if (n.length != 4 || n.any((v) => !v.isFinite || v < 0 || v > 1)) {
          throw const FormatException();
        }
        return n;
      }

      IsoDotLine line(dynamic raw) {
        final n = coords(raw);
        final l = (a: Offset(n[0], n[1]), b: Offset(n[2], n[3]));
        if (l.a == l.b) throw const FormatException();
        return l;
      }

      Rect rect(dynamic raw) {
        final n = coords(raw);
        final r = Rect.fromLTRB(n[0], n[1], n[2], n[3]);
        if (r.isEmpty) throw const FormatException();
        return r;
      }

      List<IsoDotLine> lines(dynamic raw) => (raw as List).map(line).toList();
      List<Rect> boxes(dynamic raw) => (raw as List).map(rect).toList();
      IsoLocations labels(dynamic raw) {
        final m = <double, List<Rect>>{};
        for (final pair in raw as List) {
          final key = (pair[0] as num).toDouble();
          if (!key.isFinite || key <= 0 || m.containsKey(key)) {
            throw const FormatException();
          }
          m[key] = boxes(pair[1]);
        }
        return m;
      }

      final spans = lines(data[0]);
      final pipes = {for (final p in data[1] as List) line(p[0]): line(p[1])};
      final observed = labels(data[2]), clear = labels(data[3]);
      if (spans.isEmpty ||
          !spans.toSet().containsAll(pipes.keys) ||
          observed.length != clear.length ||
          !observed.values.any((v) => v.isNotEmpty)) {
        return null;
      }
      for (final entry in clear.entries) {
        final all = observed[entry.key];
        if (all == null || entry.value.any((box) => !all.contains(box))) {
          return null;
        }
      }
      final directions = <IsoDotLine, bool>{};
      for (final n in (data[8] as List).cast<int>()) {
        if (n == 0 || n.abs() > spans.length) return null;
        final span = spans[n.abs() - 1];
        if (directions.containsKey(span)) return null;
        directions[span] = n > 0;
      }
      return _IsoInk(
          (lines: spans, pipes: pipes),
          observed,
          clear,
          labels(data[4]),
          boxes(data[5]),
          lines(data[6]),
          [
            for (final p in data[7] as List)
              (legs: lines(p[0]).toSet(), pipe: line(p[1]))
          ],
          directions,
          {
            if (version >= 5)
              for (final p in data[9] as List) line(p[0]): line(p[1])
          },
          partialLabels: version >= 6 ? boxes(data[10]) : const [],
          detailed: version >= 7,
          legacy: version < 6);
    } catch (_) {
      return null;
    }
  }
}
