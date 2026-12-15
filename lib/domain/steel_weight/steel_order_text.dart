/// Lista materiałowa jako zwykły tekst — do wysłania hurtowni / szefowi
/// (Share.share). Czysty Dart.
library;

import '../quotes/quote_calculator.dart' show formatPln;
import 'steel_sections.dart';
import 'steel_weight.dart';

String steelOrderText(SteelOrder order,
    {bool english = false, DateTime? date}) {
  String tr(String pl, String en) => english ? en : pl;
  String kg(double v) => fmtKg(v, english: english);
  String num(double v, int d) => fmtNum(v, decimals: d, english: english);
  String len(double m) =>
      '${fmtSteelLength(m, english: english, minimum: 0)} m';
  String pcs(int n) => '$n ${tr('szt.', n == 1 ? 'pc' : 'pcs')}';
  final pct = fmtSteelRate(order.wastePct, english: english, minimum: 0);

  final s = summarizeOrder(order, english: english);
  final b = StringBuffer()
    ..writeln(tr('Lista materiałowa — stal', 'Material list — steel'));
  if (date != null) {
    String two(int v) => v.toString().padLeft(2, '0');
    b.writeln('${date.year}-${two(date.month)}-${two(date.day)}');
  }
  b.writeln();

  final items = order.items.where((i) => i.isValid).toList();
  for (final (n, item) in items.indexed) {
    final name = item.label(english: english);
    if (item.shape == SteelShape.plate) {
      b.writeln('${n + 1}. $name — ${pcs(item.count)} = '
          '${num(item.plateAreaM2, 2)} m² · '
          '${num(item.kgPerM2, 1)} kg/m² · ${kg(item.totalKg)} kg');
    } else {
      b.writeln('${n + 1}. $name — ${item.count} × '
          '${fmtDim(item.lengthMm, english: english)} mm = ${len(item.totalLengthM)} · '
          '${num(item.kgPerM, 2)} kg/m · ${kg(item.totalKg)} kg');
    }
    final rate = item.unitPrice ?? order.pricePerKg;
    final cost = itemCostGrosze(item, order.pricePerKg);
    if (rate != null && cost != null) {
      final unit = item.unitPrice != null && item.priceUnit == PriceUnit.perM
          ? 'zł/m'
          : 'zł/kg';
      b.writeln(
          '   ${tr('cena', 'price')}: ${fmtSteelRate(rate, english: english)} $unit · ${tr('koszt', 'cost')}: ${formatPln(cost, english: english)}');
    } else if (s.netGrosze != null) {
      b.writeln(tr('   Brak ceny', '   Unpriced'));
    }
  }
  if (items.isEmpty) b.writeln(tr('(lista pusta)', '(empty list)'));

  if (s.groups.isNotEmpty) {
    b
      ..writeln()
      ..writeln(tr('Razem wg profili:', 'Totals by section:'));
    for (final g in s.groups) {
      final amount = g.shape == SteelShape.plate
          ? '${pcs(g.pieces)} (${num(g.areaM2, 2)} m²)'
          : '${len(g.lengthM)} (${pcs(g.pieces)})';
      b.writeln('• ${g.label} — $amount — ${kg(g.kg)} kg');
    }
  }

  b
    ..writeln()
    ..writeln('${tr('Masa netto', 'Net mass')}: ${kg(s.netKg)} kg');
  if (s.totalLengthM > 0) {
    b.writeln(
        '${tr('Długość łączna bez blach', 'Length excluding plates')}: ${len(s.totalLengthM)}');
  }
  if (s.wasteKg > 0) {
    b
      ..writeln('${tr('Zapas', 'Allowance')} $pct %: '
          '+${kg(s.wasteKg)} kg')
      ..writeln('${tr('Do zamówienia', 'To order')}: ${kg(s.orderKg)} kg');
  }
  if (s.paintM2 > 0) {
    b.writeln('${tr('Malowanie', 'Painting')}: ${num(s.paintM2, 1)} m²');
  }
  if (s.netGrosze != null) {
    final price = order.pricePerKg;
    final at = price == null || items.any((i) => i.unitPrice != null)
        ? ''
        : ' (${fmtSteelRate(price, english: english)} zł/kg)';
    final partial = s.unpricedItems > 0;
    final label = partial
        ? tr('Koszt częściowy', 'Partial cost')
        : tr('Koszt netto', 'Net cost');
    b.writeln('$label$at: ${formatPln(s.netGrosze!, english: english)}');
    if (s.wasteKg > 0) {
      final withWaste = partial
          ? tr('Wycenione pozycje z zapasem', 'Priced items with allowance')
          : tr('Z zapasem', 'With allowance');
      b.writeln('$withWaste $pct %: '
          '${formatPln(s.orderGrosze!, english: english)}');
    }
    if (s.unpricedItems > 0) {
      b.writeln(tr('(pozycje bez ceny: ${s.unpricedItems} — poza kosztem)',
          '(items without a price: ${s.unpricedItems} — not in the cost)'));
    }
  }
  b
    ..writeln()
    ..write(tr(
        'Masy nominalne: kształtowniki z tablic EN 10365 / EN 10056-1, '
            'profile zamknięte wzorem EN 10219-2, reszta z wymiarów '
            'i gęstości wybranego materiału. Sprawdź tolerancje wyrobu.',
        'Nominal masses: sections from EN 10365 / EN 10056-1 tables, '
            'hollow sections by the EN 10219-2 formula, the rest from '
            'dimensions and selected material density. Check product tolerances.'));
  return b.toString();
}

/// Compact spoken/chat summary, using exactly the native order calculations.
String steelOrderSummaryText(SteelOrder order, {bool english = false}) {
  String tr(String pl, String en) => english ? en : pl;
  final s = summarizeOrder(order, english: english);
  if (order.items.isEmpty) {
    return tr(
        'Zapisana lista stali jest pusta.', 'The saved steel list is empty.');
  }
  final pieces = order.items.fold<int>(0, (total, item) => total + item.count);
  final b = StringBuffer(tr('Zapisana lista stali', 'Saved steel list'))
    ..write(
        ': ${order.items.length} ${tr('poz.', 'rows')}, $pieces ${tr('szt.', 'pieces')}. ')
    ..write(
        '${tr('Masa netto', 'Net mass')}: ${fmtKg(s.netKg, english: english)} kg. ')
    ..write(
        '${tr('Zapas', 'Allowance')}: ${fmtSteelRate(order.wastePct, english: english)} %. ')
    ..write(
        '${tr('Do zamówienia', 'To order')}: ${fmtKg(s.orderKg, english: english)} kg.');
  if (s.netGrosze == null) {
    b.write(tr(' Brak cen — koszt nie jest określony.',
        ' No prices — cost is unspecified.'));
  } else {
    b.write(
        ' ${tr('Koszt netto wycenionych pozycji', 'Net cost of priced items')}: ${formatPln(s.netGrosze!, english: english)}. ');
    b.write(
        '${tr('Koszt z zapasem', 'Cost with allowance')}: ${formatPln(s.orderGrosze!, english: english)}.');
  }
  if (s.unpricedItems > 0) {
    b.write(
        ' ${tr('Pozycje bez ceny', 'Items without a price')}: ${s.unpricedItems} — ${tr('poza kosztem', 'excluded from cost')}.');
  }
  return b.toString();
}
