part of 'pid_project.dart';

const _captionWidth = 360, _captionHeight = 96;
// Narrow and wide crops place the baseline differently. Two exposures help
// separate faint type from the black rim and frame around a photographed tag.
const _captionPasses = [
  (top: .88, bottom: 1.64, suppressBlack: true, useRed: false),
  (top: 1.00, bottom: 1.72, suppressBlack: true, useRed: false),
  (top: 1.06, bottom: 1.64, suppressBlack: false, useRed: false),
  (top: 1.06, bottom: 1.72, suppressBlack: false, useRed: false),
  (top: -.79, bottom: -.06, suppressBlack: false, useRed: false),
  (top: -.79, bottom: 0.0, suppressBlack: false, useRed: false),
  (top: .94, bottom: 1.68, suppressBlack: false, useRed: true),
  (top: .99, bottom: 1.78, suppressBlack: false, useRed: true),
];

Uint8List _captionAtlas((Uint8List, int, int, List<PipeTrace>, int) input) {
  final (bytes, w, h, pumps, turns) = input;
  final raw = decodePidImage(bytes);
  final page =
      turns % 4 == 0 ? raw : img.copyRotate(raw, angle: 90 * (turns % 4));
  final sx = page.width / w, sy = page.height / h;
  final atlas = img.Image(
      width: _captionWidth,
      height: _captionHeight * pumps.length * _captionPasses.length);
  img.fill(atlas, color: img.ColorRgb8(255, 255, 255));
  for (final (index, pump) in pumps.indexed) {
    final cx = (pump.x1 + pump.x2) * sx / 2, cy = (pump.y1 + pump.y2) * sy / 2;
    final r = pump.length * sx / 2;
    // Find the upper edge of a label frame below the caption when present.
    // The label is usually parallel to this line on a hand-held photograph.
    var slope = 0.0, score = 0, baseline = 0;
    for (var degree = -8; degree <= 8; degree += 2) {
      final m = math.tan(degree * math.pi / 180);
      for (var y = (cy + r * 1.44).round(); y <= cy + r * 2.05; y++) {
        var hit = 0;
        for (var x = -r.round(); x <= r.round(); x++) {
          final px = (cx + x).round(), py = (y + x * m).round();
          if (px >= 0 &&
              px < page.width &&
              py >= 0 &&
              py < page.height &&
              page.getPixel(px, py).luminance < 100) {
            hit++;
          }
        }
        if (hit > score || hit == score && m.abs() < slope.abs()) {
          score = hit;
          slope = m;
          baseline = y;
        }
      }
    }
    if (score < r * .95) slope = 0;
    for (final (pass, v) in _captionPasses.indexed) {
      final row = index * _captionPasses.length + pass;
      final framed = v.top < 0;
      if (framed && score < r * .95) continue;
      final left = (cx - r * (framed ? 1.4 : 1.5)).round(),
          right = (cx + r * 1.6).round();
      final origin = framed ? baseline.toDouble() : cy;
      final top = (origin + r * v.top).round(),
          bottom = (origin + r * v.bottom).round();
      final band = img.Image(
          width: math.max(1, right - left), height: math.max(1, bottom - top));
      for (final p in band) {
        final x = left + p.x, y = top + p.y + (x - cx) * slope;
        final color = x < 0 || x >= page.width || y < 0 || y >= page.height
            ? null
            : page.getPixelCubic(x.toDouble(), y);
        // The red channel gives green printed tags more contrast against paper.
        final luminance = color == null
            ? 255.0
            : (v.useRed ? color.r : color.luminance).toDouble();
        final rim =
            (x - cx) * (x - cx) + (y - cy) * (y - cy) < r * r * 1.17 * 1.17;
        final g = framed
            ? ((rim ? 200 : luminance) - 100) * 3
            : v.suppressBlack
                ? ((luminance < 85 ? 200 : luminance) - 108) * 3.7
                : (luminance - 100) * 2.8 + 25;
        final tone = g.round().clamp(0, 255);
        p.setRgb(tone, tone, tone);
      }
      final width = framed ? (band.width * 90 / r).round().clamp(1, 320) : 320;
      final height = framed ? (band.height * 90 / r).round().clamp(1, 80) : 68;
      final label = img.copyResize(band,
          width: width, height: height, interpolation: img.Interpolation.cubic);
      img.compositeImage(atlas, label,
          dstX: (_captionWidth - width) ~/ 2,
          dstY: row * _captionHeight + (_captionHeight - height) ~/ 2);
    }
  }
  return img.encodePng(atlas);
}

