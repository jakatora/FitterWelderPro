// „Ile muszę brać za godzinę?" — minimalna stawka z kosztów firmy, podatku
// i godzin, które naprawdę da się zafakturować. Otwarta z wyceny zwraca
// stawkę (Navigator.pop) do pola „Stawka spawacza".

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';
import '../../widgets/local_record_scope.dart';

import '../../domain/quotes/hourly_rate.dart';
import '../../domain/quotes/quote_calculator.dart'
    show formatPln, formatQty, toGrosze, formatQuoteInput;
import '../../i18n/app_language.dart';
import '../../services/quote_settings.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/readout.dart';
import 'quote_widgets.dart';

class HourlyRatePage extends StatelessWidget {
  /// `true` — strona otwarta z wyceny / ustawień: pokazuje „Użyj tej
  /// stawki" i zwraca ją przez Navigator.pop.
  final bool pickMode;
  final HourlyRateStore store;

  const HourlyRatePage({
    super.key,
    this.pickMode = false,
    this.store = const HourlyRateStore(),
  });

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: !pickMode,
        builder: (_, session) =>
            _HourlyRateForm(store: store, pickMode: pickMode, session: session),
      );
}

class _HourlyRateForm extends StatefulWidget {
  const _HourlyRateForm(
      {required this.store, required this.pickMode, required this.session});
  final HourlyRateStore store;
  final bool pickMode;
  final LocalRecordSession session;

  @override
  State<_HourlyRateForm> createState() => _HourlyRatePageState();
}

class _HourlyRatePageState extends State<_HourlyRateForm> {
  HourlyRateInput _in = const HourlyRateInput();
  bool _loading = true;
  bool _loadFailed = false;
  bool _damaged = false;
  final _anchors = <String, GlobalKey>{};
  final _taxByBase = <TaxBase, double>{};
  void _switchTaxBase(TaxBase base) {
    if (_in.taxBase == base) return;
    _taxByBase[_in.taxBase] = _in.taxPct;
    _taxPreset(base, _taxByBase[base] ?? (base == TaxBase.income ? 19 : 8.5));
  }

  int _revision = 0;
  int _enqueued = 0;
  Future<void> _writes = Future.value();
  Timer? _save;
  int _gen = 0;
  bool _applying = false;
  final _invalid = <String, String>{};
  final _summary = GlobalKey();
  int _taxGeneration = 0;
  void _taxPreset(TaxBase base, double rate) {
    _taxGeneration++;
    _invalid.remove('tax');
    _set(_in.copyWith(taxBase: base, taxPct: rate));
  }

