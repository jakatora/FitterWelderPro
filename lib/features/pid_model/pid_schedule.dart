import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'pid_info.dart';

/// One identifiable row of the visible workbook, scoped to its source P&ID.
class PidScheduleRow {
  const PidScheduleRow(this.file, this.tab, this.row, this.sheet, this.tag, this.fields);
  final String file, tab, sheet, tag;
  final int row;
  final Map<String, String> fields;
  List<Object> json() => [file, tab, row, sheet, tag, fields];
  factory PidScheduleRow.read(List a) =>
      PidScheduleRow(a[0], a[1], a[2], a[3], a[4], Map<String, String>.from(a[5]));
  static String key(String s) => s.trim().toUpperCase();
  String get type => fields['type'] ?? '';
  bool get isPipeLine => fields['category'] == 'pipeLine';
  List<String> get lineSizes {
    final raw = fields['lineSizes'];
    if (raw == null || raw.isEmpty) return [];
    final found = <String>{};
    for (final item
        in raw.trim().split(RegExp(r'[\n;|]+|[,/]\s*(?=DN\s*\d)', caseSensitive: false))) {
      final m = RegExp(r'^(?:DN\s*)?([1-9]\d{0,3})(?:[.,]0+)?(?:\s*mm)?$', caseSensitive: false)
          .firstMatch(item.trim());
      if (m == null) return [];
      found.add(m[1]!);
    }
    return found.toList();
  }

  String? get uniformDn {
    final sizes = lineSizes, main = dn('lineDn');
    final hasMain = fields['lineDn']?.trim().isNotEmpty == true;
    return sizes.length == 1 && (!hasMain || main == sizes.single) ? sizes.single : null;
  }

  (String, PidKind?, ValveType) get family => switch (type.trim().toLowerCase()) {
        'pipe line' => ('Rurociąg', PidKind.pipe, ValveType.unknown),
        'ball valve' || 'zawór kulowy' || 'kugelhahn' => (
            'Zawór kulowy',
            PidKind.valve,
            ValveType.ball
          ),
        'gate valve' || 'zasuwa' || 'absperrschieber' => ('Zasuwa', PidKind.valve, ValveType.gate),
        'check valve' || 'rückschlagventil' => ('Zawór zwrotny', PidKind.valve, ValveType.check),
        'butterfly valve' || 'absperrklappe' => (
            'Przepustnica',
            PidKind.valve,
            ValveType.butterfly
          ),
        'globe valve' => ('Zawór grzybkowy', PidKind.valve, ValveType.globe),
        'diaphragm valve' || 'membranventil' => (
            'Zawór membranowy',
            PidKind.valve,
            ValveType.diaphragm
          ),
        'blind flange' => ('Kołnierz zaślepiający', PidKind.blindFlange, ValveType.unknown),
        'pump general' when fields['description']?.toLowerCase() == 'kreiselpumpe' => (
            'Pompa wirowa',
            PidKind.pump,
            ValveType.unknown
          ),
        'pump general' => ('Pompa', null, ValveType.unknown),
        'vessel with convex cover' => (
            'Zbiornik z wypukłą pokrywą',
            PidKind.tank,
            ValveType.unknown
          ),
        _ => (type, null, ValveType.unknown)
      };
  String? dn(String field) {
    final raw = fields[field] ?? '';
    return RegExp(r'^(?:DN\s*)?([1-9]\d{0,3})(?:[.,]0+)?(?:\s*mm)?$', caseSensitive: false)
        .firstMatch(raw.trim())
        ?.group(1);
  }
}

const _headings = <String, List<String>>{
  'tag': ['technical item', 'tag', 'oznaczenie', 'kennzeichen', 'item tag'],
  'sheet': [
    'drawing name',
    'all drawings for the line',
    'p&id name',
    'drawing number',
    'numer rysunku',
    'nr rysunku',
    'nummer fließschema',
    'zeichnungsnummer'
  ],
  'type': ['equipment type', 'valve type', 'type', 'typ', 'rodzaj', 'bauart'],
  'dn1': ['dn 1', 'dn1', 'dn', 'średnica nominalna', 'nennweite'],
  'dn2': ['dn 2', 'dn2'],
  'line': ['pipe technical item', 'line number', 'nr rurociągu', 'numer rurociągu', 'leitung'],
  'lineDn': ['dn (shorttext)', 'nominal line size', 'dn główne', 'hauptnennweite'],
  'lineSizes': ['dn list (shorttext)', 'dn list', 'lista dn', 'nennweitenliste'],
  'from': ['from', 'początek', 'od', 'von'],
  'to': ['to', 'koniec', 'do', 'nach'],
  'class': ['piping classifi-cation', 'piping classification', 'piping class', 'klasa rurociągu'],
  'fluid': ['fluid code (shorttext)', 'fluid code', 'kod medium'],
  'description': ['description', 'desription', 'opis', 'beschreibung'],
  'material': ['material', 'materiał', 'werkstoff'],
};

