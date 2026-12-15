/// Lista zakupów do wyceny: ile opakowań spoiwa i ile butli gazu kupić
/// na zlecenie — wyliczone zużycie + zapas, zaokrąglone W GÓRĘ do pełnych
/// opakowań (pół paczki elektrod się nie kupi).
///
/// Czysty Dart.
library;

import 'quote_calculator.dart';
import 'quote_process.dart';
import 'weld_quote.dart';

enum ShoppingKind { filler, argon, mix, purge, flux }

class ShoppingItem {
  final ShoppingKind kind;

  /// Proces (tylko dla spoiwa).
  final QuoteProcess? process;

  /// Wyliczone zużycie (kg albo m³).
  final double needed;

  /// Zużycie z zapasem.
  final double withReserve;

  /// Wielkość opakowania (kg albo m³ w butli).
  final double packSize;

  /// Liczba opakowań / butli do kupienia.
  final int packs;

  const ShoppingItem({
    required this.kind,
    this.process,
    required this.needed,
    required this.withReserve,
    required this.packSize,
    required this.packs,
  });

  bool get inKg => kind == ShoppingKind.filler || kind == ShoppingKind.flux;
}

/// Worek topnika SAW, kg.
const double kFluxBagKg = 25;

/// The same boundary applies to bare consumption and the order with reserve.
/// Zero signals invalid data, never a valid order for a positive amount.
int shoppingPackCount(double amount, double pack) {
  if (!amount.isFinite || amount <= 0 || !pack.isFinite || pack <= 0) return 0;
  final ratio = amount / pack;
  if (!ratio.isFinite || ratio > 9007199254740991) return 0;
  if (ratio <= 1) return 1;
  // Only ignore floating point noise at a full pack, not small shortages.
  final whole = ratio.roundToDouble();
  const tolerance = 4 * 2.220446049250313e-16;
  return (ratio - whole).abs() <= tolerance * ratio
      ? whole.toInt()
      : ratio.ceil();
}

String shoppingAmount(double value, {required bool en}) {
  if (value > 0 && value < 0.001) return en ? '<0.001' : '<0,001';
  return formatQty(value, decimals: 3, english: en);
}

double shoppingReserve(QuoteRates rates) =>
    rates.stockReservePct.clamp(0, 500).toDouble();

List<ShoppingItem> shoppingList(QuoteResult r, QuoteRates rates) {
  final k = 1 + shoppingReserve(rates) / 100;
  final cyl = rates.cylinderM3 > 0 ? rates.cylinderM3 : 10.0;
  final out = <ShoppingItem>[];
  for (final p in QuoteProcess.values) {
    final u = r.byProcess[p];
    if (u == null || u.fillerKg <= 0) continue;
    final pack = rates.packKgOf(p);
    final need = u.fillerKg * k;
    out.add(ShoppingItem(
      kind: ShoppingKind.filler,
      process: p,
      needed: u.fillerKg,
      withReserve: need,
      packSize: pack,
      packs: shoppingPackCount(need, pack),
    ));
  }
  void gas(ShoppingKind kind, double m3) {
    if (m3 <= 0) return;
    out.add(ShoppingItem(
      kind: kind,
      needed: m3,
      withReserve: m3 * k,
      packSize: cyl,
      packs: shoppingPackCount(m3 * k, cyl),
    ));
  }

  gas(ShoppingKind.argon, r.shieldGasM3(QuoteGasKind.argon));
  gas(ShoppingKind.mix, r.shieldGasM3(QuoteGasKind.mix));
  gas(ShoppingKind.purge, r.purgeM3);
  if (r.fluxKg > 0) {
    out.add(ShoppingItem(
      kind: ShoppingKind.flux,
      needed: r.fluxKg,
      withReserve: r.fluxKg * k,
      packSize: kFluxBagKg,
      packs: shoppingPackCount(r.fluxKg * k, kFluxBagKg),
    ));
  }
  return out;
}

String shoppingItemLabel(ShoppingItem i, {required bool en}) =>
    switch (i.kind) {
      ShoppingKind.filler =>
        en ? 'Filler ${i.process!.label}' : 'Spoiwo ${i.process!.label}',
      ShoppingKind.argon => en ? 'Argon (shielding)' : 'Argon (osłona)',
      ShoppingKind.mix => en ? 'Gas mix M21 / CO₂' : 'Mieszanka M21 / CO₂',
      ShoppingKind.purge => en ? 'Purge gas' : 'Gaz formujący',
      ShoppingKind.flux => en ? 'SAW flux' : 'Topnik SAW',
    };

String shoppingItemQty(ShoppingItem i, {required bool en}) {
  if (i.packs <= 0) {
    return i.inKg
        ? (en ? 'Check pack size' : 'Sprawdź masę paczki')
        : (en ? 'Check cylinder size' : 'Sprawdź pojemność butli');
  }
  final size = formatQuoteInput(i.packSize, en: en);
  final pack = i.inKg ? '$size kg' : (en ? 'cyl. $size m³' : 'butla $size m³');
  return '${i.packs} × $pack';
}

String shoppingItemUsage(ShoppingItem item, {required bool en}) {
  final unit = item.inKg ? 'kg' : 'm³';
  final needed = shoppingAmount(item.needed, en: en);
  final reserved = shoppingAmount(item.withReserve, en: en);
  return "${en ? 'needed' : 'potrzeba'} $needed $unit"
      " · ${en ? 'with reserve' : 'z zapasem'} $reserved $unit";
}

/// Tekst do wysłania hurtowni / szefowi.
String buildShoppingText({
  required WeldQuote quote,
  required List<ShoppingItem> items,
  required bool en,
}) {
  final b = StringBuffer();
  final head = [
    en ? 'Shopping list' : 'Lista zakupów',
    if (quote.number.trim().isNotEmpty) quote.number.trim(),
    if (quote.title.trim().isNotEmpty) quote.title.trim(),
  ].join(' — ');
  b.writeln(head);
  b.writeln(en
      ? 'Material: ${quote.material.labelEn}'
      : 'Materiał: ${quote.material.labelPl}');
  if (items.any((i) => i.packs <= 0)) throw StateError('Invalid pack size');
  final reserve = formatQuoteInput(shoppingReserve(quote.rates), en: en);
  b.writeln(en ? 'Reserve: $reserve%' : 'Zapas: $reserve%');
  final omitted = quote.joints.where((j) => !j.isValid).length;
  if (omitted > 0) {
    b.writeln(en
        ? 'Incomplete list. Invalid items omitted: $omitted.'
        : 'Lista niepełna. Pominięte błędne pozycje: $omitted.');
  }
  for (final i in items) {
    b.writeln('• ${shoppingItemLabel(i, en: en)}: ${shoppingItemQty(i, en: en)}'
        ' (${shoppingItemUsage(i, en: en)})');
  }
  return b.toString().trimRight();
}
