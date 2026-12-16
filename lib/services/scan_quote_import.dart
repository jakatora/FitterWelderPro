/// Spoiny zapisanego odczytu skanera izometryku jako [ImportWeld] dla
/// importu do wyceny (`domain/quotes/quote_import.dart`).
///
/// Mapa spoin powstaje TĄ SAMĄ ścieżką co na ekranie przeglądu skanu
/// ([weldMapOfScan]: id odcinków → [planFromScan] → [buildWeldMap]) — numer,
/// rodzaj, rozmiar i warsztat/obiekt spoiny znaczą tu to samo co w mapie
/// spoin i w dzienniku. Rozmiar spoiny to rozmiar jej odcinka z planu;
/// gdy rysunek go nie podaje (brak DN, brak schedule) — zostaje pusty
/// i spoina trafia do pominiętych, nic nie jest zgadywane.
///
/// Ról króćca i rury głównej nie ustalamy po wielkości. Wynik ręcznego
/// wyboru na skanie jest dostępny w dzienniku powiązanego projektu.
library;

import '../domain/quotes/quote_import.dart';
import 'iso_scanner_ai.dart';
import 'scan_outputs.dart';

/// Spoiny mapy spoin odczytu [scan], w kolejności mapy.
List<ImportWeld> importWeldsFromScan(AiScanResult scan) {
  final map = weldMapOfScan(scan);
  return uniqueScanWelds(map.welds.map(_importWeld));
}

/// On a single drawing, don't bill any occurrence of a repeated mark until
/// the fitter resolves it. Keep all occurrences visible in the preview.
/// General journal imports can span multiple drawings and have other rules.
List<ImportWeld> uniqueScanWelds(Iterable<ImportWeld> source) {
  final items = source.toList();
  final seen = <String>{};
  final repeated = <String>{};
  String key(ImportWeld w) => w.ref.trim().toLowerCase();
  for (final w in items) {
    final mark = key(w);
    if (mark.isNotEmpty && !seen.add(mark)) repeated.add(mark);
  }
  return [
    for (final w in items)
      if (repeated.contains(key(w)))
        ImportWeld(ref: w.ref, skip: ImportSkipReason.repeatedNumber)
      else
        w
  ];
}

ImportLocation _location(String? l) => switch (l) {
      'shop' => ImportLocation.shop,
      'field' => ImportLocation.field,
      _ => ImportLocation.unknown,
    };

ImportWeld _importWeld(PlannedWeld w) {
  if (w.isBranch && w.needsSizeCheck) {
    return ImportWeld(ref: w.number, skip: ImportSkipReason.ambiguousBranch);
  }
  return ImportWeld(
    ref: w.number,
    jointType: w.jointType.trim().toUpperCase(),
    odMm: w.odMm,
    wallMm: w.wallMm,
    headerOdMm: w.headerOdMm,
    position: w.position ?? '',
    location: _location(w.location),
  );
}

/// Etykieta pozycji wyceny dla odczytu: „ISO 12-345 rev B" (numer rysunku
/// i rewizja z tabelki), inaczej numer linii, inaczej [fallbackName].
String scanImportLabel(AiScanResult scan, {String? fallbackName}) {
  final tb = scan.titleBlock;
  final dwg = tb.drawingNumber?.trim() ?? '';
  final rev = tb.revision?.trim() ?? '';
  if (dwg.isNotEmpty) {
    final base = dwg.toUpperCase().startsWith('ISO') ? dwg : 'ISO $dwg';
    return rev.isEmpty ? base : '$base rev $rev';
  }
  final line = tb.lineNumber?.trim() ?? '';
  if (line.isNotEmpty) return line;
  return fallbackName?.trim() ?? '';
}
