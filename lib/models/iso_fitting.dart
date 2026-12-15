import 'dart:convert';

enum IsoSide { start, end, inside }

/// A physical symbol in one sketch import. The ordinal is project-local,
/// independent of pipe order, and shared by every leg touching this symbol.
class IsoFitting {
  const IsoFitting(
      {required this.index,
      required this.side,
      required this.tool,
      this.dn,
      this.dnOut,
      this.cte,
      this.length,
      this.connectionA,
      this.connectionB});
  final int index;
  final IsoSide side;
  final String tool;
  final int? dn, dnOut, cte, length;
  final String? connectionA, connectionB;

  static const labels = <String, (String, String, String)>{
    'elbow90': ('ELB90', 'Kolano 90°', 'Elbow 90°'),
    'elbow45': ('ELB45', 'Kolano 45°', 'Elbow 45°'),
    'tee': ('TEE', 'Trójnik', 'Tee'),
    'olet': ('OLET', 'Odgałęzienie', 'Branch outlet'),
    'reducer': ('RED', 'Redukcja', 'Reducer'),
    'flange': ('FLANGE', 'Kołnierz', 'Flange'),
    'blindFlange': ('BLIND', 'Kołnierz zaślepiający', 'Blind flange'),
    'cap': ('CAP', 'Dennica', 'Cap'),
    'gateValve': ('VALVE', 'Zasuwa', 'Gate valve'),
    'ballValve': ('VALVE', 'Zawór kulowy', 'Ball valve'),
    'checkValve': ('VALVE', 'Zawór zwrotny', 'Check valve'),
    'globeValve': ('VALVE', 'Zawór grzybkowy', 'Globe valve'),
    'butterflyValve': ('VALVE', 'Przepustnica', 'Butterfly valve'),
  };

  String get category => labels[tool]!.$1;
  bool get buttFitting =>
      const {'elbow90', 'elbow45', 'tee', 'reducer'}.contains(tool) &&
      [connectionA, connectionB].every((code) => code == null || code == 'BW');
  int get ports => tool == 'tee' ? 3 : 2;
  String describe(bool english) {
    final name = labels[tool]!;
    return [
      english ? name.$3 : name.$2,
      if (dn != null) 'DN$dn' else (english ? 'check DN' : 'sprawdź DN'),
      if (dnOut != null) '× DN$dnOut',
      if (cte != null) '· C-E $cte mm',
      if (length != null) '· L $length mm',
      if (connectionA != null || connectionB != null)
        '· ${connectionA ?? "?"}/${connectionB ?? "?"}',
    ].join(' ');
  }

  static String? encode(Iterable<IsoFitting> items) => items.isEmpty
      ? null
      : jsonEncode([
          for (final item in items)
            [
              item.index,
              item.side.name,
              item.tool,
              item.dn,
              item.dnOut,
              item.cte,
              item.length,
              item.connectionA,
              item.connectionB,
            ],
        ]);

  static List<IsoFitting> decode(Object? value) {
    if (value is! String || value.isEmpty) return const [];
    try {
      final result = <IsoFitting>[];
      for (final entry in jsonDecode(value) as List) {
        if (entry is! List ||
            entry.length != 9 ||
            !labels.containsKey(entry[2])) {
          return const [];
        }
        final index = entry[0] as int;
        final side =
            IsoSide.values.where((s) => s.name == entry[1]).singleOrNull;
        if (index < 0 || side == null) return const [];
        result.add(IsoFitting(
            index: index,
            side: side,
            tool: entry[2] as String,
            dn: entry[3] as int?,
            dnOut: entry[4] as int?,
            cte: entry[5] as int?,
            length: entry[6] as int?,
            connectionA: entry[7] as String?,
            connectionB: entry[8] as String?));
      }
      return List.unmodifiable(result);
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
  }
}
