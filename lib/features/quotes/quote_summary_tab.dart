// Zakładka „Wynik": cena, rozkład kosztów, zużycie materiałów i mediów,
// wskaźniki (zł/spoinę, zł/DI, zł/m) oraz wysyłka oferty.

import '../../widgets/account_session_popup.dart';
import '../../widgets/local_record_scope.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/quotes/quote_calculator.dart';
import '../../domain/quotes/quote_labels.dart';
import '../../domain/quotes/quote_process.dart';
import '../../domain/quotes/quote_shopping.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../services/quote_export.dart';
import '../../services/quote_settings.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../utils/decimal_math.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../../widgets/field_pair.dart' show FieldRow, FieldPair;
import 'quote_edit_page.dart' show QuoteChanged;
import 'quote_widgets.dart';
import 'quote_cut_status.dart';

class QuoteSummaryTab extends StatelessWidget {
  final WeldQuote quote;
  final QuoteResult result;
  final QuoteSettings settings;
  final QuoteChanged onChanged;

  /// Zmiana od aktualnej wyceny (po powrocie z arkusza udostępniania).
  final void Function(WeldQuote Function(WeldQuote current))? onUpdate;

  /// Zapis przed wysłaniem — oferta w PDF ma być tym, co jest w bazie.
  final Future<void> Function() beforeExport;

  const QuoteSummaryTab({
    super.key,
    required this.quote,
    required this.result,
    required this.settings,
    required this.onChanged,
    required this.beforeExport,
    this.onUpdate,
  });

