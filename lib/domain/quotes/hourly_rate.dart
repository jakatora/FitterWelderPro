/// „Ile muszę brać za godzinę?" — minimalna stawka netto (bez VAT), która
/// pokrywa koszty firmy, podatek i daje zakładany dochód na rękę.
///
/// Model (miesięcznie, średnio w roku):
///   godziny fakturowane H = dni · h/dzień · wykorzystanie · (52 − tyg. wolne)/52
///   koszty stałe C = suma pozycji (ZUS, zdrowotna, księgowość, auto,
///                    sprzęt, ubezpieczenie…)
///   podatek od DOCHODU (skala / liniowy), stopa r:
///       na rękę = (P − C)·(1 − r)  →  P = C + N / (1 − r)
///   podatek od PRZYCHODU (ryczałt), stopa r:
///       na rękę = P − C − r·P      →  P = (N + C) / (1 − r)
///   stawka = P / H, plus rezerwa na ryzyko (przestoje, poprawki, zatory
///   płatnicze) w %.
///
/// To przybliżenie: składka zdrowotna zależy od dochodu i formy
/// opodatkowania, ulgi i progi skali są pominięte — kwoty ZUS i stopę
/// podatku wpisuje użytkownik (z księgowym). Aplikacja nie zawiera stawek
/// ustawowych, bo zmieniają się co rok.
///
/// Czysty Dart.
library;

import '../../utils/decimal_math.dart' show decimalComponents;
import 'weld_quote.dart' show QuoteRates;

enum TaxBase {
  /// Skala / podatek liniowy — podatek od dochodu (przychód − koszty).
  income('INCOME'),

  /// Ryczałt — podatek od przychodu.
  revenue('REVENUE');

  const TaxBase(this.code);
  final String code;

  static TaxBase fromCode(String? c) => c == revenue.code ? revenue : income;
}

/// Pozycja kosztów stałych (miesięcznie, netto).
class FixedCost {
  final String labelPl;
  final String labelEn;
  final double monthly;

  const FixedCost(this.labelPl, this.labelEn, this.monthly);

  FixedCost withAmount(double v) => FixedCost(labelPl, labelEn, v);
}

class HourlyRateInput {
  /// Na rękę miesięcznie, zł.
  final double netIncome;
  final List<FixedCost> costs;
  final TaxBase taxBase;

  /// Stopa podatku, % (np. 12, 19, 8,5).
  final double taxPct;
  final double workDaysPerMonth;
  final double hoursPerDay;

  /// Jaka część godzin pracy jest fakturowana (dojazdy, przestoje, papiery,
  /// szukanie zleceń — nie), %.
  final double utilizationPct;

  /// Tygodnie bez zarobku w roku (urlop, choroba, święta, przerwy między
  /// zleceniami).
  final double weeksOff;

  /// Rezerwa na ryzyko, % od stawki.
  final double reservePct;

  const HourlyRateInput({
    this.netIncome = 9000,
    this.costs = kDefaultFixedCosts,
    this.taxBase = TaxBase.income,
    this.taxPct = 19,
    this.workDaysPerMonth = 21,
    this.hoursPerDay = 8,
    this.utilizationPct = 75,
    this.weeksOff = 6,
    this.reservePct = 10,
  });

  HourlyRateInput copyWith({
    double? netIncome,
    List<FixedCost>? costs,
    TaxBase? taxBase,
    double? taxPct,
    double? workDaysPerMonth,
    double? hoursPerDay,
    double? utilizationPct,
    double? weeksOff,
    double? reservePct,
  }) =>
      HourlyRateInput(
        netIncome: netIncome ?? this.netIncome,
        costs: costs ?? this.costs,
        taxBase: taxBase ?? this.taxBase,
        taxPct: taxPct ?? this.taxPct,
        workDaysPerMonth: workDaysPerMonth ?? this.workDaysPerMonth,
        hoursPerDay: hoursPerDay ?? this.hoursPerDay,
        utilizationPct: utilizationPct ?? this.utilizationPct,
        weeksOff: weeksOff ?? this.weeksOff,
        reservePct: reservePct ?? this.reservePct,
      );

