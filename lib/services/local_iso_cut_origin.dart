import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:crypto/crypto.dart';

import '../models/scan_sheet.dart';
import '../models/segment.dart';
import 'iso_scanner_ai.dart';
import 'local_iso_dimensions.dart';
import 'prefab_engine.dart';

/// The notebook uses UUID-prefixed iso_origin values. Scanner origins use
/// their own prefix and survive local database ID changes during ZIP restore.
const _prefix = 'scan-pin-v1:';

bool hasCutPin(Segment piece) => piece.isoOrigin?.startsWith(_prefix) == true;

/// A saved cut may have been edited since import. Only itemise gaps
/// when both the stored end values and the engine reproduce the total.
int verifiedCutGaps(Segment piece, double gapMm) {
  if (!gapMm.isFinite || gapMm <= 0 ||
      !piece.cutMm.isFinite || piece.cutMm <= 0 ||
      !piece.isoMm.isFinite ||
      !piece.startValueMm.isFinite || piece.startValueMm < 0 ||
      !piece.endValueMm.isFinite || piece.endValueMm < 0) {
    return 0;
  }
  final refs = splitIsoRef(piece.isoRef);
  final count = PrefabEngine.rootGapCount(
      startKind: piece.startKind, endKind: piece.endKind,
      startRef: refs.start, endRef: refs.end);
  final total = piece.startValueMm + piece.endValueMm + count * gapMm;
  if (count == 0 || (piece.isoMm - piece.cutMm - total).abs() >= .00001) {
    return 0;
  }
  final expected = PrefabEngine.storedSegmentCutMm(
    isoMm: piece.isoMm, isoRef: piece.isoRef,
    startKind: piece.startKind, startValueMm: piece.startValueMm,
    endKind: piece.endKind, endValueMm: piece.endValueMm,
    gapMm: gapMm,
  );
  return (expected - piece.cutMm).abs() < .00001 ? count : 0;
}

String? cutPinOrigin(
    String? ref, AiScanResult scan, List<String> parts, Segment piece) {
  final id = parts.singleOrNull;
  if (id == null || !RegExp(r'^S[1-9][0-9]*$').hasMatch(id)) return null;
  final pin = localIsoPin(scan, id, piece.isoMm);
  if (pin == null) return null;
  final key = scanSheetKey(ref);
  if (key == null) return null;
  return _origin(key, id, pin, piece);
}

String? _origin(String key, String id, LocalIsoPin pin, Segment piece) {
  final dimensions = [
    piece.isoMm,
    piece.cutMm,
    piece.diameterMm,
    piece.wallThicknessMm,
    piece.startValueMm,
    piece.endValueMm,
  ];
  if (!dimensions.every((v) => v.isFinite)) return null;
  final value = jsonEncode([
    key,
    id,
    pin.hash,
    pin.box.left,
    pin.box.top,
    pin.box.right,
    pin.box.bottom,
    ...dimensions,
    piece.isoRef,
    piece.startKind,
    piece.endKind,
    piece.startLibraryId,
    piece.endLibraryId,
  ]);
  return '$_prefix$id:${sha256.convert(utf8.encode(value))}';
}

/// A changed cut or review cannot inherit the highlight of an older piece.
/// The caller verifies the exact photo before handing it to the viewer.
Map<String, Rect> cutPinBoxes(String ref, AiScanResult scan,
    List<Segment> pieces, List<AiSegment>? reviewed, String photoHash,
    {Map<String, LocalIsoWitness>? witnesses}) {
  witnesses?.clear();
  final key = scanSheetKey(ref);
  if (key == null) return const {};
  final matched = <String, Rect>{};
  final seen = <String, String>{};
  for (final piece in pieces) {
    if (!hasCutPin(piece)) continue;
    final token = piece.isoOrigin!;
    if (token.length > 104) continue;
    final fields = token.split(':');
    if (fields.length != 3) continue;
    final id = fields[1];
    if (seen.containsKey(id)) {
      matched.remove(seen[id]);
      witnesses?.remove(seen[id]);
      continue;
    }
    seen[id] = piece.id;
    final pin = localIsoPin(scan, id, piece.isoMm);
    if (pin == null ||
        pin.hash != photoHash ||
        _origin(key, id, pin, piece) != token) {
      continue;
    }
    if (reviewed != null) {
      final current = reviewed.where((s) => s.id == id).singleOrNull;
      if (current == null ||
          current.auxiliary ||
          current.dimensionMm != pin.mm) {
        continue;
      }
    }
    matched[piece.id] = pin.box;
    if (witnesses != null) {
      final w = localIsoWitness(scan, id, piece.isoMm);
      if (w != null) witnesses[piece.id] = w;
    }
  }
  return matched;
}
