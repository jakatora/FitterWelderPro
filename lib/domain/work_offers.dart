import 'dart:convert';

enum PayBasis { hourly, weld, di }

enum OfferPeriod { week, month, rotation }

const offerCurrencies = [
  'PLN',
  'EUR',
  'GBP',
  'USD',
  'CHF',
  'NOK',
  'DKK',
  'SEK',
  'CZK'
];

enum OfferField {
  country('Kraj lub miejsce', 'Country or site'),
  method('Zawód lub metoda', 'Trade or process'),
  hours('Godziny bez nadgodzin', 'Regular hours'),
  rate('Stawka za godzinę', 'Hourly rate'),
  extraHours('Nadgodziny', 'Overtime hours'),
  extraRate('Pełna stawka za nadgodzinę', 'Full overtime rate'),
  weldCount('Liczba spoin', 'Number of welds'),
  weldRate('Stawka za spoinę', 'Rate per weld'),
  diCount('Liczba cali średnicy (DI)', 'Diameter inches (DI)'),
  diRate('Stawka za DI', 'Rate per DI'),
  days('Dni z dietą', 'Allowance days'),
  allowance('Dieta za dzień', 'Daily allowance'),
  nights('Płatne noclegi', 'Nights at your expense'),
  lodging('Koszt za noc', 'Cost per night'),
  travel('Przejazdy łącznie', 'Total travel costs'),
  other('Pozostałe koszty', 'Other costs');

  const OfferField(this.pl, this.en);
  final String pl, en;
  bool get text => this == country || this == method;
  bool get count => this == weldCount || this == days || this == nights;
  String label(bool english, PayBasis basis) {
    if (this == hours && basis != PayBasis.hourly) {
      return english ? 'Total hours worked' : 'Łączny czas pracy (h)';
    }
    return english ? en : pl;
  }
}

typedef F = OfferField;

String offerMoney(int cents, bool english) {
  final v = cents.abs();
  return '${cents < 0 ? '-' : ''}${v ~/ 100}${english ? '.' : ','}${(v % 100).toString().padLeft(2, '0')}';
}

// Exact hundredths. Reject ambiguous thousands separators and fractional counts.
int? offerAmount(String raw, {bool count = false}) {
  final text = raw.trim().replaceAll(',', '.');
  if (text.isEmpty) return 0;
  if (!RegExp(r'^\d{1,7}(?:\.\d{1,2})?$').hasMatch(text) ||
      (count && text.contains('.'))) {
    return null;
  }
  final parts = text.split('.');
  return int.parse(parts.first) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
}

int _round(int n, int d) => n < 0 ? -_round(-n, d) : (n + d ~/ 2) ~/ d;

class OfferTotal {
  final int base, overtime, allowances, accommodation, travel, other, hours;
  const OfferTotal(this.base, this.overtime, this.allowances,
      this.accommodation, this.travel, this.other, this.hours);
  int get income => base + overtime + allowances;
  int get costs => accommodation + travel + other;
  int get balance => income - costs;
  int get hourly => _round(balance * 100, hours);
}

class WorkOffer {
  final PayBasis basis;
  final Map<F, String> values;
  WorkOffer({this.basis = PayBasis.hourly, Map<F, String> values = const {}})
      : values = Map.unmodifiable(values);
  String operator [](F f) => values[f]?.trim() ?? '';
  List<F> get core => [
        F.country,
        F.method,
        F.hours,
        ...switch (basis) {
          PayBasis.hourly => [F.rate, F.extraHours, F.extraRate],
          PayBasis.weld => [F.weldCount, F.weldRate],
          PayBasis.di => [F.diCount, F.diRate],
        }
      ];
  static const extras = [
    F.days,
    F.allowance,
    F.nights,
    F.lodging,
    F.travel,
    F.other
  ];
  Iterable<F> get active => [...core, ...extras];
  int? amount(F f) => offerAmount(this[f], count: f.count);
  String? issue(F f, bool english) {
    if (!active.contains(f) || f.text) return null;
    final n = amount(f);
    if (n == null) {
      return f.count
          ? (english ? 'Use whole numbers.' : 'Wpisz liczbę całkowitą.')
          : (english
              ? 'Use up to two decimal places.'
              : 'Wpisz maksymalnie dwa miejsca po przecinku.');
    }
    final max = switch (f) {
      F.hours || F.extraHours => 100000,
      F.days || F.nights => 36600,
      F.weldCount || F.diCount => 10000000,
      _ => 99999999
    };
    if (n > max) {
      return english ? 'Maximum ${max ~/ 100}' : 'Maksymalnie ${max ~/ 100}';
    }
    if (n != 0) return null;
    final partner = switch (f) {
      F.days => F.allowance,
      F.allowance => F.days,
      F.nights => F.lodging,
      F.lodging => F.nights,
      F.extraRate => F.extraHours,
      F.extraHours => F.extraRate,
      _ => null
    };
    if (partner == null ? core.contains(f) : (amount(partner) ?? 0) > 0) {
      return english
          ? 'Enter a value above zero.'
          : 'Wpisz wartość większą od zera.';
    }
    return null;
  }