  /// Wycena pusta albo z pozycjami, które się nie liczą — klient dostałby
  /// cenę bez części zakresu. Pytamy, zanim cokolwiek wyjdzie z telefonu.
  Future<bool> _confirmSend(BuildContext context) async {
    final empty = quote.joints.isEmpty && quote.extras.isEmpty;
    final bad = result.invalidJointCount;
    if (!empty && bad == 0) return true;
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(context.tr(pl: 'Wysłać mimo to?', en: 'Send anyway?')),
        content: Text(empty
            ? context.tr(
                pl: 'Wycena jest pusta — cena wynosi 0 zł.',
                en: 'The quote is empty — the price is 0 zł.')
            : context.tr(
                pl: 'Pozycje z błędem ($bad) nie są liczone i nie trafią na '
                    'ofertę — cena jest bez nich.',
                en: 'Items with errors ($bad) are not counted and will not '
                    'appear on the quote — the price excludes them.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(context.tr(pl: 'Popraw', en: 'Fix it'))),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(context.tr(pl: 'Wyślij', en: 'Send'))),
        ],
      ),
    );
    return ok == true;
  }

  // A share request may outlive a tab, a rate edit or a user session.
  bool _current(BuildContext context, LocalRecordSession session) =>
      context.mounted && session.isCurrent &&
      context.widget is QuoteSummaryTab &&
      identical((context.widget as QuoteSummaryTab).quote, quote);

  Future<bool> _prepare(
      BuildContext context, LocalRecordSession session) async {
    try {
      await beforeExport();
      if (!context.mounted || !_current(context, session)) return false;
      if (!await confirmQuoteCut(context, quote, session)) return false;
      return context.mounted && _current(context, session);
    } catch (_) {
      if (context.mounted && session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie potwierdzono zapisu bieżącej wyceny. Sprawdź dane i ponów eksport.',
                en: 'The current quote could not be saved. Check it and retry the export.'))));
      }
      return false;
    }
  }

  Future<void> _copy(
      BuildContext context, LocalRecordSession session, String text,
      {bool shopping = false}) async {
    if (!context.mounted || !_current(context, session)) return;
    bool ok;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      ok = true;
    } catch (_) {
      ok = false;
    }
    if (!context.mounted || !_current(context, session)) return;
    if (ok) Haptic.copied();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? shopping
                ? context.tr(
                    pl: 'Skopiowano listę zakupów.',
                    en: 'Shopping list copied.')
                : context.tr(
                    pl: 'Skopiowano tekst wyceny.', en: 'Quote text copied.')
            : context.tr(
                pl: 'Nie udało się skopiować tekstu.',
                en: 'Could not copy text.'))));
  }

  void _markSent(ShareResult res) {
    if (res.status != ShareResultStatus.success) return;
    final update = onUpdate;
    if (update != null) {
      update((cur) => identical(cur, quote) && cur.status == QuoteStatus.draft
          ? cur.copyWith(status: QuoteStatus.sent)
          : cur);
    } else if (quote.status == QuoteStatus.draft) {
      onChanged(quote.copyWith(status: QuoteStatus.sent));
    }
  }

  Future<void> _pdf(BuildContext context, {required bool internal}) async {
    final session = LocalRecordSession.capture();
    bool current() => _current(context, session);
    final en = context.language == AppLanguage.en;
    if (!internal && !await _confirmSend(context)) return;
    if (!current()) return;
    if (!context.mounted ||
        !await _prepare(context, session) ||
        !context.mounted) {
      return;
    }
    try {
      final res = await QuoteExport.sharePdf(
          quote: quote,
          settings: settings,
          internal: internal,
          en: en,
          canDeliver: current);
      if (!internal && current()) _markSent(res);
    } catch (_) {
      if (!context.mounted || !current()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się przygotować PDF.',
              en: 'Could not prepare the PDF.'))));
    }
  }

  Future<void> _editPack(BuildContext context, ShoppingItem item) async {
    final p = item.process!;
    final v = await showOwnerBoundDialog<double>(
      context: context,
      builder: (d) => _PackDialog(item: item),
    );
    if (v == null || !context.mounted) return;
    WeldQuote apply(WeldQuote cur) => cur.copyWith(
        rates: cur.rates.copyWith(packKg: {...cur.rates.packKg, p: v}));
    final update = onUpdate;
    if (update != null) {
      update(apply);
    } else {
      onChanged(apply(quote));
    }
  }

  Widget _shoppingSection(
      BuildContext context, List<ShoppingItem> items, bool en) {
    final canOrder = items.every((i) => i.packs > 0);
    final reserve = shoppingReserve(quote.rates);
    final options = {0.0, 10.0, 20.0, 30.0, reserve}.toList()..sort();
    Future<void> deliver({required bool copy, Rect? origin}) async {
      final session = LocalRecordSession.capture();
      if (!canOrder || !await _prepare(context, session) || !context.mounted) {
        return;
      }
      final text = buildShoppingText(quote: quote, items: items, en: en);
      if (copy || kIsWeb) return _copy(context, session, text, shopping: true);
      try {
        await Share.share(text,
            subject: quote.number, sharePositionOrigin: origin);
      } catch (_) {
        if (context.mounted) {
          await _copy(context, session, text, shopping: true);
        }
      }
    }

    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Lista zakupów', en: 'Shopping list'),
      subtitle: context.tr(
          pl: 'Pełne opakowania z zapasem. Dotknij spoiwa, żeby zmienić opakowanie.',
          en: 'Full packs with a reserve. Tap a filler to change the pack size.'),
      children: [
        for (final i in items)
          ListTile(
            key: ValueKey('shop-${i.kind.name}-${i.process?.code ?? ''}'),
            contentPadding: EdgeInsets.zero,
            onTap: i.process == null ? null : () => _editPack(context, i),
            leading: Icon(
              i.kind == ShoppingKind.filler
                  ? Icons.inventory_2_outlined
                  : (i.kind == ShoppingKind.flux
                      ? Icons.grain
                      : Icons.propane_tank_outlined),
              color: context.calcTextSec,
            ),
            title: Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(shoppingItemLabel(i, en: en)),
                  Text(shoppingItemQty(i, en: en),
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: context.calcText,
                          fontSize: 14)),
                ]),
            subtitle: Text(
              shoppingItemUsage(i, en: en),
              style: TextStyle(fontSize: 12, color: context.calcTextMut),
            ),
          ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(context.tr(pl: 'Zapas:', en: 'Reserve:'),
                style: TextStyle(color: context.calcTextSec)),
            for (final pct in options)
              ChoiceChip(
                key: ValueKey('reserve-${formatQuoteInput(pct, en: true)}'),
                label: Text('${formatQuoteInput(pct, en: en)}%'),
                selected: reserve == pct,
                onSelected: (_) => onChanged(quote.copyWith(
                    rates: quote.rates.copyWith(stockReservePct: pct))),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (!canOrder || result.invalidJointCount > 0)
          QuoteNotice(
            adaptToDark: true,
            icon: Icons.error_outline,
            color: context.calcFail,
            text: !canOrder
                ? context.tr(
                    pl: 'Sprawdź opakowania i pojemność butli w kosztach.',
                    en: 'Check pack sizes and the cylinder size under Costs.')
                : context.tr(
                    pl: 'Lista niepełna. Pominięte błędne pozycje: ${result.invalidJointCount}.',
                    en: 'Incomplete list. Invalid items omitted: ${result.invalidJointCount}.'),
          ),
        FieldPair(
          left: OutlinedButton.icon(
            key: const ValueKey('copy-shopping'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: canOrder ? () => deliver(copy: true) : null,
            icon: const Icon(Icons.copy_outlined),
            label: Text(context.tr(pl: 'Kopiuj listę', en: 'Copy list')),
          ),
          right: Builder(
              builder: (buttonContext) => FilledButton.tonalIcon(
                    key: const ValueKey('share-shopping'),
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(kMinTapTarget)),
                    onPressed: canOrder
                        ? () async {
                            final box =
                                buttonContext.findRenderObject() as RenderBox;
                            await deliver(
                                copy: false,
                                origin:
                                    box.localToGlobal(Offset.zero) & box.size);
                          }
                        : null,
                    icon: const Icon(Icons.share_outlined),
                    label: Text(context.tr(pl: 'Udostępnij', en: 'Share')),
                  )),
        ),
      ],
    );
  }

  Future<void> _text(BuildContext context) async {
    final session = LocalRecordSession.capture();
    bool current() => _current(context, session);
    final en = context.language == AppLanguage.en;
    if (!await _confirmSend(context) || !current()) return;
    if (!context.mounted ||
        !await _prepare(context, session) ||
        !context.mounted) {
      return;
    }
    final text = buildQuoteShareText(
        quote: quote, result: result, settings: settings, en: en);
    if (kIsWeb) return _copy(context, session, text);
    try {
      final result =
          await QuoteExport.shareText(quote: quote, settings: settings, en: en);
      if (current()) _markSent(result);
    } catch (_) {
      if (context.mounted) await _copy(context, session, text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final r = result;
    final shopping = shoppingList(r, quote.rates);
    final parts = <(String, int, Color)>[
      (
        context.tr(pl: 'Robocizna', en: 'Labour'),
        r.labourGrosze,
        context.calcArc
      ),
      (
        context.tr(pl: 'Materiały i media', en: 'Materials and utilities'),
        r.materialsGrosze,
        const Color(0xFF4A9EFF)
      ),
      (
        context.tr(pl: 'NDT', en: 'NDT'),
        r.costOf(QuoteCostKind.ndt),
        const Color(0xFFAB47BC)
      ),
      (
        context.tr(pl: 'Dodatkowe', en: 'Additional'),
        r.costOf(QuoteCostKind.extras) + r.passThroughGrosze,
        const Color(0xFF78909C)
      ),
      (
        context.tr(pl: 'Koszty ogólne', en: 'Overhead'),
        r.overheadGrosze,
        const Color(0xFFE8C14B)
      ),
      (context.tr(pl: 'Zysk', en: 'Profit'), r.marginGrosze, context.calcPass),
    ];
    final cyl = quote.rates.cylinderM3;
    String cylinders(double m3) {
      final count = shoppingPackCount(m3, cyl);
      if (count == 0) {
        return context.tr(pl: 'Sprawdź pojemność', en: 'Check capacity');
      }
      return context.tr(
          pl: '$count butl. bez zapasu', en: '$count cyl. before reserve');
    }

    String rate(double value) => formatQuoteInput(value, en: en);
    String qty(double value, {int decimals = 2}) =>
        formatQty(value, decimals: decimals, english: en);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        if (quote.joints.any((j) => j.cutOrigin != null || j.scanOrigin != null))
          QuoteCutStatus(quote),
        if (r.invalidJointCount > 0)
          QuoteNotice(
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
                pl: '${r.invalidJointCount} poz. z błędem nie jest liczonych — popraw je w zakładce Spoiny.',
                en: '${r.invalidJointCount} item(s) with errors are not counted — fix them on the Welds tab.'),
          ),
        if (quote.joints.isEmpty && quote.extras.isEmpty)
          QuoteNotice(
            adaptToDark: true,
            text: context.tr(
                pl: 'Wycena jest pusta — dodaj spoiny w zakładce Spoiny.',
                en: 'The quote is empty — add welds on the Welds tab.'),
          ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Cena', en: 'Price'),
          children: [
            Readout(
              adaptiveSurface: true,
              label: quote.rates.vat.rate > 0
                  ? context.tr(pl: 'Razem brutto', en: 'Total gross')
                  : context.tr(pl: 'Razem', en: 'Total'),
              value: formatPln(r.grossGrosze, withUnit: false, english: en),
              unit: 'zł · VAT ${quote.rates.vat.label}',
              hot: true,
            ),
            const SizedBox(height: 12),
            MoneyRow(
                english: en,
                alignAmountEnd: true,
                adaptToDark: true,
                label: context.tr(pl: 'Netto', en: 'Net'),
                grosze: r.netGrosze,
                strong: true),
            if (quote.rates.vat.rate > 0)
              MoneyRow(
                  english: en,
                  alignAmountEnd: true,
                  adaptToDark: true,
                  label: 'VAT ${quote.rates.vat.label}',
                  grosze: r.vatGrosze),
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Z czego się składa', en: 'Breakdown'),
          children: [
            // Pasek proporcji netto.
            if (r.netGrosze > 0)
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 14,
                  child: Row(
                    children: [
                      for (final p in parts)
                        if (p.$2 > 0)
                          Expanded(
                            flex: (p.$2 * 1000 ~/ r.netGrosze).clamp(1, 1000),
                            child: Container(color: p.$3),
                          ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            for (final p in parts)
              if (p.$2 != 0)
                Row(
                  children: [
                    Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            color: p.$3,
                            borderRadius: BorderRadius.circular(3))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: MoneyRow(
                        english: en,
                        alignAmountEnd: true,
                        adaptToDark: true,
                        label:
                            '${p.$1}  ${r.netGrosze > 0 ? '${(p.$2 * 100 / r.netGrosze).round()}%' : ''}',
                        grosze: p.$2,
                      ),
                    ),
                  ],
                ),
            const Divider(height: 20),
            for (final k in QuoteCostKind.values)
              if (r.costOf(k) != 0)
                MoneyRow(
                  english: en,
                  alignAmountEnd: true,
                  adaptToDark: true,
                  label: costKindLabel(k, en: en),
                  grosze: r.costOf(k),
                  hint: switch (k) {
                    QuoteCostKind.weldLabour =>
                      '${qty(r.weldHours, decimals: 3)} h · ${rate(quote.rates.welderRate)} zł/h',
                    QuoteCostKind.prepLabour =>
                      '${qty(r.prepHours, decimals: 3)} h · ${rate(quote.rates.fitterRate)} zł/h',
                    QuoteCostKind.filler => r.byProcess.entries
                        .map((e) =>
                            '${e.key.code} ${qty(e.value.fillerKg, decimals: 2)} kg')
                        .join(' · '),
                    QuoteCostKind.ndt => r.ndtJoints.entries
                        .map((e) =>
                            '${e.key.code} · ${e.value} × ${rate(quote.rates.ndtOf(e.key).pricePerJoint)} zł')
                        .join(' · '),
                    QuoteCostKind.energy =>
                      '${qty(r.energyKWh, decimals: 1)} kWh',
                    _ => null,
                  },
                ),
            if (r.passThroughGrosze != 0)
              MoneyRow(
                  english: en,
                  alignAmountEnd: true,
                  adaptToDark: true,
                  label: context.tr(
                      pl: 'Pozycje bez narzutu', en: 'Pass-through items'),
                  grosze: r.passThroughGrosze),
            MoneyRow(
                english: en,
                alignAmountEnd: true,
                adaptToDark: true,
                label:
                    '${context.tr(pl: 'Koszty ogólne', en: 'Overhead')} ${rate(quote.rates.overheadPct)}%',
                grosze: r.overheadGrosze),
            MoneyRow(
                english: en,
                alignAmountEnd: true,
                adaptToDark: true,
                label:
                    '${context.tr(pl: 'Zysk', en: 'Profit')} ${rate(quote.rates.marginPct)}%',
                grosze: r.marginGrosze),
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Czas i zużycie', en: 'Time and consumption'),
          children: [
            FieldRow(
              key: const ValueKey('quote-consumption'),
              minColumnWidth: 158,
              children: [
                FactTile(
                  adaptToDark: true,
                  icon: Icons.schedule,
                  label: context.tr(pl: 'Roboczogodziny', en: 'Man-hours'),
                  value: '${qty(r.labourHours, decimals: 1)} h',
                  sub: context.tr(
                      pl: 'spaw. ${qty(r.weldHours, decimals: 1)} · przyg. ${qty(r.prepHours, decimals: 1)}',
                      en: 'weld ${qty(r.weldHours, decimals: 1)} · prep ${qty(r.prepHours, decimals: 1)}'),
                ),
                FactTile(
                  adaptToDark: true,
                  icon: Icons.calendar_today_outlined,
                  label: context.tr(
                      pl: 'Szacowany czas realizacji',
                      en: 'Estimated lead time'),
                  value: formatQuoteLeadTime(r.workingDays, en: en),
                  sub: context.tr(
                      pl: '${quote.crew} os. × 8 h',
                      en: 'crew ${quote.crew} × 8 h'),
                ),
                FactTile(
                  adaptToDark: true,
                  icon: Icons.scale_outlined,
                  label: context.tr(pl: 'Stopiwo', en: 'Weld metal'),
                  value: '${qty(r.depositedKg, decimals: 2)} kg',
                  sub: context.tr(
                      pl: 'spoiwo ${qty(r.fillerKg, decimals: 2)} kg',
                      en: 'filler ${qty(r.fillerKg, decimals: 2)} kg'),
                ),
                FactTile(
                  adaptToDark: true,
                  icon: Icons.bolt_outlined,
                  label: context.tr(pl: 'Czas łuku', en: 'Arc time'),
                  value: formatHours(r.arcHours),
                  sub: '${qty(r.energyKWh, decimals: 1)} kWh',
                ),
                if (r.shieldGasM3(QuoteGasKind.argon) > 0)
                  FactTile(
                    adaptToDark: true,
                    icon: Icons.propane_tank_outlined,
                    label: context.tr(pl: 'Argon', en: 'Argon'),
                    value:
                        '${qty(r.shieldGasM3(QuoteGasKind.argon), decimals: 2)} m³',
                    sub: cylinders(r.shieldGasM3(QuoteGasKind.argon)),
                  ),
                if (r.shieldGasM3(QuoteGasKind.mix) > 0)
                  FactTile(
                    adaptToDark: true,
                    icon: Icons.propane_tank_outlined,
                    label: context.tr(pl: 'Mieszanka', en: 'Gas mix'),
                    value:
                        '${qty(r.shieldGasM3(QuoteGasKind.mix), decimals: 2)} m³',
                    sub: cylinders(r.shieldGasM3(QuoteGasKind.mix)),
                  ),
                if (r.purgeL > 0)
                  FactTile(
                    adaptToDark: true,
                    icon: Icons.air,
                    label: context.tr(pl: 'Gaz formujący', en: 'Purge gas'),
                    value: '${qty(r.purgeM3, decimals: 2)} m³',
                    sub: cylinders(r.purgeM3),
                  ),
                if (r.fluxKg > 0)
                  FactTile(
                    adaptToDark: true,
                    icon: Icons.grain,
                    label: context.tr(pl: 'Topnik', en: 'Flux'),
                    value: '${qty(r.fluxKg, decimals: 1)} kg',
                  ),
              ],
            ),
            const SizedBox(height: 10),
            for (final e in r.byProcess.entries)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${e.key.label}: ${context.tr(pl: 'spoiwo', en: 'filler')} ${qty(e.value.fillerKg, decimals: 2)} kg · '
                  '${context.tr(pl: 'łuk', en: 'arc')} ${formatHours(e.value.arcHours)}'
                  '${e.value.shieldGasL > 0 ? ' · ${context.tr(pl: 'gaz', en: 'gas')} ${qty(e.value.shieldGasL / 1000, decimals: 2)} m³' : ''}',
                  style: TextStyle(fontSize: 12, color: context.calcTextSec),
                ),
              ),
          ],
        ),
        if (shopping.isNotEmpty) _shoppingSection(context, shopping, en),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Wskaźniki', en: 'Indicators'),
          subtitle: context.tr(
              pl: 'Netto. Porównaj ze stawkami, które znasz z rynku.',
              en: 'Net. Compare with the rates you know from the market.'),
          children: [
            if (r.weldCount > 0)
              MoneyRow(
                  english: en,
                  alignAmountEnd: true,
                  adaptToDark: true,
                  label: context.tr(
                      pl: 'Na spoinę (${r.weldCount} szt.)',
                      en: 'Per weld (${r.weldCount})'),
                  grosze: r.netPerWeldGrosze),
            if (r.diameterInches > 0)
              MoneyRow(
                english: en,
                alignAmountEnd: true,
                adaptToDark: true,
                label: context.tr(
                    pl: 'Na cal-średnicę (${r.diApprox ? '≈ ' : ''}${qty(r.diameterInches, decimals: 1)} DI)',
                    en: 'Per dia-inch (${r.diApprox ? '≈ ' : ''}${qty(r.diameterInches, decimals: 1)} DI)'),
                grosze: r.netPerDiGrosze,
                hint: r.diApprox
                    ? context.tr(
                        pl: 'część średnic spoza tabeli NPS — DI ≈ OD / 25,4',
                        en: 'some diameters outside the NPS table — DI ≈ OD / 25.4')
                    : null,
              ),
            if (r.weldLengthM > 0)
              MoneyRow(
                  english: en,
                  alignAmountEnd: true,
                  adaptToDark: true,
                  label: context.tr(
                      pl: 'Na metr spoiny (${qty(r.weldLengthM, decimals: 1)} m)',
                      en: 'Per metre of weld (${qty(r.weldLengthM, decimals: 1)} m)'),
                  grosze: r.netPerMetreGrosze),
            if (r.marketNetGrosze > 0) ...[
              const Divider(height: 18),
              MoneyRow(
                english: en,
                alignAmountEnd: true,
                adaptToDark: true,
                label: context.tr(
                    pl: 'Wg stawki rynkowej ${rate(quote.rates.marketDiRate)} zł/DI',
                    en: 'At market rate ${rate(quote.rates.marketDiRate)} zł/DI'),
                grosze: r.marketNetGrosze,
              ),
              Text(
                _marketVerdict(context, r),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: r.netGrosze > r.marketNetGrosze
                      ? context.calcWarn
                      : context.calcPass,
                ),
              ),
            ],
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Wyślij', en: 'Send'),
          children: [
            FilledButton.icon(
              key: const ValueKey('pdf-client'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: kArc,
                foregroundColor: kOnArc,
              ),
              onPressed: () => unawaited(_pdf(context, internal: false)),
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: Text(
                  context.tr(
                      pl: 'Oferta PDF dla klienta', en: 'Client quote PDF'),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('pdf-internal'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(kMinTapTarget)),
              onPressed: () => unawaited(_pdf(context, internal: true)),
              icon: const Icon(Icons.request_quote_outlined),
              label: Text(context.tr(
                  pl: 'Kosztorys wewnętrzny PDF',
                  en: 'Internal cost estimate PDF')),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('share-text'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(kMinTapTarget)),
              onPressed: () => unawaited(_text(context)),
              icon: const Icon(Icons.sms_outlined),
              label: Text(context.tr(
                  pl: 'Wyślij tekstem (SMS, WhatsApp)',
                  en: 'Send as text (SMS, WhatsApp)')),
            ),
            if (settings.company.isEmpty) ...[
              const SizedBox(height: 10),
              Text(
                context.tr(
                    pl: 'Uzupełnij dane firmy w „Moje stawki i firma" (lista wycen → ikona ustawień) — trafią do nagłówka oferty.',
                    en: 'Fill in your company in "My rates and company" (quote list → settings icon) — they go into the quote header.'),
                style: TextStyle(fontSize: 12, color: context.calcTextMut),
              ),
            ],
          ],
        ),
        Text(
          context.tr(
              pl: 'Wycena szacunkowa: stopiwo z geometrii rowka, czasy z typowych '
                  'wydajności procesów i reguł kosztorysowych. Po kilku zleceniach '
                  'porównaj z rzeczywistością i popraw „Założenia procesów".',
              en: 'Estimate: weld metal from the groove geometry, times from typical '
                  'process rates and estimating rules. After a few jobs compare with '
                  'reality and adjust the "Process assumptions".'),
          style: TextStyle(
              fontSize: 11.5, color: context.calcTextMut, height: 1.4),
        ),
      ],
    );
  }

  String _marketVerdict(BuildContext context, QuoteResult r) {
    final diff = r.netGrosze - r.marketNetGrosze;
    final pct =
        r.marketNetGrosze == 0 ? 0 : (diff * 100 / r.marketNetGrosze).round();
    if (diff > 0) {
      return context.tr(
          pl: 'Twoja wycena jest o ${formatPln(diff)} ($pct%) wyższa niż rynek.',
          en: 'Your quote is ${formatPln(diff, english: true)} ($pct%) above the market.');
    }
    return context.tr(
        pl: 'Twoja wycena jest o ${formatPln(-diff)} (${-pct}%) niższa niż rynek — '
            'sprawdź, czy nie zostawiasz pieniędzy na stole.',
        en: 'Your quote is ${formatPln(-diff, english: true)} (${-pct}%) below the market — '
            'check you are not leaving money on the table.');
  }
}

