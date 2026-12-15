// „Moje stawki i firma": szablon nowych wycen (stawki, ceny, VAT, dane
// firmy do nagłówka oferty, warunki). Nie zmienia wycen już zapisanych.

import '../../widgets/account_session_popup.dart';
import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';

import '../../domain/quotes/quote_process.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../services/quote_settings.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import 'hourly_rate_page.dart';
import 'quote_widgets.dart';
import 'quote_validity_field.dart';
import '../../domain/quotes/quote_validity.dart';

class QuoteSettingsPage extends StatefulWidget {
  final QuoteSettings settings;
  final QuoteSettingsStore store;

  const QuoteSettingsPage({
    super.key,
    required this.settings,
    this.store = const QuoteSettingsStore(),
  });

  @override
  State<QuoteSettingsPage> createState() => _QuoteSettingsPageState();
}

class _QuoteSettingsPageState extends State<QuoteSettingsPage> {
  late QuoteSettings _s = widget.settings;
  late final _name = TextEditingController(text: _s.company.name);
  late final _nip = TextEditingController(text: _s.company.taxId);
  late final _addr = TextEditingController(text: _s.company.address);
  late final _phone = TextEditingController(text: _s.company.phone);
  late final _email = TextEditingController(text: _s.company.email);
  late final _person = TextEditingController(text: _s.company.person);
  late final _terms = TextEditingController(text: _s.terms);
  late final _validity = TextEditingController(text: '${_s.validityDays}');
  final _invalidRates = <String, ({String text, String label})>{};
  bool _dirty = false;
  bool _saving = false;

  /// Zmieniany, gdy stawka przychodzi z kalkulatora — pola dostają nowe
  /// klucze i pokazują nową wartość.
  int _gen = 0;

  @override
  void dispose() {
    _validity.dispose();
    for (final c in [_name, _nip, _addr, _phone, _email, _person, _terms]) {
      c.dispose();
    }
    super.dispose();
  }

  QuoteRates get _r => _s.baseRates;

  void _set(QuoteSettings s) => setState(() {
        _s = s;
        _dirty = true;
      });

  void _rates(QuoteRates r) => _set(_s.copyWith(baseRates: r));

