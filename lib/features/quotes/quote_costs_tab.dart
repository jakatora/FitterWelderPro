// Zakładka „Koszty": stawki, ceny materiałów i mediów, NDT, narzut, zysk,
// VAT i założenia procesów — wszystko zapisane w TEJ wycenie.

import '../../widgets/account_session_popup.dart';
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';

import '../../domain/quotes/quote_process.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../services/quote_export.dart' show processesUsed;
import '../../services/quote_settings.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../utils/decimal_math.dart';
import 'hourly_rate_page.dart';
import 'quote_edit_page.dart' show QuoteChanged;
import 'quote_widgets.dart';

/// Unfinished input belongs to this editor only. The persisted quote always
/// contains the last valid numbers, never the incomplete text.
class QuoteCostDrafts {
  final _errors = <String, ({String raw, String label})>{};
  bool get hasErrors => _errors.isNotEmpty;
  String get labels => _errors.values.map((e) => e.label).join(', ');

  // Hidden controls must not leave the user with an unreachable error.
  void reconcile(WeldQuote previous, WeldQuote next) {
    if (!hasErrors) return;
    final used = processesUsed(next);
    _errors.removeWhere((id, _) {
      if (id.startsWith('purge')) return !next.purge;
      if (id == 'argon') {
        return !used.any((p) => p.gasKind == QuoteGasKind.argon);
      }
      if (id == 'mix') return !used.any((p) => p.gasKind == QuoteGasKind.mix);
      if (id == 'flux') return !used.contains(QuoteProcess.saw);
      if (id.startsWith('filler-') && previous.material != next.material) {
        return true;
      }
      final process = QuoteProcess.fromCode(id.split('-').last);
      return process != null && !used.contains(process);
    });
  }
}

class QuoteCostsTab extends StatefulWidget {
  final WeldQuote quote;
  final QuoteSettings settings;
  final QuoteChanged onChanged;
  final ValueChanged<QuoteSettings> onSettingsChanged;

  /// Do testów.
  final QuoteSettingsStore store;
  final QuoteCostDrafts? drafts;
  final VoidCallback? onDraftChanged;

  const QuoteCostsTab({
    super.key,
    required this.quote,
    required this.settings,
    required this.onChanged,
    required this.onSettingsChanged,
    this.drafts,
    this.onDraftChanged,
    this.store = const QuoteSettingsStore(),
  });

  @override
  State<QuoteCostsTab> createState() => _QuoteCostsTabState();
}

