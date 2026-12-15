enum TradeField {
  materials('Materiały', 'Materials', '316L, P235GH, duplex'),
  languages('Języki', 'Languages', 'PL, EN B2, DE A2'),
  availability('Dyspozycyjność', 'Availability', null),
  portfolio('Wybrane realizacje', 'Selected projects', null, limit: 500);

  const TradeField(this.pl, this.en, this.hint, {this.limit = 120});
  final String pl;
  final String en;
  final String? hint;
  final int limit;

  String value(Object? data) {
    final raw = data is Map ? data[name] : null;
    return raw is String ? raw.trim() : '';
  }
}

bool supportsTrade(Map<String, dynamic>? account) =>
    account?['trade'] is Map &&
    account?['profileTag'] is String &&
    RegExp(r'^[0-9a-f]{64}$').hasMatch(account!['profileTag'] as String);

Map<String, dynamic> tradeValues(Map<String, dynamic> account) {
  final info = account['trade'] as Map;
  final visible = info['visible'];
  return {
    for (final f in TradeField.values) f.name: f.value(info),
    'visible': [
      for (final f in TradeField.values)
        if (account['publicProfile'] == true &&
            visible is List &&
            visible.contains(f.name) &&
            f.value(info).isNotEmpty)
          f.name,
    ],
  };
}