  Future<void> _save() async {
    if (!mounted || _saving || _invalidRates.isNotEmpty) return;
    final days = parseQuoteValidity(_validity.text, DateTime.now());
    if (days == null) {
      setState(() {});
      return;
    }
    setState(() => _saving = true);
    final s = _s.copyWith(
      validityDays: days,
      company: QuoteCompany(
        name: _name.text.trim(),
        taxId: _nip.text.trim(),
        address: _addr.text.trim(),
        phone: _phone.text.trim(),
        email: _email.text.trim(),
        person: _person.text.trim(),
      ),
      terms: _terms.text.trim(),
    );
    try {
      await widget.store.save(s);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie udało się zapisać danych firmy i stawek.',
            en: 'Could not save the company details and rates.')),
        action: SnackBarAction(
            label: context.tr(pl: 'Ponów', en: 'Retry'), onPressed: _save),
      ));
      return;
    }
    Haptic.saved();
    if (!mounted) return;
    Navigator.of(context).pop(s);
  }

  Widget _text(TextEditingController c, String label,
          {TextInputType? type, int maxLines = 1}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: c,
          keyboardType: type,
          minLines: 1,
          maxLines: maxLines,
          onChanged: (_) => _dirty = true,
          decoration: InputDecoration(
            labelText: label,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _num(String id, String label, double value, ValueChanged<double> set,
          {String? unit, double max = QuoteRates.maxUnitRate, String? group}) =>
      QuoteNumberField(
        key: ValueKey('set-$id-$_gen'),
        label: label,
        value: value,
        unit: unit,
        preservePrecision: true,
        invalidDraft: _invalidRates[id]?.text,
        onInvalidDraft: (text) => setState(() {
          _dirty = true;
          _invalidRates[id] =
              (text: text, label: group == null ? label : '$group · $label');
        }),
        validate: (v) => v != null && (v < 0 || v > max)
            ? context.tr(pl: 'Poza zakresem', en: 'Out of range')
            : null,
        onChanged: (v) {
          if (v != null && v >= 0 && v <= max) {
            _invalidRates.remove(id);
            set(v);
          }
        },
      );

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final invalidLabels = _invalidRates.values.map((r) => r.label).join(', ');
    final canSave = !_saving &&
        _invalidRates.isEmpty &&
        parseQuoteValidity(_validity.text, DateTime.now()) != null;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final discard = await showOwnerBoundDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(
                context.tr(pl: 'Nie zapisano zmian', en: 'Unsaved changes')),
            content: Text(context.tr(
                pl: 'Wyjść bez zapisywania?', en: 'Leave without saving?')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(d, false),
                  child: Text(context.tr(pl: 'Zostań', en: 'Stay'))),
              FilledButton(
                  onPressed: () => Navigator.pop(d, true),
                  child: Text(context.tr(pl: 'Wyjdź', en: 'Leave'))),
            ],
          ),
        );
        if (discard == true && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(context.tr(
              pl: 'Moje stawki i firma', en: 'My rates and company')),
          actions: [
            TextButton(
              key: const ValueKey('settings-save'),
              onPressed: canSave ? _save : null,
              child: Text(context.tr(pl: 'Zapisz', en: 'Save'),
                  style: TextStyle(
                      color: canSave ? context.calcArc : null,
                      fontWeight: FontWeight.w800)),
            ),
          ],
        ),
        body: WorkspaceBody(
            child: ListView(
          padding: EdgeInsets.fromLTRB(
              16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
          children: [
            Text(
              context.tr(
                  pl: 'To szablon NOWYCH wycen. Zapisane wyceny mają własną kopię stawek.',
                  en: 'This is the template for NEW quotes. Saved quotes keep their own copy of the rates.'),
              style: TextStyle(fontSize: 12.5, color: context.calcTextSec),
            ),
            const SizedBox(height: 12),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(
                  pl: 'Firma (nagłówek oferty)', en: 'Company (quote header)'),
              children: [
                _text(_name, context.tr(pl: 'Nazwa firmy', en: 'Company name')),
                _text(_nip, context.tr(pl: 'NIP', en: 'VAT ID')),
                _text(_addr, context.tr(pl: 'Adres', en: 'Address'),
                    maxLines: 2),
                _text(_phone, context.tr(pl: 'Telefon', en: 'Phone'),
                    type: TextInputType.phone),
                _text(_email, 'E-mail', type: TextInputType.emailAddress),
                _text(_person, context.tr(pl: 'Wystawił', en: 'Issued by')),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(pl: 'Robocizna', en: 'Labour'),
              children: [
                FieldPair(
                  left: _num('welder', context.tr(pl: 'Spawacz', en: 'Welder'),
                      _r.welderRate, (v) => _rates(_r.copyWith(welderRate: v)),
                      unit: 'zł/h'),
                  right: _num('fitter', context.tr(pl: 'Monter', en: 'Fitter'),
                      _r.fitterRate, (v) => _rates(_r.copyWith(fitterRate: v)),
                      unit: 'zł/h'),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                        minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
                    onPressed: () async {
                      final rate = await Navigator.of(context).push<double>(
                        ownerBoundPageRoute(
                            builder: (_) =>
                                const HourlyRatePage(pickMode: true)),
                      );
                      if (rate == null || !context.mounted) return;
                      if (!rate.isFinite ||
                          rate < 0 ||
                          rate > QuoteRates.maxUnitRate) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(context.tr(
                                pl: 'Stawka poza zakresem. Sprawdź dane w kalkulatorze godzinowym.',
                                en: 'Rate out of range. Check the hourly calculator inputs.'))));
                        return;
                      }
                      _invalidRates.remove('welder');
                      _gen++;
                      _rates(_r.copyWith(welderRate: rate));
                    },
                    icon: const Icon(Icons.calculate_outlined, size: 18),
                    label: Text(context.tr(
                        pl: 'Policz, ile brać za godzinę',
                        en: 'Work out what to charge per hour')),
                  ),
                ),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(pl: 'Gazy i energia', en: 'Gases and power'),
              children: [
                FieldPair(
                  left: _num('argon', 'Argon', _r.argonPrice,
                      (v) => _rates(_r.copyWith(argonPrice: v)),
                      unit: 'zł/m³'),
                  right: _num('mix', 'M21 / CO2', _r.mixPrice,
                      (v) => _rates(_r.copyWith(mixPrice: v)),
                      unit: 'zł/m³'),
                ),
                const SizedBox(height: 10),
                FieldPair(
                  left: _num(
                      'purge',
                      context.tr(pl: 'Gaz formujący', en: 'Purge gas'),
                      _r.purgeGasPrice,
                      (v) => _rates(_r.copyWith(purgeGasPrice: v)),
                      unit: 'zł/m³'),
                  right: _num(
                      'kwh',
                      context.tr(pl: 'Energia', en: 'Electricity'),
                      _r.electricityPrice,
                      (v) => _rates(_r.copyWith(electricityPrice: v)),
                      unit: 'zł/kWh'),
                ),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(
                  pl: 'Ceny spoiw (zł/kg netto)',
                  en: 'Filler prices (net per kg)'),
              children: [
                for (final m in QuoteMaterial.values)
                  ExpansionTile(
                    key: ValueKey('filler-${m.code}'),
                    tilePadding: EdgeInsets.zero,
                    shape: const Border(),
                    collapsedShape: const Border(),
                    title: Text(en ? m.labelEn : m.labelPl),
                    children: [
                      for (final p in QuoteProcess.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _num(
                            'filler-${m.code}-${p.code}',
                            p.label,
                            _s.ratesFor(m).fillerPriceOf(p),
                            (v) => _set(_s.withFillerPrices(m, {
                              ..._s.ratesFor(m).fillerPrices,
                              p: v,
                            })),
                            group: en ? m.labelEn : m.labelPl,
                            unit: 'zł/kg',
                          ),
                        ),
                    ],
                  ),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(
                  pl: 'Narzut, zysk, VAT', en: 'Overhead, profit, VAT'),
              children: [
                FieldPair(
                  left: _num(
                      'overhead',
                      context.tr(pl: 'Koszty ogólne', en: 'Overhead'),
                      _r.overheadPct,
                      (v) => _rates(_r.copyWith(overheadPct: v)),
                      unit: '%',
                      max: 300),
                  right: _num('margin', context.tr(pl: 'Zysk', en: 'Profit'),
                      _r.marginPct, (v) => _rates(_r.copyWith(marginPct: v)),
                      unit: '%', max: 300),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final v in QuoteVat.values)
                      ChoiceChip(
                        label: Text('VAT ${v.label}'),
                        selected: _r.vat == v,
                        onSelected: (_) => _rates(_r.copyWith(vat: v)),
                      ),
                  ],
                ),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(
                  pl: 'Domyślnie w nowej wycenie',
                  en: 'Defaults for a new quote'),
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in QuoteMaterial.values)
                      ChoiceChip(
                        label: Text(en ? m.labelEn : m.labelPl),
                        selected: _s.material == m,
                        onSelected: (_) => _set(_s.copyWith(material: m)),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sc in kCommonSchemes)
                      ChoiceChip(
                        label: Text(sc.label),
                        selected: _s.scheme == sc,
                        onSelected: (_) => _set(_s.copyWith(scheme: sc)),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final st in QuoteSite.values)
                      ChoiceChip(
                        tooltip: en ? st.labelEn : st.labelPl,
                        label: Text(switch (st) {
                          QuoteSite.shop =>
                            context.tr(pl: 'Warsztat', en: 'Shop'),
                          QuoteSite.field =>
                            context.tr(pl: 'Na obiekcie', en: 'On site'),
                          QuoteSite.difficult => context.tr(
                              pl: 'Trudny dostęp', en: 'Difficult access'),
                        }),
                        selected: _s.site == st,
                        onSelected: (_) => _set(_s.copyWith(site: st)),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                QuoteValidityField(
                  key: const ValueKey('set-validity'),
                  controller: _validity,
                  onChanged: (_) => setState(() => _dirty = true),
                ),
              ],
            ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(
                  pl: 'Warunki na ofercie', en: 'Terms on the quote'),
              children: [
                _text(
                  _terms,
                  context.tr(pl: 'Ustalenia', en: 'Terms'),
                  maxLines: 6,
                ),
              ],
            ),
            if (_invalidRates.isNotEmpty)
              QuoteNotice(
                adaptToDark: true,
                icon: Icons.error_outline,
                color: context.calcFail,
                text: context.tr(
                  pl: 'Popraw pola przed zapisem · $invalidLabels',
                  en: 'Correct these fields before saving · $invalidLabels',
                ),
              ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: kArc,
                foregroundColor: kOnArc,
              ),
              onPressed: canSave ? _save : null,
              icon: const Icon(Icons.check),
              label: Text(context.tr(pl: 'Zapisz', en: 'Save'),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        )),
      ),
    );
  }
}