  OfferTotal? get total {
    if (active.any((f) => issue(f, true) != null)) return null;
    int n(F f) => amount(f)!;
    int line(F quantity, F price) => _round(n(quantity) * n(price), 100);
    final hourly = basis == PayBasis.hourly;
    return OfferTotal(
        switch (basis) {
          PayBasis.hourly => line(F.hours, F.rate),
          PayBasis.weld => line(F.weldCount, F.weldRate),
          PayBasis.di => line(F.diCount, F.diRate),
        },
        hourly ? line(F.extraHours, F.extraRate) : 0,
        line(F.days, F.allowance),
        line(F.nights, F.lodging),
        n(F.travel),
        n(F.other),
        n(F.hours) + (hourly ? n(F.extraHours) : 0));
  }

  Map<String, dynamic> toJson() => {
        'basis': basis.name,
        'values': {
          for (final f in active)
            if (this[f].isNotEmpty) f.name: this[f]
        }
      };
  factory WorkOffer.fromJson(Map<String, dynamic> raw) {
    final offer = WorkOffer(
        basis: PayBasis.values.byName(raw['basis'] as String),
        values: (raw['values'] as Map<String, dynamic>)
            .map((k, v) => MapEntry(F.values.byName(k), v as String)));
    if (offer.values.entries.any(
            (e) => !offer.active.contains(e.key) || e.value.length > 120) ||
        offer.total == null) {
      throw const FormatException('Invalid saved offer');
    }
    return offer;
  }
}

class OfferPair {
  final WorkOffer a, b;
  final String currency;
  final OfferPeriod period;
  const OfferPair(this.a, this.b, this.currency, this.period);
  String encode() {
    if (a.total == null ||
        b.total == null ||
        !offerCurrencies.contains(currency)) {
      throw const FormatException('Invalid comparison');
    }
    return jsonEncode(
        {'v': 1, 'a': a, 'b': b, 'currency': currency, 'period': period.name});
  }

  factory OfferPair.decode(String raw) {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    if (m['v'] != 1 || !offerCurrencies.contains(m['currency'])) {
      throw const FormatException('Unknown comparison');
    }
    return OfferPair(WorkOffer.fromJson(m['a']), WorkOffer.fromJson(m['b']),
        m['currency'], OfferPeriod.values.byName(m['period']));
  }
}

String periodName(OfferPeriod p, bool en) => switch (p) {
      OfferPeriod.week => en ? 'Week' : 'Tydzień',
      OfferPeriod.month => en ? 'Month' : 'Miesiąc',
      OfferPeriod.rotation => en ? 'Rotation' : 'Rotacja'
    };
String basisName(PayBasis b, bool en) => switch (b) {
      PayBasis.hourly => en ? 'Hourly' : 'Godzinowo',
      PayBasis.weld => en ? 'Per weld' : 'Za spoinę',
      PayBasis.di => en ? 'Per DI' : 'Za DI'
    };
String offerNote(bool en) => en
    ? 'After entered costs. Taxes and contributions are not calculated.'
    : 'Po podanych kosztach. Bez wyliczania podatków i składek.';
typedef OfferRow = ({String label, int a, int b});
List<OfferRow> offerRows(OfferPair pair, bool en) {
  final a = pair.a.total!, b = pair.b.total!;
  OfferRow row(String pl, String eng, int x, int y) =>
      (label: en ? eng : pl, a: x, b: y);
  return [
    row('Po kosztach', 'After costs', a.balance, b.balance),
    row('Za godzinę po kosztach', 'Per hour after costs', a.hourly, b.hourly),
    row('Czas pracy (h)', 'Hours worked', a.hours, b.hours),
    row('Podstawa', 'Base pay', a.base, b.base),
    row('Nadgodziny', 'Overtime pay', a.overtime, b.overtime),
    row('Diety', 'Allowances', a.allowances, b.allowances),
    row('Razem przed kosztami', 'Before costs', a.income, b.income),
    row('Noclegi', 'Accommodation', a.accommodation, b.accommodation),
    row('Przejazdy', 'Travel', a.travel, b.travel),
    row('Inne koszty', 'Other costs', a.other, b.other),
    row('Suma kosztów', 'Total costs', a.costs, b.costs),
  ];
}

// User labels are plain text. Keep formula markers out of spreadsheet cells.
String offerCsv(OfferPair pair, bool en) {
  String text(String raw) {
    var s = raw.replaceAll(RegExp(r'[\x00-\x1f\uFEFF]'), ' ').trim();
    if (RegExp(r'^[=+@\-]').hasMatch(s)) s = "'$s";
    return '"${s.replaceAll('"', '""')}"';
  }

  final rows = <String>[];
  void add(String label, String left, String right) =>
      rows.add([text(label), text(left), text(right)].join(';'));
  add('${periodName(pair.period, en)} · ${pair.currency}',
      en ? 'Offer A' : 'Oferta A', en ? 'Offer B' : 'Oferta B');
  for (final r in offerRows(pair, en)) {
    rows.add('${text(r.label)};${offerMoney(r.a, en)};${offerMoney(r.b, en)}');
  }
  add(offerNote(en), '', '');
  add(en ? 'Basis' : 'Rozliczenie', basisName(pair.a.basis, en),
      basisName(pair.b.basis, en));
  for (final f in F.values) {
    String value(WorkOffer o) => !o.active.contains(f) ? '' : o[f];
    final label = f == F.hours
        ? (en
            ? 'Regular hours or piecework time'
            : 'Godziny zwykłe lub czas akordu')
        : f.label(en, PayBasis.hourly);
    if (value(pair.a).isNotEmpty || value(pair.b).isNotEmpty) {
      add(label, value(pair.a), value(pair.b));
    }
  }
  return '\uFEFF${rows.join('\r\n')}\r\n';
}