class _QuoteCostsTabState extends State<QuoteCostsTab>
    with AutomaticKeepAliveClientMixin {
  /// Zmieniany przy podmianie stawek z zewnątrz — pola dostają nowe klucze
  /// i pokazują nowe wartości.
  int _gen = 0;

  @override
  bool get wantKeepAlive => true;

  WeldQuote get q => widget.quote;
  QuoteRates get r => widget.quote.rates;

  void _rates(QuoteRates next) => widget.onChanged(q.copyWith(rates: next));

  final _localDrafts = QuoteCostDrafts();
  QuoteCostDrafts get _drafts => widget.drafts ?? _localDrafts;
  bool _saving = false;

  @override
  void didUpdateWidget(QuoteCostsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quote.material != q.material) {
      // Reset the editor even if both materials have the same filler price.
      _gen++;
    }
  }

  Widget _field(
    String id, {
    required String label,
    required double? value,
    required String unit,
    required String? Function(double?) validate,
    required ValueChanged<double?> onChanged,
    String? helper,
    bool allowEmpty = false,
  }) {
    final suffix = id.split('-').last;
    final process = QuoteProcess.fromCode(suffix);
    final fieldName = process != null && !id.startsWith('filler-')
        ? '$suffix · $label'
        : label;
    return QuoteNumberField(
      key: ValueKey('cost-$id-$_gen'),
      label: label,
      value: value,
      unit: unit,
      validate: validate,
      allowEmpty: allowEmpty,
      helper: helper,
      preservePrecision: true,
      invalidDraft: _drafts._errors[id]?.raw,
      onInvalidDraft: (raw) {
        setState(() => _drafts._errors[id] = (raw: raw, label: fieldName));
        widget.onDraftChanged?.call();
      },
      onChanged: (v) {
        if (_drafts._errors.remove(id) != null) {
          setState(() {});
          widget.onDraftChanged?.call();
        }
        onChanged(v);
      },
    );
  }

  String? _nonNegative(double? v) => v != null && v < 0
      ? context.tr(pl: 'Nie może być ujemna', en: 'Cannot be negative')
      : null;

  String? _unitRateError(double? v) => v != null && v > QuoteRates.maxUnitRate
      ? context.tr(pl: 'Limit 1 000 000 000', en: 'Maximum 1 000 000 000')
      : _nonNegative(v);

  Widget _money(String id, String label, double value, ValueChanged<double> set,
          {String unit = 'zł'}) =>
      _field(
        id,
        label: label,
        value: value,
        unit: unit,
        validate: _unitRateError,
        onChanged: (v) {
          if (v != null && v >= 0) set(v);
        },
      );

  Future<void> _pickHourlyRate() async {
    final rate = await Navigator.of(context).push<double>(
      ownerBoundPageRoute(builder: (_) => const HourlyRatePage(pickMode: true)),
    );
    if (rate == null || !mounted) return;
    if (!rate.isFinite || rate < 0 || rate > QuoteRates.maxUnitRate) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Stawka poza zakresem. Sprawdź dane w kalkulatorze godzinowym.',
              en: 'Rate out of range. Check the hourly calculator inputs.'))));
      return;
    }
    _drafts._errors.remove('welder');
    setState(() => _gen++);
    _rates(r.copyWith(welderRate: rate));
  }

  Future<void> _saveAsMine() async {
    if (_saving || _drafts.hasErrors) return;
    setState(() => _saving = true);
    final next = widget.settings
        .copyWith(baseRates: r.copyWith(fillerPrices: const {}))
        .withFillerPrices(q.material, r.fillerPrices);
    try {
      await widget.store.save(next);
    } catch (error) {
      debugPrint('[quote] save rates failed: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(context.tr(
          pl: 'Nie udało się zapisać stawek. Spróbuj ponownie.',
          en: 'Could not save your rates. Try again.',
        ))));
      return;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    widget.onSettingsChanged(next);
    Haptic.saved();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Zapamiętano — nowe wyceny wystartują z tymi stawkami.',
            en: 'Saved — new quotes will start with these rates.')),
      ));
  }

  Future<void> _loadMine() async {
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title:
            Text(context.tr(pl: 'Wczytać moje stawki?', en: 'Load my rates?')),
        content: Text(context.tr(
            pl: 'Stawki, ceny, NDT, narzut, zysk i VAT tej wyceny zostaną '
                'zastąpione zapamiętanymi. Spoiny zostają.',
            en: 'Rates, prices, NDT, overhead, profit and VAT of this quote '
                'will be replaced with your saved ones. The welds stay.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(dctx, true),
              child: Text(context.tr(pl: 'Wczytaj', en: 'Load'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _drafts._errors.clear();
    setState(() => _gen++);
    _rates(widget.settings.ratesFor(q.material));
  }

  Widget _profileEditor(QuoteProcess p) {
    final prof = r.profileOf(p);
    final def = kDefaultProcessProfiles[p]!;
    void set(ProcessProfile next) {
      if (!next.isValid) return;
      _rates(r.copyWith(profiles: {...r.profiles, p: next}));
    }

    String? range(double? v, double min, double max) =>
        v == null || v < min || v > max
            ? context.tr(
                pl: 'Zakres ${numText(min)}–${numText(max)}',
                en: 'Range ${numText(min)}–${numText(max)}')
            : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(p.label,
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: context.calcText)),
              ),
              if (prof != def)
                TextButton(
                  key: ValueKey('reset-${p.code}'),
                  onPressed: () {
                    _drafts._errors.removeWhere((id, _) =>
                        !id.startsWith('filler-') && id.endsWith('-${p.code}'));
                    setState(() => _gen++);
                    _rates(r.copyWith(profiles: {...r.profiles}..remove(p)));
                  },
                  child: Text(context.tr(pl: 'Typowe', en: 'Typical')),
                ),
            ],
          ),
          const SizedBox(height: 6),
          FieldPair(
            left: _field(
              'dep-${p.code}',
              label:
                  context.tr(pl: 'Wydajność stapiania', en: 'Deposition rate'),
              unit: 'kg/h',
              value: prof.depositionKgH,
              validate: (v) => range(v, 0.05, 30),
              onChanged: (v) {
                if (v != null && v >= 0.05 && v <= 30) {
                  set(prof.copyWith(depositionKgH: v));
                }
              },
            ),
            right: _field(
              'eff-${p.code}',
              label: context.tr(pl: 'Uzysk spoiwa', en: 'Filler efficiency'),
              unit: '%',
              value: decimalProduct(prof.efficiency, 100),
              validate: (v) => range(v, 30, 100),
              onChanged: (v) {
                if (v != null && v >= 30 && v <= 100) {
                  set(prof.copyWith(efficiency: v / 100));
                }
              },
            ),
          ),
          const SizedBox(height: 10),
          FieldPair(
            left: _field(
              'duty-${p.code}',
              label: context.tr(pl: 'Jarzenie łuku', en: 'Arc duty'),
              unit: '%',
              value: decimalProduct(prof.dutyCycle, 100),
              helper: context.tr(
                  pl: 'Część czasu spawania z łukiem',
                  en: 'Share of welding time with the arc on'),
              validate: (v) => range(v, 5, 100),
              onChanged: (v) {
                if (v != null && v >= 5 && v <= 100) {
                  set(prof.copyWith(dutyCycle: v / 100));
                }
              },
            ),
            right: p.gasKind == QuoteGasKind.none
                ? _field(
                    'kw-${p.code}',
                    label: context.tr(pl: 'Moc łuku', en: 'Arc power'),
                    unit: 'kW',
                    value: prof.arcKw,
                    validate: (v) => range(v, 0, 100),
                    onChanged: (v) {
                      if (v != null && v >= 0 && v <= 100) {
                        set(prof.copyWith(arcKw: v));
                      }
                    },
                  )
                : _field(
                    'gas-${p.code}',
                    label: context.tr(pl: 'Gaz osłonowy', en: 'Shielding gas'),
                    unit: 'L/min',
                    value: prof.gasLpm,
                    validate: (v) => range(v, 0, 60),
                    onChanged: (v) {
                      if (v != null && v >= 0 && v <= 60) {
                        set(prof.copyWith(gasLpm: v));
                      }
                    },
                  ),
          ),
          if (p.gasKind != QuoteGasKind.none) ...[
            const SizedBox(height: 10),
            _field(
              'kw-${p.code}',
              label: context.tr(pl: 'Moc łuku U·I', en: 'Arc power U·I'),
              unit: 'kW',
              value: prof.arcKw,
              validate: (v) => range(v, 0, 100),
              onChanged: (v) {
                if (v != null && v >= 0 && v <= 100) {
                  set(prof.copyWith(arcKw: v));
                }
              },
            ),
          ],
          if (p == QuoteProcess.saw) ...[
            const SizedBox(height: 10),
            _field(
              'flux-${p.code}',
              label:
                  context.tr(pl: 'Topnik na kg drutu', en: 'Flux per kg wire'),
              unit: 'kg/kg',
              value: prof.fluxRatio,
              validate: (v) => range(v, 0, 5),
              onChanged: (v) {
                if (v != null && v >= 0 && v <= 5) {
                  set(prof.copyWith(fluxRatio: v));
                }
              },
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final en = context.language == AppLanguage.en;
    final used = processesUsed(q).toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final usesArgon = used.any((p) => p.gasKind == QuoteGasKind.argon);
    final usesMix = used.any((p) => p.gasKind == QuoteGasKind.mix);
    final usesSaw = used.contains(QuoteProcess.saw);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Robocizna', en: 'Labour'),
          children: [
            FieldPair(
              left: _money(
                  'welder',
                  context.tr(pl: 'Stawka spawacza', en: 'Welder rate'),
                  r.welderRate,
                  (v) => _rates(r.copyWith(welderRate: v)),
                  unit: 'zł/h'),
              right: _money(
                  'fitter',
                  context.tr(pl: 'Stawka montera', en: 'Fitter rate'),
                  r.fitterRate,
                  (v) => _rates(r.copyWith(fitterRate: v)),
                  unit: 'zł/h'),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                  pl: 'Spawacz: czas spawania. Monter: fazowanie, ustawienie, sczepianie.',
                  en: 'Welder: welding time. Fitter: bevelling, fit-up, tacking.'),
              style: TextStyle(fontSize: 11.5, color: context.calcTextMut),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('calc-hourly-rate'),
                style: TextButton.styleFrom(
                    minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
                onPressed: _pickHourlyRate,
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
          title: context.tr(pl: 'Spoiwo', en: 'Filler metal'),
          subtitle: context.tr(
              pl: 'Ceny netto za kg dla: ${en ? q.material.labelEn : q.material.labelPl}.',
              en: 'Net price per kg for: ${q.material.labelEn}.'),
          children: [
            for (final p in used) ...[
              _money(
                  'filler-${p.code}',
                  p.label,
                  r.fillerPriceOf(p),
                  (v) => _rates(
                      r.copyWith(fillerPrices: {...r.fillerPrices, p: v})),
                  unit: 'zł/kg'),
              const SizedBox(height: 10),
            ],
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Gazy i energia', en: 'Gases and power'),
          children: [
            if (usesArgon) ...[
              _money(
                  'argon',
                  context.tr(pl: 'Argon (TIG, MIG)', en: 'Argon (TIG, MIG)'),
                  r.argonPrice,
                  (v) => _rates(r.copyWith(argonPrice: v)),
                  unit: 'zł/m³'),
              const SizedBox(height: 10),
            ],
            if (usesMix) ...[
              _money(
                  'mix',
                  context.tr(
                      pl: 'Mieszanka M21 / CO₂ (MAG, FCAW)',
                      en: 'M21 mix / CO₂ (MAG, FCAW)'),
                  r.mixPrice,
                  (v) => _rates(r.copyWith(mixPrice: v)),
                  unit: 'zł/m³'),
              const SizedBox(height: 10),
            ],
            if (q.purge) ...[
              _money('purge', context.tr(pl: 'Gaz formujący', en: 'Purge gas'),
                  r.purgeGasPrice, (v) => _rates(r.copyWith(purgeGasPrice: v)),
                  unit: 'zł/m³'),
              const SizedBox(height: 10),
              FieldPair(
                left: _field(
                  'purge-len',
                  label: context.tr(
                      pl: 'Odcinek między przegrodami',
                      en: 'Length between dams'),
                  unit: 'mm',
                  value: r.purgeLengthMm,
                  validate: _nonNegative,
                  onChanged: (v) {
                    if (v != null && v >= 0) {
                      _rates(r.copyWith(purgeLengthMm: v));
                    }
                  },
                ),
                right: _field(
                  'purge-ppm',
                  label: context.tr(pl: 'Docelowe O₂', en: 'Target O₂'),
                  unit: 'ppm',
                  value: r.purgeTargetPpm,
                  validate: (v) => v != null && v <= 0
                      ? context.tr(pl: 'Więcej niż 0', en: 'Above 0')
                      : null,
                  onChanged: (v) {
                    if (v != null && v > 0) {
                      _rates(r.copyWith(purgeTargetPpm: v));
                    }
                  },
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (usesSaw) ...[
              _money('flux', context.tr(pl: 'Topnik SAW', en: 'SAW flux'),
                  r.fluxPrice, (v) => _rates(r.copyWith(fluxPrice: v)),
                  unit: 'zł/kg'),
              const SizedBox(height: 10),
            ],
            FieldPair(
              left: _money(
                  'kwh',
                  context.tr(pl: 'Energia', en: 'Electricity'),
                  r.electricityPrice,
                  (v) => _rates(r.copyWith(electricityPrice: v)),
                  unit: 'zł/kWh'),
              right: _field(
                'cyl',
                label: context.tr(pl: 'Gaz w butli', en: 'Gas per cylinder'),
                unit: 'm³',
                value: r.cylinderM3,
                helper: context.tr(
                    pl: '50 L × 200 bar ≈ 10 m³', en: '50 L × 200 bar ≈ 10 m³'),
                validate: (v) => v != null && v <= 0
                    ? context.tr(pl: 'Więcej niż 0', en: 'Above 0')
                    : null,
                onChanged: (v) {
                  if (v != null && v > 0) _rates(r.copyWith(cylinderM3: v));
                },
              ),
            ),
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(
              pl: 'Badania nieniszczące', en: 'Non-destructive testing'),
          subtitle: context.tr(
              pl: 'Procent złączy do badania (zaokrąglany w górę) i cena za złącze.',
              en: 'Share of joints tested (rounded up) and price per joint.'),
          children: [
            for (final m in NdtMethod.values) ...[
              FieldPair(
                left: _field(
                  'ndt-pct-${m.code}',
                  label: '${m.code} · ${en ? m.labelEn : m.labelPl}',
                  unit: '%',
                  value: r.ndtOf(m).percent,
                  validate: (v) =>
                      v != null && (v < 0 || v > 100) ? '0–100' : null,
                  onChanged: (v) {
                    if (v != null && v >= 0 && v <= 100) {
                      _rates(r.copyWith(ndt: {
                        ...r.ndt,
                        m: r.ndtOf(m).copyWith(percent: v),
                      }));
                    }
                  },
                ),
                right: _field(
                  'ndt-price-${m.code}',
                  label: context.tr(
                      pl: '${m.code} za złącze', en: '${m.code} per joint'),
                  unit: 'zł',
                  value: r.ndtOf(m).pricePerJoint,
                  validate: _unitRateError,
                  onChanged: (v) {
                    if (v != null && v >= 0) {
                      _rates(r.copyWith(ndt: {
                        ...r.ndt,
                        m: r.ndtOf(m).copyWith(pricePerJoint: v),
                      }));
                    }
                  },
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
        QuoteSection(
          adaptToDark: true,
          title:
              context.tr(pl: 'Narzut, zysk, VAT', en: 'Overhead, profit, VAT'),
          children: [
            FieldPair(
              left: _field(
                'overhead',
                label: context.tr(pl: 'Koszty ogólne', en: 'Overhead'),
                unit: '%',
                value: r.overheadPct,
                helper: context.tr(
                    pl: 'Od kosztów bezpośrednich: ZUS, auto, sprzęt, biuro',
                    en: 'On direct costs: insurance, van, equipment, office'),
                validate: (v) =>
                    v != null && (v < 0 || v > 300) ? '0–300' : null,
                onChanged: (v) {
                  if (v != null && v >= 0 && v <= 300) {
                    _rates(r.copyWith(overheadPct: v));
                  }
                },
              ),
              right: _field(
                'margin',
                label: context.tr(pl: 'Zysk', en: 'Profit'),
                unit: '%',
                value: r.marginPct,
                helper: context.tr(
                    pl: 'Od kosztów z kosztami ogólnymi',
                    en: 'On costs including overhead'),
                validate: (v) =>
                    v != null && (v < 0 || v > 300) ? '0–300' : null,
                onChanged: (v) {
                  if (v != null && v >= 0 && v <= 300) {
                    _rates(r.copyWith(marginPct: v));
                  }
                },
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final v in QuoteVat.values)
                  ChoiceChip(
                    key: ValueKey('vat-${v.code}'),
                    label: Text('VAT ${v.label}'),
                    selected: r.vat == v,
                    onSelected: (_) => _rates(r.copyWith(vat: v)),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                  pl: '„np." — usługa dla firmy z innego kraju UE (odwrotne '
                      'obciążenie u nabywcy); „zw." — zwolnienie podmiotowe. '
                      'Stawkę potwierdź z księgowością.',
                  en: '"np." — service for a business in another EU country '
                      '(reverse charge); "zw." — small-business exemption. '
                      'Confirm the rate with your accountant.'),
              style: TextStyle(fontSize: 11.5, color: context.calcTextMut),
            ),
            const SizedBox(height: 12),
            _field(
              'di-rate',
              allowEmpty: true,
              label: context.tr(pl: 'Stawka za DI', en: 'Rate per DI'),
              unit: 'zł/DI',
              value: r.marketDiRate == 0 ? null : r.marketDiRate,
              helper: context.tr(
                  pl: 'Opcjonalna cena za cal-średnicę do porównania. Nie zmienia wyceny.',
                  en: 'Optional market rate per diameter-inch for comparison only.'),
              validate: _unitRateError,
              onChanged: (v) {
                if (v == null || v >= 0) {
                  _rates(r.copyWith(marketDiRate: v ?? 0));
                }
              },
            ),
          ],
        ),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            key: const ValueKey('profiles'),
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(
              context.tr(pl: 'Założenia procesów', en: 'Process assumptions'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              context.tr(
                  pl: 'Wydajność, uzysk, jarzenie łuku. Skalibruj na swojej brygadzie.',
                  en: 'Deposition, efficiency, arc duty. Calibrate on your crew.'),
              style: TextStyle(fontSize: 12, color: context.calcTextMut),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
            children: [for (final p in used) _profileEditor(p)],
          ),
        ),
        if (_drafts.hasErrors)
          QuoteNotice(
            adaptToDark: true,
            icon: Icons.error_outline,
            color: context.calcFail,
            text: context.tr(
                pl: 'Popraw pola · ${_drafts.labels}',
                en: 'Check fields · ${_drafts.labels}'),
          ),
        FieldPair(
          left: OutlinedButton.icon(
            key: const ValueKey('load-my-rates'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _saving ? null : _loadMine,
            icon: const Icon(Icons.download_outlined),
            label: Text(context.tr(pl: 'Wczytaj moje', en: 'Load mine')),
          ),
          right: FilledButton.tonalIcon(
            key: const ValueKey('save-my-rates'),
            style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _saving || _drafts.hasErrors ? null : _saveAsMine,
            icon: const Icon(Icons.bookmark_add_outlined),
            label: Text(
                context.tr(pl: 'Zapamiętaj jako moje', en: 'Save as mine')),
          ),
        ),
      ],
    );
  }
}
