import '../../utils/decimal_math.dart';

/// An unrepresentable price cannot be displayed or persisted as an
/// approximate or negative amount. SQLite stores whole signed 64-bit cents.
class QuoteAmountOverflow implements Exception {
  const QuoteAmountOverflow();
}

final _maxCents = BigInt.parse('9223372036854775807');

int _checkedInt(BigInt amount) {
  if (amount.abs() > _maxCents) throw const QuoteAmountOverflow();
  final value = amount.toInt();
  if (BigInt.from(value) != amount) throw const QuoteAmountOverflow();
  return value;
}

int addQuoteCents(int a, int b) => _checkedInt(BigInt.from(a) + BigInt.from(b));

int _legacyRound(double value, bool checked) {
  if (checked) {
    if (!value.isFinite) throw const QuoteAmountOverflow();
    return _checkedInt(BigInt.from(value.roundToDouble()));
  }
  return value.round();
}

/// Reguła zapisana z ofertą, aby ponowne otwarcie starszego dokumentu
/// zachowało jego cenę. Nowe oferty zaokrąglają dziesiętne połowy od zera.
enum QuoteRounding {
  legacy,
  decimal,
  decimalMinutes;

  int cost(double quantity, double unitPrice, {bool checked = false}) {
    if (!quantity.isFinite || !unitPrice.isFinite) {
      if (checked) throw const QuoteAmountOverflow();
      return 0;
    }
    if (this == legacy) {
      final zl = quantity * unitPrice;
      return checked || zl.isFinite ? _legacyRound(zl * 100, checked) : 0;
    }
    return _roundedProduct(quantity, unitPrice, 2, checked);
  }

  int percent(int grosze, double percentage, {bool checked = false}) {
    if (!percentage.isFinite) {
      if (checked) throw const QuoteAmountOverflow();
      return 0;
    }
    if (this == legacy) {
      return _legacyRound(grosze * percentage / 100, checked);
    }
    return _roundedProduct(grosze, percentage, -2, checked);
  }
}

int _roundedProduct(num a, num b, int decimalShift, bool checked) {
  int result(BigInt value) => checked ? _checkedInt(value) : value.toInt();
  if (a == 0 || b == 0) return 0;
  final (left, leftScale) = decimalComponents(a);
  final (right, rightScale) = decimalComponents(b);
  final product = left * right;
  final exponent = decimalShift - leftScale - rightScale;
  if (exponent >= 0) return result(product * BigInt.from(10).pow(exponent));
  final divisor = BigInt.from(10).pow(-exponent);
  final absolute = product.abs();
  final rounded = (absolute + (divisor ~/ BigInt.two)) ~/ divisor;
  return result(product.isNegative ? -rounded : rounded);
}

/// Sum preparation terms as decimals, then convert minutes to hours only
/// inside the final division. A decimal hour approximation can lose a cent.
int preparationCents(
    Iterable<List<num>> terms, double site, double hourlyRate) {
  if (!site.isFinite || !hourlyRate.isFinite) throw const QuoteAmountOverflow();
  var sum = BigInt.zero;
  var scale = 0;
  final ten = BigInt.from(10);
  for (final factors in terms) {
    var product = BigInt.one;
    var places = 0;
    for (final factor in factors) {
      if (!factor.isFinite) throw const QuoteAmountOverflow();
      final (coefficient, decimals) = decimalComponents(factor);
      product *= coefficient;
      places += decimals;
    }
    if (places > scale) {
      sum *= ten.pow(places - scale);
      scale = places;
    }
    sum += product * ten.pow(scale - places);
  }
  final (multiplier, siteScale) = decimalComponents(site);
  final (price, priceScale) = decimalComponents(hourlyRate);
  final cents = sum * multiplier * price * BigInt.from(100);
  final exponent = scale + siteScale + priceScale;
  final numerator = exponent < 0 ? cents * ten.pow(-exponent) : cents;
  final denominator =
      BigInt.from(60) * (exponent > 0 ? ten.pow(exponent) : BigInt.one);
  final rounded = (numerator.abs() + denominator ~/ BigInt.two) ~/ denominator;
  return _checkedInt(numerator.isNegative ? -rounded : rounded);
}