Future<List<Map>> _captionTesseract(Uint8List png) async {
  final exe = await _localTesseract();
  if (exe == null) return [];
  final words = await _tesseractWords(
      exe, png, ['--psm', '6', '-c', 'tessedit_char_whitelist=0123456789.']);
  return [for (final w in words) PidNote(w.text, w.box).json()];
}

typedef _PumpCaption = ({PipeTrace pump, Rect box, String tag});

/// Repeated readings must come from different crops. A missing separator is
/// weaker evidence than a fully printed tag, especially around a valve frame.
String? agreedPumpTag(List<({String text, int pass})> readings) {
  final votes = <String, Set<int>>{}, dotted = <String, Set<int>>{};
  for (final r in readings) {
    final tag = componentTag(r.text);
    if (tag == null) continue;
    (votes[tag] ??= {}).add(r.pass);
    if (r.text.trim() == tag) (dotted[tag] ??= {}).add(r.pass);
  }
  final ordered = votes.entries.toList()
    ..sort((a, b) => b.value.length.compareTo(a.value.length));
  if (ordered.isEmpty || ordered.first.value.length < 2) return null;
  final first = ordered.first;
  if (ordered.length == 1) return first.key;
  // A different well-formed identifier remains a conflict, even if repeated
  // crops agree overall. Retain it for an operator rather than guessing.
  if (dotted.keys.any((key) => key != first.key)) return null;
  final runner = ordered[1].value.length;
  if (first.value.length >= runner + 2 ||
      runner == 1 && (dotted[first.key]?.length ?? 0) >= 2) {
    return first.key;
  }
  return null;
}

// The OCR orientation can follow the many vertical valve tags instead of the
// pump nameplates. Rotate only the crop and map its evidence back to the sheet.
int _captionTurns(PipeTrace p) =>
    (p.y1 - p.y2).abs() < .01 ? 0 : (p.y1 > p.y2 ? 3 : 1);

Offset _captionPoint(Offset point, int width, int height, int turns) =>
    switch (turns % 4) {
      1 => Offset(height - point.dy, point.dx),
      3 => Offset(point.dy, width - point.dx),
      _ => point,
    };