List<PidScheduleRow> readPidSchedule((Uint8List, String) input) {
  const limit = 16 * 1024 * 1024;
  if (input.$1.length > limit) throw const FormatException('size');
  final archive = ZipDecoder().decodeBytes(input.$1);
  if (archive.length > 1500) throw const FormatException('size');
  int used = 0;
  XmlDocument? xml(String path) {
    final item = archive.findFile(path);
    if (item == null) return null;
    used += item.size;
    if (item.size > 8 * 1024 * 1024 || used > 32 * 1024 * 1024) throw const FormatException('size');
    final contents = utf8.decode(item.readBytes()!);
    if (contents.contains('<!DOCTYPE')) throw const FormatException('workbook');
    return XmlDocument.parse(contents);
  }

  final book = xml('xl/workbook.xml'), relationships = xml('xl/_rels/workbook.xml.rels');
  if (book == null || relationships == null) throw const FormatException('workbook');
  final targets = <String, String>{};
  for (final r in relationships.findAllElements('Relationship')) {
    final target = r.getAttribute('Target'), id = r.getAttribute('Id');
    if (id == null ||
        target == null ||
        r.getAttribute('TargetMode') == 'External' ||
        target.contains('..') ||
        target.contains(':')) {
      continue;
    }
    targets[id] = target.startsWith('/') ? target.substring(1) : 'xl/$target';
  }
  String plain(XmlElement e) => e
      .findAllElements('t')
      .where((t) => t.parentElement?.name.local != 'rPh')
      .map((t) => t.innerText)
      .join();
  final shared = xml('xl/sharedStrings.xml')?.findAllElements('si').map(plain).toList() ?? [];
  final rows = <PidScheduleRow>[];
  for (final sheet in book.findAllElements('sheet')) {
    if ((sheet.getAttribute('state') ?? 'visible') != 'visible') continue;
    final path = targets[sheet.getAttribute('r:id')];
    if (path == null || !path.startsWith('xl/worksheets/')) continue;
    final data = xml(path)?.rootElement.getElement('sheetData');
    if (data == null) continue;
    Map<String, int>? header;
    var read = 0;
    for (final r in data.findElements('row')) {
      if (++read > 30000) throw const FormatException('size');
      final values = <int, String>{};
      var index = 0;
      for (final c in r.findElements('c')) {
        final reference = c.getAttribute('r');
        if (reference != null) {
          index = 0;
          for (final unit in reference.toUpperCase().codeUnits) {
            if (unit < 65 || unit > 90) break;
            index = index * 26 + unit - 64;
          }
          index--;
        }
        final v = c.getElement('v')?.innerText ?? '';
        final t = c.getAttribute('t');
        final i = t == 's' ? int.tryParse(v) : null;
        final text = t == 'inlineStr'
            ? plain(c)
            : t == 's'
                ? (i != null && i >= 0 && i < shared.length ? shared[i] : '')
                : t == 'e' || t == 'b'
                    ? ''
                    : v;
        if (text.isNotEmpty && text.length <= 512 && index >= 0) values[index] = text.trim();
        index++;
      }
      if (header == null) {
        if (read > 60) break;
        final byName = {for (final v in values.entries) v.value.toLowerCase(): v.key};
        final proposed = <String, int>{};
        for (final h in _headings.entries) {
          for (final alias in h.value) {
            if (byName[alias] case final col?) {
              proposed[h.key] = col;
              break;
            }
          }
        }
        if (proposed.containsKey('tag') &&
            (proposed.containsKey('type') ||
                proposed.containsKey('lineDn') &&
                    proposed.containsKey('from') &&
                    proposed.containsKey('to'))) {
          header = proposed;
        }
        continue;
      }
      String field(String name) => values[header![name]] ?? '';
      final isLine = !header.containsKey('type') && header.containsKey('lineDn');
      final tag = field('tag'), type = isLine ? 'Pipe line' : field('type');
      if (tag.isEmpty || tag.length > 128 || type.isEmpty || !RegExp(r'\d').hasMatch(tag)) continue;
      final fields = <String, String>{
        for (final k in header.keys)
          if (k != 'sheet' && k != 'tag' && field(k).isNotEmpty) k: field(k)
      };
      if (isLine) {
        fields['category'] = 'pipeLine';
        fields['type'] = 'Pipe line';
      }
      for (final scope in field('sheet').split(RegExp(r'[\n;]+')).map((s) => s.trim()).toSet()) {
        rows.add(PidScheduleRow(input.$2, sheet.getAttribute('name') ?? '',
            int.tryParse(r.getAttribute('r') ?? '') ?? read, scope, tag, fields));
      }
      if (rows.length > 12000) throw const FormatException('size');
    }
  }
  if (rows.isEmpty) throw const FormatException('columns');
  return rows;
}

Map<String, List<PidScheduleRow>> indexPidSchedule(Iterable<PidScheduleRow> all) {
  final index = <String, List<PidScheduleRow>>{};
  for (final row in all) {
    (index[PidScheduleRow.key(row.tag)] ??= []).add(row);
  }
  return index;
}

/// Match the complete name before the extension, including punctuation and digits.
String? pidScheduleScope(String name, Iterable<String> options) {
  final stem = name
      .split(' · ')
      .first
      .trim()
      .replaceFirst(RegExp(r'\.(?:pdf|png|jpe?g|xml|tiff?)$', caseSensitive: false), '');
  final hits = options
      .where((s) => s.isNotEmpty && PidScheduleRow.key(s) == PidScheduleRow.key(stem))
      .toList();
  return hits.length == 1 ? hits.single : null;
}