  Map<String, Object?> toJson() => {
        'net': netIncome,
        'costs': [for (final c in costs) c.monthly],
        'tax': taxBase.code,
        'taxPct': taxPct,
        'days': workDaysPerMonth,
        'hours': hoursPerDay,
        'util': utilizationPct,
        'off': weeksOff,
        'reserve': reservePct,
      };

  static HourlyRateInput fromJson(Object? raw) {
    const d = HourlyRateInput();
    if (raw is! Map) return d;
    double n(String k, double f) {
      final v = raw[k];
      return v is num && v.isFinite ? v.toDouble() : f;
    }

    final amounts = raw['costs'];
    final costs = [
      for (var i = 0; i < kDefaultFixedCosts.length; i++)
        kDefaultFixedCosts[i].withAmount(
          amounts is List &&
                  i < amounts.length &&
                  amounts[i] is num &&
                  (amounts[i] as num).isFinite
              ? (amounts[i] as num).toDouble()
              : kDefaultFixedCosts[i].monthly,
        ),
    ];
    return HourlyRateInput(
      netIncome: n('net', d.netIncome),
      costs: costs,
      taxBase: TaxBase.fromCode(raw['tax'] as String?),
      taxPct: n('taxPct', d.taxPct),
      workDaysPerMonth: n('days', d.workDaysPerMonth),
      hoursPerDay: n('hours', d.hoursPerDay),
      utilizationPct: n('util', d.utilizationPct),
      weeksOff: n('off', d.weeksOff),
      reservePct: n('reserve', d.reservePct),
    );
  }
}

/// Pozycje kosztów — kwoty startowe 0 tam, gdzie nie da się zgadnąć
/// (ZUS zależy od ulg i roku: wpisz swój).
const List<FixedCost> kDefaultFixedCosts = [
  FixedCost('ZUS społeczny', 'Social insurance (ZUS)', 0),
  FixedCost('Składka zdrowotna', 'Health contribution', 0),
  FixedCost('Księgowość', 'Accounting', 250),
  FixedCost('Auto (rata, paliwo, serwis)', 'Van (lease, fuel, service)', 1500),
  FixedCost('Sprzęt (spawarka, szlifierki — odłożyć na wymianę)',
      'Equipment (welder, grinders — savings for replacement)', 400),
  FixedCost('Telefon, internet', 'Phone, internet', 100),
  FixedCost('Ubezpieczenie OC', 'Liability insurance', 100),
  FixedCost('BHP, odzież, szkolenia, uprawnienia',
      'PPE, clothing, training, certificates', 200),
  FixedCost('Inne', 'Other', 0),
];

class HourlyRateResult {
  /// Godziny fakturowane w miesiącu (średnio).
  final double billableHours;
  final double fixedCosts;

  /// Wymagany przychód netto miesięcznie.
  final double requiredRevenue;
  final double tax;

  /// Stawka bez rezerwy i z rezerwą, zł/h netto.
  final double breakEvenRate;
  final double recommendedRate;

  /// Stawka do wyceny zaokrąglona w górę do 50 gr.
  final double quoteRate;
  final double availableHours;

  /// `null` = da się policzyć; inaczej powód.
  final HourlyRateProblem? problem;

  const HourlyRateResult({
    required this.billableHours,
    required this.fixedCosts,
    required this.requiredRevenue,
    required this.tax,
    required this.breakEvenRate,
    required this.recommendedRate,
    this.quoteRate = 0,
    this.availableHours = 0,
    this.problem,
    this.hoursPerDay = 8,
  });

  /// Godzin w dniu pracy (z danych wejściowych) — do dniówki.
  final double hoursPerDay;

  double get dayRate => recommendedRate * hoursPerDay;
}

enum HourlyRateProblem {
  noHours,
  taxTooHigh,
  negative,
  outOfRange,
  rateTooHigh
}

/// Keep decimal inputs exact until rounding to the next half-zloty.
/// For example 100 × 1.10 as a double may be 110.00000000000001.
class _Ratio {
  final BigInt n, d;
  _Ratio._(this.n, this.d);
  factory _Ratio(BigInt n, BigInt d) {
    final common = n.gcd(d);
    return _Ratio._(n ~/ common, d ~/ common);
  }

