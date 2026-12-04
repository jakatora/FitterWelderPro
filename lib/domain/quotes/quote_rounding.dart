/// Reguła zapisana z ofertą, aby ponowne otwarcie starszego dokumentu
/// zachowało jego cenę. Nowe oferty zaokrąglają dziesiętne połowy od zera.
enum QuoteRounding {
  legacy,
  decimal;

  int cost(double quantity, double unitPrice) {
    if (!quantity.isFinite || !unitPrice.isFinite) return 0;
    if (this == legacy) {
      final zl = quantity * unitPrice;
      return zl.isFinite ? (zl * 100).round() : 0;
    }
    return _roundedProduct(quantity, unitPrice, 2);
  }

  int percent(int grosze, double percentage) {
    if (!percentage.isFinite) return 0;
    if (this == legacy) return (grosze * percentage / 100).round();
    return _roundedProduct(grosze, percentage, -2);
  }
}

// Odczyt najkrótszego zapisu dziesiętnego zachowuje zarówno 1.005,
// jak i 1.004999999999. Dodanie epsilon zmieniłoby drugą wartość.
(BigInt, int) _decimal(num value) {
  final parts = value.toString().toLowerCase().split('e');
  final digits = parts.first;
  final point = digits.indexOf('.');
  final fractionDigits = point < 0 ? 0 : digits.length - point - 1;
  final exponent = parts.length == 1 ? 0 : int.parse(parts.last);
  return (BigInt.parse(digits.replaceAll('.', '')), exponent - fractionDigits);
}

int _roundedProduct(num a, num b, int decimalShift) {
  if (a == 0 || b == 0) return 0;
  final (left, leftExponent) = _decimal(a);
  final (right, rightExponent) = _decimal(b);
  final product = left * right;
  final exponent = leftExponent + rightExponent + decimalShift;
  if (exponent >= 0) return (product * BigInt.from(10).pow(exponent)).toInt();
  final divisor = BigInt.from(10).pow(-exponent);
  final absolute = product.abs();
  final rounded = (absolute + (divisor ~/ BigInt.two)) ~/ divisor;
  return (product.isNegative ? -rounded : rounded).toInt();
}