class _PackDialog extends StatefulWidget {
  final ShoppingItem item;
  const _PackDialog({required this.item});
  @override
  State<_PackDialog> createState() => _PackDialogState();
}

class _PackDialogState extends State<_PackDialog> {
  late double? _size = widget.item.packSize;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final en = context.language == AppLanguage.en;
    final size = _size;
    final count = shoppingPackCount(item.withReserve, size ?? 0);
    final valid = count > 0;
    final total = valid
        ? formatQuoteInput(decimalProduct(size!, count.toDouble()), en: en)
        : '';
    final label = item.process!.label;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      scrollable: true,
      title: Text(context.tr(pl: 'Paczka · $label', en: 'Pack · $label'),
          style: Theme.of(context)
              .textTheme
              .titleLarge
              ?.copyWith(fontSize: 19, fontWeight: FontWeight.w700)),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(shoppingItemUsage(item, en: en),
              style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 16),
          TextFormField(
            key: const ValueKey('pack-size'),
            initialValue: formatQuoteInput(item.packSize, en: en),
            autofocus: true,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            onChanged: (raw) => setState(() => _size = parseDecimal(raw)),
            onFieldSubmitted: (raw) {
              final edited = parseDecimal(raw);
              if (edited != null &&
                  shoppingPackCount(item.withReserve, edited) > 0) {
                Navigator.pop(context, edited);
              }
            },
            decoration: InputDecoration(
              labelText: context.tr(pl: 'Masa paczki', en: 'Pack weight'),
              suffixText: 'kg',
              border: const OutlineInputBorder(),
              error: valid
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                          size != null && size > 0
                              ? context.tr(
                                  pl: 'Wpisz większą masę paczki.',
                                  en: 'Enter a larger pack weight.')
                              : context.tr(
                                  pl: 'Wpisz masę większą od zera.',
                                  en: 'Enter a weight above zero.'),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(
                                  color: Theme.of(context).colorScheme.error)),
                    ),
            ),
          ),
          if (valid) ...[
            const SizedBox(height: 22),
            Text(context.tr(pl: 'Do zakupu', en: 'To buy'),
                style: Theme.of(context).textTheme.bodySmall),
            Text('$count × ${formatQuoteInput(size!, en: en)} kg = $total kg',
                style: Theme.of(context).textTheme.titleMedium),
          ],
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
        FilledButton(
            onPressed: valid ? () => Navigator.pop(context, size) : null,
            child: Text(context.tr(pl: 'Zapisz', en: 'Save'))),
      ],
    );
  }
}