Future<({List<PipeTrace> parts, List<PidNote> notes})> readPumpCaptions(
    List<PipeTrace> parts, List<PidNote> notes, Uint8List source, int w, int h,
    {int turns = 0}) async {
  final pumps = parts
      .where((p) =>
          p.info.kind == PidKind.pump &&
          p.info.equipmentReference?.opposedPortsOnSymbol != true &&
          p.info.source == PidSource.candidate &&
          p.info.tag.isEmpty &&
          p.info.original.isEmpty &&
          p.ink == TraceInk.symbol &&
          p.length >= 18 &&
          p.length <= 36 &&
          ((p.y1 - p.y2).abs() < .01 || (p.x1 - p.x2).abs() < .01))
      .take(18)
      .toList();
  if (pumps.isEmpty || kIsWeb) return (parts: parts, notes: notes);
  // A tiny nameplate can yield the same wrong number on several resampled
  // copies. Preserve the unlabelled symbol when the original print is that small.
  final original = img.findDecoderForData(source)?.startDecode(source);
  final sourceScale = original == null
      ? 1.0
      : math.max(original.width, original.height) / math.max(w, h);
  final proposals = <_PumpCaption>[];
  // Keep the OCR bitmap within the device limits and bound the extra work on
  // large sheets. Unread captions remain candidates for manual inspection.
  for (final rotation in [0, 1, 3]) {
    final group = pumps.where((p) => _captionTurns(p) == rotation).toList();
    final cropWidth = rotation.isEven ? w : h;
    final cropHeight = rotation.isEven ? h : w;
    for (var start = 0; start < group.length; start += 5) {
      final batch = group.skip(start).take(5).toList();
      final placed = batch.map((pump) {
        final a = _captionPoint(Offset(pump.x1, pump.y1), w, h, rotation);
        final b = _captionPoint(Offset(pump.x2, pump.y2), w, h, rotation);
        return PipeTrace(a.dx, a.dy, b.dx, b.dy, pump.ink, pump.info);
      }).toList();
      final png = await compute(_captionAtlas,
          (source, cropWidth, cropHeight, placed, (turns + rotation) % 4));
      final results = await Future.wait([
        localWords(png, uprightOnly: true).then((m) =>
            m?['turns'] == 0 ? (m!['notes'] as List).cast<Map>() : <Map>[]),
        _captionTesseract(png)
      ]);
      final votes = <int, List<({String text, int pass})>>{};
      for (final rows in results) {
        for (final row in rows) {
          final tag = componentTag(row['text'] as String);
          if (tag == null) continue;
          final box = PidNote.read(row).box;
          final slot = box.center.dy ~/ _captionHeight;
          if (slot < 0 ||
              slot >= batch.length * _captionPasses.length ||
              box.top < slot * _captionHeight ||
              box.bottom > (slot + 1) * _captionHeight) {
            continue;
          }
          (votes[slot ~/ _captionPasses.length] ??= []).add((
            text: row['text'] as String,
            pass: slot % _captionPasses.length
          ));
        }
      }
      for (final (i, p) in batch.indexed) {
        if (p.length * sourceScale < 26) continue;
        final best = agreedPumpTag(votes[i] ?? []);
        if (best == null) continue;
        final r = p.length / 2;
        final center = _captionPoint(
            Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2), w, h, rotation);
        final first = _captionPoint(
            Offset(center.dx - r * 1.5, center.dy + r * .84),
            cropWidth,
            cropHeight,
            4 - rotation);
        final last = _captionPoint(
            Offset(center.dx + r * 1.6, center.dy + r * 1.75),
            cropWidth,
            cropHeight,
            4 - rotation);
        final box = Rect.fromPoints(first, last);
        if (notes.any((n) =>
                componentTag(n.text) == best &&
                !box.inflate(5).contains(n.box.center)) ||
            parts.any((q) =>
                q.info.tag == best && q.info.kind != PidKind.drawingMark)) {
          continue;
        }
        proposals.add((pump: p, box: box, tag: best));
      }
    }
  }
  final accepted = proposals
      .where((p) => proposals.where((v) => v.tag == p.tag).length == 1)
      .toList();
  if (accepted.isEmpty) return (parts: parts, notes: notes);
  final updated = [...parts], labels = [...notes];
  for (final item in accepted) {
    final p = item.pump, index = updated.indexOf(p);
    final evidence = p.info.evidence?.expandToInclude(item.box) ?? item.box;
    updated[index] = p.withInfo(PidInfo.read({
      ...p.info.toJson(),
      'tag': item.tag,
      'box': [evidence.left, evidence.top, evidence.right, evidence.bottom]
    }));
    labels.removeWhere((n) =>
        !n.pdfText &&
        componentTag(n.text) != null &&
        item.box.contains(n.box.center));
    updated.removeWhere((q) =>
        q.info.source == PidSource.candidate &&
        q.info.kind == PidKind.drawingMark &&
        componentTag(q.info.tag) != null &&
        q.info.evidence != null &&
        item.box.contains(q.info.evidence!.center));
    labels.add(PidNote(item.tag, item.box, null, _captionTurns(p)));
  }
  return (parts: updated, notes: labels);
}