  factory _Ratio.of(num value) {
    final (c, scale) = decimalComponents(value);
    final ten = BigInt.from(10);
    return scale < 0
        ? _Ratio(c * ten.pow(-scale), BigInt.one)
        : _Ratio(c, ten.pow(scale));
  }

  _Ratio operator +(_Ratio other) =>
      _Ratio(n * other.d + other.n * d, d * other.d);
  _Ratio operator -(_Ratio other) =>
      _Ratio(n * other.d - other.n * d, d * other.d);
  _Ratio operator *(_Ratio other) => _Ratio(n * other.n, d * other.d);
  _Ratio operator /(_Ratio other) => _Ratio(n * other.d, d * other.n);
  double get value => n / d;
  double get nextHalf =>
      ((n * BigInt.two + d - BigInt.one) ~/ d).toDouble() / 2;
}

HourlyRateResult computeHourlyRate(HourlyRateInput i) {
  var fixed = 0.0, hours = 0.0;
  HourlyRateResult fail(HourlyRateProblem p) => HourlyRateResult(
        billableHours: hours.isFinite && hours > 0 ? hours : 0,
        fixedCosts: fixed,
        requiredRevenue: 0,
        tax: 0,
        breakEvenRate: 0,
        recommendedRate: 0,
        problem: p,
        hoursPerDay: i.hoursPerDay.isFinite ? i.hoursPerDay : 0,
      );

  final money = [i.netIncome, for (final cost in i.costs) cost.monthly];
  final values = [
    ...money,
    i.workDaysPerMonth,
    i.hoursPerDay,
    i.utilizationPct,
    i.weeksOff,
    i.taxPct,
    i.reservePct
  ];
  if (values.any((v) => !v.isFinite)) return fail(HourlyRateProblem.outOfRange);
  if (values.any((v) => v < 0)) return fail(HourlyRateProblem.negative);
  if (money.any((v) => v > QuoteRates.maxUnitRate) ||
      i.workDaysPerMonth > 31 ||
      i.hoursPerDay > 24 ||
      i.utilizationPct > 100 ||
      i.weeksOff > 52 ||
      i.reservePct > 200) {
    return fail(HourlyRateProblem.outOfRange);
  }

  final number = _Ratio.of;
  final hundred = number(100);
  final weeks = number(52);
  final costs = i.costs.fold(number(0), (sum, c) => sum + number(c.monthly));
  fixed = costs.value;
  final capacity = number(i.workDaysPerMonth) *
      number(i.hoursPerDay) *
      (weeks - number(i.weeksOff)) /
      weeks;
  final billable = capacity * number(i.utilizationPct) / hundred;
  hours = billable.value;
  if (!fixed.isFinite || !hours.isFinite) {
    fixed = 0;
    return fail(HourlyRateProblem.outOfRange);
  }
  if (!(hours > 0)) return fail(HourlyRateProblem.noHours);
  if (i.taxPct >= 100) return fail(HourlyRateProblem.taxTooHigh);

  final kept = (hundred - number(i.taxPct)) / hundred;
  final target = number(i.netIncome);
  final revenue = switch (i.taxBase) {
    TaxBase.income => costs + target / kept,
    TaxBase.revenue => (target + costs) / kept,
  };
  final tax = revenue - costs - target;
  final base = revenue / billable;
  final rate = base * (hundred + number(i.reservePct)) / hundred;
  final quote = rate.nextHalf;
  if (quote > QuoteRates.maxUnitRate) {
    return fail(HourlyRateProblem.rateTooHigh);
  }
  if (![revenue.value, tax.value, base.value, rate.value, capacity.value]
      .every((v) => v.isFinite)) {
    return fail(HourlyRateProblem.outOfRange);
  }
  return HourlyRateResult(
    billableHours: hours,
    availableHours: capacity.value,
    fixedCosts: fixed,
    requiredRevenue: revenue.value,
    tax: tax.value,
    breakEvenRate: base.value,
    recommendedRate: rate.value,
    quoteRate: quote,
    hoursPerDay: i.hoursPerDay,
  );
}