  Future<void> _apply(double rate) async {
    if (_applying || !widget.session.isCurrent || _invalid.isNotEmpty) return;
    _save?.cancel();
    FocusScope.of(context).unfocus();
    setState(() => _applying = true);
    // Flush this revision through the same writer as autosave, including
    // unedited defaults. A second write could otherwise finish out of order.
    if (_revision == 0) _revision++;
    _saveLatest();
    await _writes;
    if (!mounted || !widget.session.isCurrent) return;
    setState(() => _applying = false);
    if (_enqueued != _revision ||
        _invalid.isNotEmpty ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    Haptic.saved();
    Navigator.of(context).pop(rate);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _save?.cancel();
    _saveLatest();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      HourlyRateInput value;
      var damaged = false;
      try {
        value = await widget.store.load();
      } on FormatException {
        value = const HourlyRateInput();
        damaged = true;
      }
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _in = value;
        _damaged = damaged;
        _loading = false;
        _loadFailed = false;
        _gen++;
      });
    } catch (_) {
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  void _saveLatest() {
    final revision = _revision, session = widget.session;
    if (_enqueued == revision ||
        !session.isCurrent ||
        _invalid.isNotEmpty ||
        computeHourlyRate(_in).problem != null) {
      return;
    }
    final value = _in, store = widget.store;
    _enqueued = revision;
    _writes = _writes.then((_) async {
      if (!session.isCurrent || revision != _revision || _invalid.isNotEmpty) {
        return;
      }
      try {
        await store.save(value);
        if (mounted && session.isCurrent && _damaged) {
          setState(() => _damaged = false);
        }
      } catch (_) {
        if (!mounted || !session.isCurrent || revision != _revision) return;
        _enqueued = -1;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się zapisać stawki.',
              en: 'Could not save the rate.')),
          action: SnackBarAction(
              label: context.tr(pl: 'Ponów', en: 'Retry'),
              onPressed: () {
                if (mounted && session.isCurrent) _saveLatest();
              }),
        ));
      }
    });
  }

  void _set(HourlyRateInput i) {
    setState(() {
      _in = i;
      _revision++;
    });
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 500), _saveLatest);
  }

  Key _k(String id) =>
      ValueKey('hr-$id-${id == 'tax' ? _gen + _taxGeneration : _gen}');

  Widget _num(String id, String label, double value, ValueChanged<double> set,
          {String? unit, String? helper, double max = 1e9, int decimals = 2}) =>
      KeyedSubtree(
          key: _anchors.putIfAbsent(id, () => GlobalKey()),
          child: QuoteNumberField(
            key: _k(id),
            label: label,
            value: value,
            unit: unit,
            helper: helper,
            decimals: decimals,
            preservePrecision: true,
            onInvalidInput: () {
              _save?.cancel();
              setState(() => _invalid[id] = label);
            },
            validate: (v) {
              if (v == null) return null;
              if (id == 'tax' && v >= 100) {
                return context.tr(
                    pl: 'Wpisz mniej niż 100%', en: 'Enter less than 100%');
              }
              if (id == 'off' && v >= 52) {
                return context.tr(
                    pl: 'Wpisz mniej niż 52 tygodnie',
                    en: 'Enter less than 52 weeks');
              }
              if (v <= 0 && const {'hours', 'util', 'days'}.contains(id)) {
                return context.tr(
                    pl: 'Wpisz wartość większą od zera',
                    en: 'Enter a value above zero');
              }
              return v < 0 || v > max
                  ? context.tr(
                      pl: 'Zakres od 0 do ${formatQty(max)}',
                      en: 'Enter 0 to ${formatQty(max, english: true)}')
                  : null;
            },
            onChanged: (v) {
              if (v == null || v < 0 || v > max) return;
              _invalid.remove(id);
              set(v);
            },
          ));

  void _showField(String? id) {
    FocusScope.of(context).unfocus();
    final target = _anchors[id]?.currentContext ?? _summary.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target,
          alignment: id == null ? 0 : .18,
          duration: const Duration(milliseconds: 260));
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    if (_loading || _loadFailed) {
      return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(context.tr(
                pl: 'Ile brać za godzinę?', en: 'What to charge per hour?'))),
        body: WorkspaceBody(
            child: Center(
                child: _loading
                    ? CircularProgressIndicator(color: context.calcArc)
                    : Padding(
                        padding: const EdgeInsets.all(20),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(context.tr(
                              pl: 'Nie udało się odczytać zapisanych stawek.',
                              en: 'Could not load the saved rates.')),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                              icon: const Icon(Icons.refresh),
                              onPressed: () {
                                setState(() => _loading = true);
                                unawaited(_load());
                              },
                              label: Text(context.tr(
                                  pl: 'Spróbuj ponownie', en: 'Try again'))),
                        ])))),
      );
    }
    final r = computeHourlyRate(_in);
    final ok = r.problem == null && _invalid.isEmpty;
    final dayHours = formatQuoteInput(_in.hoursPerDay, en: en);
    final dayUnit = MediaQuery.textScalerOf(context).scale(14) > 18
        ? '$dayHours\u00a0h'
        : '$dayHours h';
    String hours(double v) => v > 0 && v < .005
        ? (en ? '< 0.01' : '< 0,01')
        : formatQty(v, english: en);
    final paid = hours(r.billableHours);
    final available = hours(r.availableHours);
    final unpaid = hours(r.availableHours - r.billableHours);
    final reserve = formatQuoteInput(_in.reservePct, en: en);
    final firstError = _invalid.keys.firstOrNull;
    final fieldError = _invalid.isEmpty
        ? null
        : context.tr(
            pl: 'Sprawdź pole „${_invalid.values.first}”. Po poprawce stawka przeliczy się automatycznie.',
            en: 'Check “${_invalid.values.first}”. The rate will update after you correct it.');
    final presets = _in.taxBase == TaxBase.income
        ? const [12.0, 19.0, 32.0]
        : const [5.5, 8.5, 12.0, 15.0];
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Ile brać za godzinę?', en: 'What to charge per hour?')),
      ),
      body: WorkspaceBody(
        child: AbsorbPointer(
            absorbing: _applying,
            child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                    16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      QuoteSection(
                        adaptToDark: true,
                        key: _summary,
                        title: context.tr(pl: 'Wynik', en: 'Result'),
                        children: [
                          if (_damaged)
                            QuoteNotice(
                              key: const ValueKey('hr-damaged'),
                              adaptToDark: true,
                              text: context.tr(
                                  pl: 'Zapis jest uszkodzony. Widać dane przykładowe. Sprawdź je przed użyciem. Przy zapisie zachowamy kopię poprzednich danych.',
                                  en: 'The saved data is damaged. Check these example values before use. Saving will keep a copy of the old data.'),
                            ),
                          if (!ok) ...[
                            QuoteNotice(
                              adaptToDark: true,
                              color: context.calcFail,
                              icon: Icons.error_outline,
                              text: fieldError ??
                                  switch (r.problem!) {
                                    HourlyRateProblem.noHours => context.tr(
                                        pl: 'Brak godzin do zafakturowania — sprawdź dni, godziny i wykorzystanie.',
                                        en: 'No billable hours — check days, hours and utilisation.'),
                                    HourlyRateProblem.taxTooHigh => context.tr(
                                        pl: 'Stopa podatku musi być poniżej 100%.',
                                        en: 'The tax rate must be below 100%.'),
                                    HourlyRateProblem.rateTooHigh => context.tr(
                                        pl: 'Stawka przekracza limit wyceny. Sprawdź liczbę godzin płatnych i koszty.',
                                        en: 'The rate exceeds the quote limit. Check billable hours and costs.'),
                                    HourlyRateProblem.outOfRange => context.tr(
                                        pl: 'Dane poza zakresem. Sprawdź czas pracy i koszty.',
                                        en: 'Inputs out of range. Check working time and costs.'),
                                    HourlyRateProblem.negative => context.tr(
                                        pl: 'Kwoty nie mogą być ujemne.',
                                        en: 'Amounts cannot be negative.'),
                                  },
                            ),
                            TextButton.icon(
                                key: const ValueKey('hr-fix'),
                                onPressed: () =>
                                    _showField(firstError ?? 'util'),
                                icon: const Icon(Icons.edit_outlined),
                                label: Text(context.tr(
                                    pl: 'Przejdź do pola', en: 'Go to field'))),
                          ] else ...[
                            Readout(
                              adaptiveSurface: true,
                              label: context.tr(
                                  pl: 'Stawka minimalna', en: 'Minimum rate'),
                              value: formatPln(toGrosze(r.recommendedRate),
                                  withUnit: false, english: en),
                              unit: context.tr(
                                  pl: 'zł / h netto · z rezerwą $reserve%',
                                  en: 'zł / h net · incl. $reserve% reserve'),
                              hot: true,
                            ),
                            const SizedBox(height: 12),
                            MoneyRow(
                              adaptToDark: true,
                              english: en,
                              alignAmountEnd: true,
                              label: context.tr(
                                  pl: 'Próg bez rezerwy',
                                  en: 'Break-even (no reserve)'),
                              grosze: toGrosze(r.breakEvenRate),
                            ),
                            MoneyRow(
                              adaptToDark: true,
                              english: en,
                              alignAmountEnd: true,
                              label: context.tr(
                                  pl: 'Dniówka ($dayUnit)',
                                  en: 'Day rate ($dayUnit)'),
                              grosze: toGrosze(r.dayRate),
                            ),
                            MoneyRow(
                              adaptToDark: true,
                              english: en,
                              alignAmountEnd: true,
                              label: context.tr(
                                  pl: 'Przychód potrzebny w miesiącu',
                                  en: 'Revenue needed per month'),
                              grosze: toGrosze(r.requiredRevenue),
                            ),
                            MoneyRow(
                              adaptToDark: true,
                              english: en,
                              alignAmountEnd: true,
                              label: context.tr(
                                  pl: 'w tym koszty firmy',
                                  en: 'of which business costs'),
                              grosze: toGrosze(r.fixedCosts),
                            ),
                            MoneyRow(
                              adaptToDark: true,
                              english: en,
                              alignAmountEnd: true,
                              label: context.tr(
                                  pl: 'w tym podatek', en: 'of which tax'),
                              grosze: toGrosze(r.tax),
                            ),
                            const SizedBox(height: 14),
                            Text(
                                context.tr(
                                    pl: 'Godziny płatne w miesiącu',
                                    en: 'Monthly billable hours'),
                                style: TextStyle(
                                    color: context.calcTextSec,
                                    fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            Text(
                                context.tr(
                                    pl: '$paid z $available h',
                                    en: '$paid of $available h'),
                                key: const ValueKey('hr-paid'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 18,
                                    color: context.calcArc)),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                                value: _in.utilizationPct / 100,
                                minHeight: 7,
                                borderRadius: BorderRadius.circular(4),
                                color: context.calcArc,
                                backgroundColor: context.calcBorder,
                                semanticsLabel: context.tr(
                                    pl: 'Udział płatnych godzin',
                                    en: 'Billable share')),
                            const SizedBox(height: 8),
                            Text(
                              context.tr(
                                  pl: 'Średnio $unpaid h poza fakturą. Próg bez rezerwy pokrywa koszty, podatek i zakładany dochód.',
                                  en: '$unpaid h unbilled on average. Break-even covers costs, tax and your target income.'),
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color: context.calcTextSec,
                                  height: 1.4),
                            ),
                            if (widget.pickMode) ...[
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                key: const ValueKey('hr-apply'),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10, horizontal: 14),
                                  minimumSize: const Size.fromHeight(52),
                                  backgroundColor: kArc,
                                  foregroundColor: kOnArc,
                                ),
                                onPressed: _applying
                                    ? null
                                    : () => _apply(r.quoteRate),
                                icon: const Icon(Icons.check),
                                label: Text(
                                  context.tr(
                                      pl: 'Użyj ${formatQty(r.quoteRate)} zł/h w wycenie',
                                      en: 'Use ${formatQuoteInput(r.quoteRate, en: true)} zł/h in the quote'),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ],
                        ],
                      ),
                      QuoteSection(
                        adaptToDark: true,
                        title: context.tr(
                            pl: 'Ile chcesz mieć', en: 'What you want to keep'),
                        children: [
                          _num(
                              'net',
                              context.tr(
                                  pl: 'Na rękę miesięcznie',
                                  en: 'Take-home per month'),
                              _in.netIncome,
                              (v) => _set(_in.copyWith(netIncome: v)),
                              unit: 'zł',
                              decimals: 0),
                        ],
                      ),
                      QuoteSection(
                        adaptToDark: true,
                        title: context.tr(
                            pl: 'Koszty firmy miesięcznie',
                            en: 'Monthly business costs'),
                        subtitle: context.tr(
                            pl: 'Netto. ZUS i składkę zdrowotną wpisz swoje — zależą od roku i ulg.',
                            en: 'Net. Enter your own social and health contributions — they depend on the year and reliefs.'),
                        trailing: Text(
                            formatPln(toGrosze(r.fixedCosts), english: en),
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        children: [
                          for (final (i, c) in _in.costs.indexed) ...[
                            _num('cost-$i', en ? c.labelEn : c.labelPl,
                                c.monthly, (v) {
                              final list = [..._in.costs];
                              list[i] = c.withAmount(v);
                              _set(_in.copyWith(costs: list));
                            }, unit: 'zł', decimals: 0),
                            const SizedBox(height: 10),
                          ],
                        ],
                      ),
                      QuoteSection(
                        adaptToDark: true,
                        title: context.tr(
                            pl: 'Podatek dochodowy', en: 'Income tax'),
                        subtitle: _in.taxBase == TaxBase.income
                            ? context.tr(
                                pl:
                                    'Skala lub podatek liniowy. Liczymy od przychodu pomniejszonego o koszty.',
                                en:
                                    'Progressive or flat tax. Calculated on revenue minus costs.')
                            : context.tr(
                                pl: 'Ryczałt. Liczymy od całego przychodu.',
                                en: 'Lump sum. Calculated on total revenue.'),
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              ChoiceChip(
                                key: const ValueKey('hr-tax-income'),
                                label: Text(context.tr(
                                    pl: 'Od dochodu', en: 'On profit')),
                                selected: _in.taxBase == TaxBase.income,
                                onSelected: (_) {
                                  _switchTaxBase(TaxBase.income);
                                },
                              ),
                              ChoiceChip(
                                key: const ValueKey('hr-tax-revenue'),
                                label: Text(context.tr(
                                    pl: 'Od przychodu', en: 'On revenue')),
                                selected: _in.taxBase == TaxBase.revenue,
                                onSelected: (_) {
                                  _switchTaxBase(TaxBase.revenue);
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _num(
                              'tax',
                              context.tr(pl: 'Stopa podatku', en: 'Tax rate'),
                              _in.taxPct,
                              (v) => _set(_in.copyWith(taxPct: v)),
                              unit: '%',
                              max: 100),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              for (final p in presets)
                                ActionChip(
                                  label: Text('${formatQty(p, english: en)}%'),
                                  onPressed: () {
                                    _taxPreset(_in.taxBase, p);
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            context.tr(
                                pl: 'Stawkę (zwłaszcza ryczałtu dla Twojego PKD) potwierdź z księgowym.',
                                en: 'Confirm the rate (especially the lump-sum rate for your activity code) with your accountant.'),
                            style: TextStyle(
                                fontSize: 11.5, color: context.calcTextMut),
                          ),
                        ],
                      ),
                      QuoteSection(
                        adaptToDark: true,
                        title: context.tr(pl: 'Czas pracy', en: 'Working time'),
                        children: [
                          FieldPair(
                            left: _num(
                                'days',
                                context.tr(
                                    pl: 'Dni w miesiącu', en: 'Days per month'),
                                _in.workDaysPerMonth,
                                (v) => _set(_in.copyWith(workDaysPerMonth: v)),
                                max: 31,
                                decimals: 1),
                            right: _num(
                                'hours',
                                context.tr(
                                    pl: 'Godzin dziennie', en: 'Hours per day'),
                                _in.hoursPerDay,
                                (v) => _set(_in.copyWith(hoursPerDay: v)),
                                max: 24,
                                decimals: 1),
                          ),
                          const SizedBox(height: 10),
                          FieldPair(
                            left: _num(
                                'util',
                                context.tr(
                                    pl: 'Godziny fakturowane',
                                    en: 'Billable share'),
                                _in.utilizationPct,
                                (v) => _set(_in.copyWith(utilizationPct: v)),
                                unit: '%',
                                max: 100,
                                decimals: 0,
                                helper: context.tr(
                                    pl: 'Bez dojazdów, przestojów, papierów',
                                    en: 'Without travel, downtime, paperwork')),
                            right: _num(
                                'off',
                                context.tr(
                                    pl: 'Tygodnie bez zarobku',
                                    en: 'Weeks without pay'),
                                _in.weeksOff,
                                (v) => _set(_in.copyWith(weeksOff: v)),
                                max: 52,
                                decimals: 1,
                                helper: context.tr(
                                    pl: 'Urlop, choroba, święta, przerwy',
                                    en: 'Holiday, sickness, bank holidays, gaps')),
                          ),
                          const SizedBox(height: 10),
                          _num(
                              'reserve',
                              context.tr(
                                  pl: 'Rezerwa na ryzyko', en: 'Risk reserve'),
                              _in.reservePct,
                              (v) => _set(_in.copyWith(reservePct: v)),
                              unit: '%',
                              max: 200,
                              decimals: 0,
                              helper: context.tr(
                                  pl: 'Poprawki, zatory płatnicze, nieprzewidziane',
                                  en: 'Rework, late payments, the unexpected')),
                        ],
                      ),
                      Text(
                        context.tr(
                            pl: 'Przybliżenie: bez progów skali, ulg i zależności składki zdrowotnej od dochodu. '
                                'Ma pokazać, poniżej jakiej stawki robota przestaje się opłacać.',
                            en: 'An approximation: no tax brackets, reliefs or income-dependent health contribution. '
                                'It shows below which rate the job stops paying.'),
                        style: TextStyle(
                            fontSize: 11.5,
                            color: context.calcTextMut,
                            height: 1.4),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        key: const ValueKey('hr-show-result'),
                        onPressed: () => _showField(firstError),
                        icon: const Icon(Icons.arrow_upward),
                        label: Text(ok
                            ? context.tr(
                                pl:
                                    'Wynik · ${formatPln(toGrosze(r.recommendedRate))}/h',
                                en:
                                    'Result · ${formatPln(toGrosze(r.recommendedRate), english: true)}/h')
                            : fieldError ??
                                context.tr(
                                    pl: 'Sprawdź dane', en: 'Check inputs')),
                      ),
                    ]))),
      ),
    );
  }
}
