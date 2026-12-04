import '../../utils/decimal_math.dart';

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

int _roundedProduct(num a, num b, int decimalShift) {
  if (a == 0 || b == 0) return 0;
  final (left, leftScale) = decimalComponents(a);
  final (right, rightScale) = decimalComponents(b);
  final product = left * right;
  final exponent = decimalShift - leftScale - rightScale;
  if (exponent >= 0) return (product * BigInt.from(10).pow(exponent)).toInt();
  final divisor = BigInt.from(10).pow(-exponent);
  final absolute = product.abs();
  final rounded = (absolute + (divisor ~/ BigInt.two)) ~/ divisor;
  return (product.isNegative ? -rounded : rounded).toInt();
}
