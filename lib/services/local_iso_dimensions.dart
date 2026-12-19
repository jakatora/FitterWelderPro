import '../utils/decimal_parse.dart';
import 'iso_scanner_ai.dart';

enum LocalIsoEnd { open, elbow90, elbow45, other }

typedef LocalIsoRun = ({double mm, int dn, LocalIsoEnd start, LocalIsoEnd end});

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
    {String drawing = '', String sheet = '', String revision = ''}) {
  if (runs.isEmpty) throw ArgumentError('Empty drawing');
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
    });
  }
  return AiScanResult.fromEnvelope({
    'localIso': true,
    'result': {
      'schemaVersion': 2,
      'sizeNotation': 'DN',
      'titleBlock': {
        'units': 'mm',
        if (drawing.trim().isNotEmpty) 'drawingNumber': drawing.trim(),
        if (sheet.trim().isNotEmpty) 'sheet': sheet.trim(),
        if (revision.trim().isNotEmpty) 'revision': revision.trim(),
      },
      'segments': segments,
      'components': components,
    }
  });
}
