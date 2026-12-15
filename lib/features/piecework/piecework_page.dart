// Akord: ile zarobiłem — zarobek z dziennika spoin za okres (dziś, tydzień,
// miesiąc, poprzedni miesiąc, własny zakres) dla spawacza albo brygady:
// podstawa (DI albo sztuki), dopłaty, potrącenia za naprawy, minimum
// dzienne, zł/dzień i zł/h, porównanie z „Ile brać za godzinę". Ekran tylko
// CZYTA dziennik; stawki trzyma w SharedPreferences.

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';
import 'package:flutter/services.dart';

import '../../database/weld_journal_dao.dart';
import '../../domain/piecework/piecework.dart';
import '../../domain/progress/progress_report.dart'
    show progressNum, weldsCount;
import '../../domain/progress/work_calendar.dart';
import '../../domain/quotes/quote_calculator.dart' show formatPln, toGrosze;
import '../../domain/weld_journal/weld_dates.dart';
import '../../domain/weld_journal/weld_entry.dart';
import '../../i18n/app_language.dart';
import '../../screens/weld_journal_screen.dart' show WeldJournalScreen;
import '../../services/piecework_export.dart';
import '../../services/welder_identity.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../widgets/help_button.dart';
import '../../widgets/local_record_scope.dart';
import '../quotes/quote_widgets.dart';
import 'piecework_help.dart';
import 'piecework_store.dart';

/// Źródło spoin (domyślnie dziennik spoin) — wstrzykiwane w testach.
typedef PieceworkWeldSource = Future<List<WeldEntry>> Function();

Future<String?> _defaultIdentity() async =>
    (await WelderIdentityService.instance.get())?.stamp;

Future<void> _defaultShareText(String text, String subject) =>
    PieceworkExport.shareText(text, subject);

class PieceworkPage extends StatelessWidget {
  const PieceworkPage({
    super.key,
    this.clock,
    this.loadWelds,
    this.loadIdentity,
    this.loadHourlyMinimum,
    this.store,
    this.shareText,
    this.sharePdf,
  });

  /// Zegar — w testach stały dzień.
  final DateTime Function()? clock;
  final PieceworkWeldSource? loadWelds;

  /// Stempel „ja" (tożsamość spawacza na telefonie) albo null.
  final Future<String?> Function()? loadIdentity;

  /// Minimalna stawka z „Ile brać za godzinę" w groszach albo null.
  final Future<int?> Function()? loadHourlyMinimum;
  final PieceworkRatesStore? store;
  final PieceworkShareText? shareText;
  final PieceworkSharePdf? sharePdf;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        builder: (_, session) => _PieceworkBody(
          session: session,
          clock: clock,
          loadWelds: loadWelds ??
              () => WeldJournalDao(owner: session.captureOwner).listAll(),
          loadIdentity: loadIdentity ?? _defaultIdentity,
          loadHourlyMinimum: loadHourlyMinimum ?? loadSavedHourlyMinimum,
          store:
              store ?? PieceworkRatesStore(captureOwner: session.captureOwner),
          shareText: shareText ?? _defaultShareText,
          sharePdf: sharePdf ??
              (report, english) => PieceworkExport.sharePdf(report, english,
                  mayShare: () => session.isCurrent),
        ),
      );
}

class _PieceworkBody extends StatefulWidget {
  final LocalRecordSession session;
  final DateTime Function()? clock;
  final PieceworkWeldSource loadWelds;
  final Future<String?> Function() loadIdentity;
  final Future<int?> Function() loadHourlyMinimum;
  final PieceworkRatesStore store;
  final PieceworkShareText shareText;
  final PieceworkSharePdf sharePdf;

  const _PieceworkBody({
    required this.session,
    this.clock,
    required this.loadWelds,
    required this.loadIdentity,
    required this.loadHourlyMinimum,
    required this.store,
    required this.shareText,
    required this.sharePdf,
  });

  @override
  State<_PieceworkBody> createState() => _PieceworkPageState();
}

/// Wartość listy spawaczy oznaczająca całą brygadę.
const String _kCrew = '';

class _PieceworkPageState extends State<_PieceworkBody> {
  /// Nieusunięte wpisy dziennika.
  List<WeldEntry> _all = const [];
  PieceworkRates _rates = const PieceworkRates();
  bool _ratesDamaged = false;
  bool _ratesReadFailed = false;
  bool _ratesSaving = false;
  bool _ratesSaveFailed = false;
  int _ratesEditGeneration = 0;
  Future<void> _ratesSaveTail = Future<void>.value();
  PieceworkPeriod _period = PieceworkPeriod.month;
  DateTime? _customFrom;
  DateTime? _customTo;

  /// Stempel spawacza albo null — cała brygada.
  String? _welder;

  /// „Ja" w pisowni z dziennika (albo z profilu, gdy w dzienniku go nie ma).
  String? _me;
  int? _hourlyMin;
  double? _typedHours;
  int _hoursField = 0;
  final _invalid = <String, String>{};
  final _anchors = <String, GlobalKey>{};

  void _resetHours() {
    _typedHours = null;
    _invalid.remove('piecework-hours-$_hoursField');
    _anchors.remove('piecework-hours-$_hoursField');
    _hoursField++;
  }

  void _chooseWelder(String? value) {
    final next = value == _kCrew ? null : value;
    if (next == _welder || !widget.session.isCurrent) return;
    setState(() {
      _welder = next;
      _resetHours();
    });
  }

  Widget _number({
    required String id,
    required String label,
    required String unit,
    required double? value,
    required ValueChanged<double?> onChanged,
    required String? Function(double?) validate,
    bool allowEmpty = false,
    String? helper,
    int decimals = 2,
  }) =>
      KeyedSubtree(
          key: _anchors.putIfAbsent(id, () => GlobalKey()),
          child: QuoteNumberField(
            key: ValueKey(id),
            label: label,
            unit: unit,
            value: value,
            helper: helper,
            allowEmpty: allowEmpty,
            decimals: decimals,
            preservePrecision: true,
            validate: validate,
            onInvalidInput: () => setState(() => _invalid[id] = label),
            onChanged: (v) {
              if (_invalid.containsKey(id)) setState(() => _invalid.remove(id));
              onChanged(v);
            },
          ));

  Widget _fixInput() {
    final first = _invalid.entries.first;
    return OutlinedButton.icon(
      onPressed: () {
        final anchor = _anchors[first.key]?.currentContext;
        if (anchor != null) {
          Scrollable.ensureVisible(anchor,
              alignment: .1, duration: const Duration(milliseconds: 260));
        }
      },
      icon: const Icon(Icons.error_outline),
      style: OutlinedButton.styleFrom(foregroundColor: context.calcFail),
      label:
          Text(_tr('Popraw pole „${first.value}”', 'Correct “${first.value}”')),
    );
  }

  bool _loading = true;
  bool _failed = false;
  bool _exporting = false;

  DateTime get _now => (widget.clock ?? DateTime.now)();
  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    unawaited(_load(first: true));
  }

  Future<void> _load({bool first = false}) async {
    var failed = false;
    var all = const <WeldEntry>[];
    try {
      all = (await widget.loadWelds()).where((e) => !e.isDeleted).toList();
    } catch (e) {
      debugPrint('[piecework] journal load failed: $e');
      failed = true;
    }
    var rates = _rates;
    var damaged = _ratesDamaged;
    var readFailed = _ratesReadFailed;
    String? identity;
    var hourly = _hourlyMin;
    if (first) {
      final load = await widget.store.load();
      rates = load.rates;
      damaged = load.damaged;
      readFailed = load.readFailed;
      try {
        identity = (await widget.loadIdentity())?.trim();
      } catch (e) {
        debugPrint('[piecework] identity failed: $e');
      }
      try {
        hourly = await widget.loadHourlyMinimum();
      } catch (e) {
        debugPrint('[piecework] hourly rate failed: $e');
      }
    }
    if (!mounted || !widget.session.isCurrent) return;
    final stamps = pieceworkStamps(all);
    setState(() {
      _all = all;
      _failed = failed;
      _rates = rates;
      _ratesDamaged = damaged;
      _ratesReadFailed = readFailed;
      _hourlyMin = hourly;
      if (first) {
        final id = identity == null || identity.isEmpty ? null : identity;
        _me = id == null
            ? null
            : defaultPieceworkWelder(identityStamp: id, stamps: stamps);
        _welder = defaultPieceworkWelder(identityStamp: id, stamps: stamps);
      } else if (_welder != null &&
          _welder!.toLowerCase() != _me?.toLowerCase() &&
          !stamps.any((s) => s.toLowerCase() == _welder!.toLowerCase())) {
        // Stempla nie ma już w dzienniku (poprawiony, usunięte spoiny).
        _welder = null;
        _resetHours();
      }
      _loading = false;
    });
  }

  void _setRates(PieceworkRates r) {
    if (!widget.session.isCurrent) return;
    if (r == _rates) return;
    setState(() {
      if (r.mode != _rates.mode) {
        _invalid.remove('piecework-rate-${_rates.mode.code}');
      }
      if (r.wallRule != WallRule.mm) _invalid.remove('piecework-wall-mm-value');
      if (r.wallRule == WallRule.none) _invalid.remove('piecework-wall-pct');
      if (!r.repairPaid) _invalid.remove('piecework-repair-pct');
      _rates = r;
    });
    _queueRatesSave(r);
  }

  void _queueRatesSave(PieceworkRates rates) {
    final generation = ++_ratesEditGeneration;
    setState(() {
      _ratesSaving = true;
      _ratesSaveFailed = false;
    });
    _ratesSaveTail = _ratesSaveTail.then((_) async {
      if (!widget.session.isCurrent) return;
      try {
        await widget.store.save(rates, afterFailedRead: _ratesReadFailed);
        if (!mounted || !widget.session.isCurrent) return;
        setState(() {
          _ratesReadFailed = false;
          _ratesDamaged = false;
          if (generation == _ratesEditGeneration) {
            _ratesSaving = false;
            _ratesSaveFailed = false;
          }
        });
      } catch (e) {
        debugPrint('[piecework] save rates failed: $e');
        if (mounted &&
            widget.session.isCurrent &&
            generation == _ratesEditGeneration) {
          setState(() {
            _ratesSaving = false;
            _ratesSaveFailed = true;
          });
        }
      }
    });
  }

  void _setPeriod(PieceworkPeriod p, {DateTime? from, DateTime? to}) {
    if (!widget.session.isCurrent) return;
    if (p == _period &&
        (p != PieceworkPeriod.custom ||
            (from == _customFrom && to == _customTo))) {
      return;
    }
    setState(() {
      _period = p;
      if (from != null) _customFrom = from;
      if (to != null) _customTo = to;
      // Wpisane godziny dotyczyły poprzedniego okresu.
      _resetHours();
    });
  }

  Future<void> _pickCustom() async {
    final today = dayOnly(_now.toLocal());
    final r = pieceworkRange(_period, _now,
        customFrom: _customFrom, customTo: _customTo);
    final picked = await showDateRangePicker(
      context: context,
      builder: (_, child) => LocalRecordScope(
        restartOnAccountChange: false,
        originSession: widget.session,
        builder: (_, __) => child!,
      ),
      firstDate: DateTime(kMinWeldYear),
      lastDate: DateTime(today.year + 1, 12, 31),
      initialDateRange: DateTimeRange(start: r.from, end: r.to),
    );
    if (picked == null || !mounted || !widget.session.isCurrent) return;
    _setPeriod(PieceworkPeriod.custom,
        from: dayOnly(picked.start), to: dayOnly(picked.end));
  }

  Future<void> _openJournal() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const WeldJournalScreen()));
    if (!mounted || !widget.session.isCurrent) return;
    await _load();
  }

  PieceworkReport _report() {
    final result = computePiecework(
      entries: _all,
      rates: _rates,
      range: pieceworkRange(_period, _now,
          customFrom: _customFrom, customTo: _customTo),
      welder: _welder,
      today: dayOnly(_now.toLocal()),
    );
    return PieceworkReport(
      result: result,
      hours: pieceworkHours(
        typed: _typedHours,
        perDay: _welder == null ? null : _rates.hoursPerDay,
        days: result.daysWorked,
      ),
      hourlyMinGrosze: _welder == null ? null : _hourlyMin,
      generatedAt: _now,
    );
  }

  Future<void> _shareText(PieceworkReport r) async {
    if (_exporting || _invalid.isNotEmpty || !widget.session.isCurrent) return;
    final en = context.language == AppLanguage.en;
    final text = buildPieceworkText(r, en: en);
    final copied = _tr('Skopiowano zestawienie.', 'Summary copied.');
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _exporting = true);
    try {
      if (!kIsWeb) {
        try {
          await widget.shareText(text, PieceworkExport.subject(r, en: en));
          return;
        } catch (e) {
          debugPrint('[piecework] share failed: $e');
        }
      }
      if (!mounted || !widget.session.isCurrent) return;
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted || !widget.session.isCurrent) return;
      messenger.showSnackBar(SnackBar(content: Text(copied)));
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        messenger.showSnackBar(SnackBar(
            content: Text(_tr(
                'Nie udało się udostępnić zestawienia. Spróbuj ponownie.',
                'Could not share the summary. Please try again.'))));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _sharePdf(PieceworkReport r) async {
    if (_exporting || _invalid.isNotEmpty || !widget.session.isCurrent) return;
    final en = context.language == AppLanguage.en;
    final failed =
        _tr('Nie udało się przygotować PDF.', 'Could not prepare the PDF.');
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _exporting = true);
    try {
      await widget.sharePdf(r, en);
    } catch (e) {
      debugPrint('[piecework] pdf failed: $e');
      if (mounted && widget.session.isCurrent) {
        messenger.showSnackBar(SnackBar(content: Text(failed)));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(_tr('Akord: ile zarobiłem', 'Piecework: what I earned')),
        actions: [
          const HelpButton(help: kHelpPiecework),
          IconButton(
            key: const ValueKey('piecework-journal'),
            tooltip: _tr('Dziennik spoin', 'Weld journal'),
            icon: const Icon(Icons.article_outlined),
            onPressed: _loading ? null : _openJournal,
          ),
        ],
      ),
      body: WorkspaceBody(
          child: _loading
              ? Center(child: CircularProgressIndicator(color: context.calcArc))
              : (_failed ? _error() : _content(_report(), en))),
    );
  }

  Widget _error() => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            _tr('Nie udało się odczytać dziennika spoin.',
                'Could not read the weld journal.'),
            style:
                TextStyle(color: context.calcFail, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('piecework-retry'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: () {
              setState(() => _loading = true);
              unawaited(_load());
            },
            icon: const Icon(Icons.refresh),
            label: Text(_tr('Spróbuj ponownie', 'Try again')),
          ),
        ],
      );

  Widget _content(PieceworkReport report, bool en) => ListView(
        key: const ValueKey('piecework-list'),
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _scopeSection(report, en),
            _resultSection(report, en),
            _ratesSection(en),
            _shareSection(report, en),
            Text(
              pieceworkDefinitions(en: en).map((d) => '• $d').join('\n'),
              style: TextStyle(
                  fontSize: 11.5, color: context.calcTextMut, height: 1.4),
            ),
          ])
        ],
      );

  // ─── Okres i spawacz ───────────────────────────────────────────────────

  Widget _scopeSection(PieceworkReport report, bool en) {
    final stamps = pieceworkStamps(_all);
    final me = _me;
    final current = _welder ?? _kCrew;
    final others = [
      for (final s in stamps)
        if (s.toLowerCase() != me?.toLowerCase()) s,
    ];
    final known = {
      _kCrew,
      if (me != null) me,
      ...others,
    };
    final r = report.result.range;
    return QuoteSection(
      adaptToDark: true,
      title: _tr('Okres i spawacz', 'Period and welder'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final p in PieceworkPeriod.values)
              ChoiceChip(
                key: ValueKey('piecework-period-${p.name}'),
                label: Text(p == PieceworkPeriod.custom &&
                        _period == PieceworkPeriod.custom
                    ? '${isoDate(r.from)} – ${isoDate(r.to)}'
                    : pieceworkPeriodLabel(p, en: en)),
                selected: _period == p,
                onSelected: (_) {
                  if (p == PieceworkPeriod.custom) {
                    unawaited(_pickCustom());
                  } else {
                    _setPeriod(p);
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        KeyedSubtree(
          key: const ValueKey('piecework-welder'),
          child: DropdownButtonFormField<String>(
            key: ValueKey('piecework-welder-$current'),
            initialValue: known.contains(current) ? current : _kCrew,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: _tr('Spawacz', 'Welder'),
              border: const OutlineInputBorder(),
            ),
            itemHeight: null,
            selectedItemBuilder: (context) => [
              if (me != null)
                Text('${_tr('Ja', 'Me')} ($me)',
                    overflow: TextOverflow.ellipsis),
              Text(_tr('Cała brygada', 'Whole crew')),
              for (final s in others) Text(s, overflow: TextOverflow.ellipsis),
            ],
            items: [
              if (me != null)
                DropdownMenuItem(
                  value: me,
                  child: Text('${_tr('Ja', 'Me')} ($me)',
                      overflow: TextOverflow.ellipsis),
                ),
              DropdownMenuItem(
                value: _kCrew,
                child: Text(_tr('Cała brygada (każda spoina raz)',
                    'Whole crew (each weld once)')),
              ),
              for (final s in others)
                DropdownMenuItem(
                    value: s, child: Text(s, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: _chooseWelder,
          ),
        ),
      ],
    );
  }

  // ─── Wynik ─────────────────────────────────────────────────────────────

  Widget _resultSection(PieceworkReport report, bool en) {
    if (_all.isEmpty) {
      return QuoteSection(
        adaptToDark: true,
        title: _tr('Zarobek', 'Earnings'),
        children: [
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-empty'),
            text: _tr(
                'Dodaj pierwszą spoinę do dziennika. Tutaj zobaczysz zarobek za wybrany okres według swoich stawek.',
                'Add your first weld to the journal. Your earnings for the selected period will appear here using your rates.'),
          ),
          Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('piecework-open-empty-journal'),
                onPressed: _openJournal,
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(_tr('Otwórz dziennik spoin', 'Open weld journal')),
              )),
        ],
      );
    }
    final r = report.result;
    final cmp = hourlyCompareText(report, en: en);
    final perHour = report.perHourGrosze;
    final notes = pieceworkNotes(r, en: en);
    return QuoteSection(
      adaptToDark: true,
      title: _tr('Zarobek', 'Earnings'),
      subtitle: '${report.periodText(en: en)} · ${report.welderText(en: en)}',
      children: [
        if (r.isEmpty && r.skippedNoOd.isEmpty)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-none'),
            text: _tr(
                'Brak spoin w tym okresie dla wybranego spawacza. Zmień okres '
                    'albo spawacza.',
                'No welds in this period for the chosen welder. Change the '
                    'period or the welder.'),
          ),
        if (_invalid.isNotEmpty)
          _fixInput()
        else ...[
          _TotalReadout(
            key: const ValueKey('piecework-total'),
            label: _tr('Akord brutto', 'Piecework, gross'),
            value: formatPln(r.totalGrosze),
            unit:
                '${weldsCount(r.welds, en: en)} · ${pieceworkDiText(r, en: en)}',
          ),
          const SizedBox(height: 12),
          for (final row in pieceworkRows(r, en: en))
            _AmountRow(
              key: ValueKey('piecework-row-${row.id}'),
              label: row.label,
              grosze: row.grosze,
            ),
          Divider(color: context.calcBorder, height: 16),
          _AmountRow(
            key: const ValueKey('piecework-row-total'),
            label: _tr('Razem (przed podatkiem)', 'Total (before tax)'),
            grosze: r.totalGrosze,
            strong: true,
          ),
          if (r.lines.isNotEmpty)
            _WeldBreakdown(
              key: ValueKey((r.welder, _period, _customFrom, _customTo)),
              result: r,
              en: en,
            ),
          const SizedBox(height: 10),
          _Tiles(children: [
            FactTile(
              adaptToDark: true,
              key: const ValueKey('piecework-per-day'),
              icon: Icons.today,
              label: _tr('Średnio na dzień', 'Average per day'),
              value: r.perDayGrosze == null ? '—' : formatPln(r.perDayGrosze!),
              sub: '${_tr('dni z wpisami', 'days with entries')}: '
                  '${r.daysWorked}',
            ),
            FactTile(
              adaptToDark: true,
              key: const ValueKey('piecework-per-hour'),
              icon: Icons.schedule,
              label: _tr('Na godzinę', 'Per hour'),
              value: perHour == null ? '—' : formatPln(perHour),
              sub: hoursText(report, en: en) ??
                  _tr('wpisz godziny poniżej', 'enter the hours below'),
            ),
          ]),
          if (cmp != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                cmp,
                key: const ValueKey('piecework-hourly-compare'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: perHour! >= report.hourlyMinGrosze!
                      ? context.calcPass
                      : context.calcWarn,
                ),
              ),
            ),
        ],
        const SizedBox(height: 12),
        _number(
          id: 'piecework-hours-$_hoursField',
          label: _tr('Godziny w okresie (opcjonalnie)',
              'Hours in the period (optional)'),
          unit: 'h',
          value: _typedHours,
          allowEmpty: true,
          decimals: 1,
          helper: _welder == null
              ? _tr(
                  'Wpisz sumę roboczogodzin całej brygady. Nie używamy indywidualnej dniówki.',
                  'Enter total person-hours for the whole crew. Individual hours per day do not apply.')
              : _tr(
                  'Z karty pracy. Puste = „godzin dziennie" ze stawek × dni z wpisami.',
                  'From the timesheet. Empty = "hours per day" from the rates × days with entries.'),
          validate: (x) => x != null && x <= 0
              ? _tr('Wpisz liczbę większą od zera', 'Enter a number above zero')
              : null,
          onChanged: (x) =>
              setState(() => _typedHours = x != null && x > 0 ? x : null),
        ),
        if (r.skippedNoOd.isNotEmpty) _skipped(r, en),
        for (final n in notes)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(n,
                style: TextStyle(fontSize: 12, color: context.calcWarn)),
          ),
      ],
    );
  }

  Widget _skipped(PieceworkResult r, bool en) {
    final list = r.skippedNoOd;
    const shown = 30;
    return Padding(
      key: const ValueKey('piecework-skipped'),
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QuoteNotice(
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.report_problem_outlined,
            text: _tr(
                'Pominięte — brak wymiaru (OD): ${weldsCount(list.length, en: en)}. '
                    'Kwota ich NIE zawiera. Uzupełnij OD w dzienniku spoin — '
                    'DI nie jest zgadywane.',
                'Skipped — no size (OD): ${weldsCount(list.length, en: en)}. '
                    'The amount does NOT include them. Fill in the OD in the '
                    'weld journal — DI is never guessed.'),
          ),
          for (final e in list.take(shown))
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                '• ${skippedWeldLine(e)}',
                key: ValueKey('piecework-skipped-${e.id}'),
                style: TextStyle(fontSize: 12.5, color: context.calcText),
              ),
            ),
          if (list.length > shown)
            Text('… +${list.length - shown}',
                style: TextStyle(fontSize: 12.5, color: context.calcTextSec)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('piecework-fix-journal'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _openJournal,
            icon: const Icon(Icons.edit_note),
            label: Text(
                _tr('Uzupełnij w dzienniku spoin', 'Fill in the weld journal')),
          ),
        ],
      ),
    );
  }

  // ─── Stawki ────────────────────────────────────────────────────────────

  String? _precisionError(double? value) =>
      value != null && toGrosze(value) / 100 != value
          ? _tr('Maks. 2 miejsca po przecinku', 'Use up to 2 decimal places')
          : null;

  String? _rateError(double? x) =>
      x != null && (x < 0 || x > kPieceworkMaxRateGrosze / 100)
          ? _tr('Od 0 do 100 000 zł', 'From 0 to 100,000 zł')
          : _precisionError(x);

  String? _pctError(double? x, {double max = 1000}) =>
      x != null && (x < 0 || x > max)
          ? _tr('Od 0 do ${progressNum(max, en: false)} %',
              'From 0 to ${progressNum(max, en: true)} %')
          : _precisionError(x);

  Widget _pct(String key, String label, int bp, ValueChanged<int> onBp,
          {double max = 1000, String? helper}) =>
      _number(
        id: key,
        label: label,
        unit: '%',
        value: bp / 100,
        helper: helper,
        validate: (x) => _pctError(x, max: max),
        onChanged: (x) {
          if (x == null || _pctError(x, max: max) != null) return;
          onBp(bpFromPct(x));
        },
      );

  Widget _chip<T>(String key, T value, T selected, String label,
          ValueChanged<T> onTap) =>
      ChoiceChip(
        key: ValueKey(key),
        label: Text(label),
        selected: value == selected,
        onSelected: (_) => onTap(value),
      );

  Widget _sub(String text) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 8),
        child: Text(text,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: context.calcText)),
      );

  Widget _ratesSection(bool en) {
    final r = _rates;
    return QuoteSection(
      adaptToDark: true,
      key: const ValueKey('piecework-rates'),
      title: _tr('Stawki', 'Rates'),
      subtitle: _tr(
          'Kwoty przed podatkiem. Zmiany zapisują się na tym urządzeniu.',
          'Amounts before tax. Changes are saved on this device.'),
      children: [
        if (_ratesReadFailed)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-rates-read-failed'),
            color: context.calcFail,
            text: _tr(
                'Nie udało się odczytać zapisanych stawek. Widać wartości '
                    'domyślne; przy zmianie spróbujemy zachować poprzedni zapis.',
                'Saved rates could not be read. Default values are shown; '
                    'the previous record will be preserved before a change.'),
          )
        else if (_ratesDamaged)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-rates-damaged'),
            color: context.calcFail,
            text: _tr(
                'Zapisane stawki były uszkodzone — nieczytelne pola wróciły do '
                    'wartości domyślnych. Surowy zapis trafi pod '
                    '„${PieceworkRatesStore.corruptKey}" przy pierwszej zmianie.',
                'The saved rates were damaged — unreadable fields are back to '
                    'defaults. The raw record is kept under '
                    '"${PieceworkRatesStore.corruptKey}" on the first change.'),
          ),
        if (_ratesSaving)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-rates-saving'),
            text: _tr('Zapisywanie stawek…', 'Saving rates…'),
          ),
        if (_ratesSaveFailed) ...[
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('piecework-rates-save-failed'),
            color: context.calcFail,
            text: _tr(
                'Nie udało się zapisać stawek. Wynik używa bieżących, '
                    'niezapisanych kwot. Ponów zapis przed rozliczeniem.',
                'Rates could not be saved. The result uses current, unsaved '
                    'amounts. Retry saving before settlement.'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('piecework-rates-retry'),
            onPressed: () => _queueRatesSave(_rates),
            icon: const Icon(Icons.refresh),
            label: Text(_tr('Ponów zapis stawek', 'Retry saving rates')),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _chip(
                'piecework-mode-di',
                PieceworkMode.di,
                r.mode,
                _tr('Za cal-średnicę (DI)', 'Per dia-inch (DI)'),
                (m) => _setRates(r.copyWith(mode: m))),
            _chip(
                'piecework-mode-weld',
                PieceworkMode.weld,
                r.mode,
                _tr('Za spoinę', 'Per weld'),
                (m) => _setRates(r.copyWith(mode: m))),
          ],
        ),
        const SizedBox(height: 12),
        _number(
          id: 'piecework-rate-${r.mode.code}',
          label: _tr('Stawka', 'Rate'),
          unit: pieceworkRateUnit(r.mode, en: en),
          value: r.rateGrosze / 100,
          validate: _rateError,
          onChanged: (x) {
            if (x == null || x < 0) return;
            final g = toGrosze(x);
            if (g > kPieceworkMaxRateGrosze) return;
            _setRates(r.copyWith(rateGrosze: g));
          },
        ),
        _sub(_tr('Dopłaty — % podstawy, sumują się',
            'Surcharges — % of the base, they add up')),
        FieldPair(
          left: _pct('piecework-ss', _tr('Nierdzewna', 'Stainless'),
              r.stainlessBp, (v) => _setRates(r.copyWith(stainlessBp: v))),
          right: _pct(
              'piecework-other',
              _tr('Inne (Cr-Mo, Ni…)', 'Other (Cr-Mo, Ni…)'),
              r.otherMaterialBp,
              (v) => _setRates(r.copyWith(otherMaterialBp: v))),
        ),
        const SizedBox(height: 10),
        FieldPair(
          left: _pct('piecework-p2g', '${_tr('Pozycja', 'Position')} 2G',
              r.pos2gBp, (v) => _setRates(r.copyWith(pos2gBp: v))),
          right: _pct('piecework-p5g', '${_tr('Pozycja', 'Position')} 5G',
              r.pos5gBp, (v) => _setRates(r.copyWith(pos5gBp: v))),
        ),
        const SizedBox(height: 10),
        _pct('piecework-p6g', '${_tr('Pozycja', 'Position')} 6G', r.pos6gBp,
            (v) => _setRates(r.copyWith(pos6gBp: v)),
            helper: _tr('5G = też PF/PG/PH/PJ, 6G = H-L045/J-L045, 2G = PC.',
                '5G = also PF/PG/PH/PJ, 6G = H-L045/J-L045, 2G = PC.')),
        _sub(_tr('Gruba ścianka', 'Heavy wall')),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _chip(
                'piecework-wall-none',
                WallRule.none,
                r.wallRule,
                _tr('Bez dopłaty', 'No surcharge'),
                (w) => _setRates(r.copyWith(wallRule: w))),
            _chip('piecework-wall-sch80', WallRule.sch80, r.wallRule, 'Sch 80+',
                (w) => _setRates(r.copyWith(wallRule: w))),
            _chip(
                'piecework-wall-mm',
                WallRule.mm,
                r.wallRule,
                _tr('Od grubości (mm)', 'From thickness (mm)'),
                (w) => _setRates(r.copyWith(wallRule: w))),
          ],
        ),
        if (r.wallRule != WallRule.none) ...[
          const SizedBox(height: 10),
          if (r.wallRule == WallRule.mm) ...[
            _number(
              id: 'piecework-wall-mm-value',
              label: _tr('Ścianka od', 'Wall from'),
              unit: 'mm',
              value: r.wallMm,
              validate: (x) => x != null && (x <= 0 || x > kPieceworkMaxWallMm)
                  ? _tr('Od 0 do 200 mm', 'From 0 to 200 mm')
                  : null,
              onChanged: (x) {
                if (x == null || x <= 0 || x > kPieceworkMaxWallMm) return;
                _setRates(r.copyWith(wallMm: x));
              },
            ),
            const SizedBox(height: 10),
          ],
          _pct('piecework-wall-pct', _tr('Dopłata', 'Surcharge'), r.wallBp,
              (v) => _setRates(r.copyWith(wallBp: v)),
              helper: r.wallRule == WallRule.sch80
                  ? _tr(
                      'Grubość t z dziennika ≥ ścianki Sch 80 dla OD (nierdzewna: 80S).',
                      'Wall t from the journal ≥ the Sch 80 wall for the OD (stainless: 80S).')
                  : null),
        ],
        _sub(_tr('Naprawy', 'Repairs')),
        _pct(
            'piecework-reject',
            _tr('Potrącenie za odrzuconą spoinę',
                'Deduction for a rejected weld'),
            r.rejectBp,
            (v) => _setRates(r.copyWith(rejectBp: v)),
            max: 100,
            helper: _tr(
                '% wartości spoiny: 0 = płatna w całości, 100 = 0 zł. Odrzucona = '
                    'naprawa R1+ albo NOK.',
                '% of the weld value: 0 = paid in full, 100 = 0 zł. Rejected = '
                    'repair R1+ or NOK.')),
        SwitchListTile(
          key: const ValueKey('piecework-repair-paid'),
          contentPadding: EdgeInsets.zero,
          title: Text(_tr('Naprawa płatna osobno', 'Repair paid separately')),
          subtitle: Text(
            _tr('Za każdą naprawę (R1, R2…) % wartości spoiny.',
                'For each repair (R1, R2…) a % of the weld value.'),
            style: TextStyle(fontSize: 12, color: context.calcTextMut),
          ),
          value: r.repairPaid,
          onChanged: (x) => _setRates(r.copyWith(repairPaid: x)),
        ),
        if (r.repairPaid)
          _pct('piecework-repair-pct', _tr('Za naprawę', 'Per repair'),
              r.repairBp, (v) => _setRates(r.copyWith(repairBp: v))),
        _sub(_tr('Dzień pracy', 'Working day')),
        _number(
          id: 'piecework-min-day',
          label:
              _tr('Minimum dzienne (opcjonalnie)', 'Daily minimum (optional)'),
          unit: 'zł',
          value: r.minDayGrosze == null ? null : r.minDayGrosze! / 100,
          allowEmpty: true,
          helper: _tr(
              'Dzień ze spoinami poniżej minimum jest dopłacany. Tylko dla '
                  'jednego spawacza.',
              'A day with welds below the minimum is topped up. One welder '
                  'only.'),
          validate: _rateError,
          onChanged: (x) {
            if (x == null) {
              _setRates(r.copyWith(minDayGrosze: null));
              return;
            }
            final g = toGrosze(x);
            if (x < 0 || g > kPieceworkMaxRateGrosze) return;
            _setRates(r.copyWith(minDayGrosze: g));
          },
        ),
        const SizedBox(height: 10),
        _number(
          id: 'piecework-hpd',
          label:
              _tr('Godzin dziennie (opcjonalnie)', 'Hours per day (optional)'),
          unit: 'h',
          value: r.hoursPerDay,
          allowEmpty: true,
          decimals: 1,
          helper: _tr('Do zł/godzinę, gdy nie wpiszesz godzin okresu.',
              'For the per-hour figure when the period hours are empty.'),
          validate: (x) => x != null && (x <= 0 || x > kPieceworkMaxHoursPerDay)
              ? _tr('Od 0 do 24 h', 'From 0 to 24 h')
              : null,
          onChanged: (x) {
            if (x == null) {
              _setRates(r.copyWith(hoursPerDay: null));
              return;
            }
            if (x <= 0 || x > kPieceworkMaxHoursPerDay) return;
            _setRates(r.copyWith(hoursPerDay: x));
          },
        ),
      ],
    );
  }

  // ─── Udostępnianie ─────────────────────────────────────────────────────

  Widget _shareSection(PieceworkReport report, bool en) => QuoteSection(
        adaptToDark: true,
        title: _tr('Zestawienie', 'Summary'),
        subtitle: _tr(
            'Do sprawdzenia rozliczenia z firmą. PDF zawiera listę spoina po spoinie.',
            'To check the settlement with the company. The PDF lists every weld.'),
        children: [
          if (_invalid.isNotEmpty) ...[_fixInput(), const SizedBox(height: 10)],
          OutlinedButton.icon(
            key: const ValueKey('piecework-share-text'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _invalid.isNotEmpty || _exporting
                ? null
                : () => unawaited(_shareText(report)),
            icon: const Icon(Icons.sms_outlined),
            label: Text(_tr('Wyślij tekstem (SMS, WhatsApp)',
                'Send as text (SMS, WhatsApp)')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('piecework-share-pdf'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _invalid.isNotEmpty || _exporting
                ? null
                : () => unawaited(_sharePdf(report)),
            icon: _exporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.picture_as_pdf_outlined),
            label: Text(_tr('Zestawienie PDF', 'PDF summary')),
          ),
        ],
      );
}

/// The same weld amounts as the PDF, available without exporting anything.
class _WeldBreakdown extends StatefulWidget {
  final PieceworkResult result;
  final bool en;
  const _WeldBreakdown({required this.result, required this.en, super.key});

  @override
  State<_WeldBreakdown> createState() => _WeldBreakdownState();
}

class _WeldBreakdownState extends State<_WeldBreakdown> {
  static const _batch = 10;
  int _shown = _batch;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    final en = widget.en;
    final count = r.lines.length;
    final extra = count - _shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('piecework-details'),
          icon: Icon(_open ? Icons.expand_less : Icons.expand_more),
          style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, kMinTapTarget)),
          onPressed: () => setState(() {
            _open = !_open;
            _shown = _batch;
          }),
          label: Text(_open
              ? (en ? 'Hide details' : 'Ukryj szczegóły')
              : (en ? 'Weld by weld' : 'Spoina po spoinie')),
        ),
        if (_open) ...[
          for (final l in r.lines.take(_shown)) _line(context, l),
          if (extra > 0)
            TextButton(
              key: const ValueKey('piecework-more'),
              onPressed: () => setState(() => _shown += _batch),
              child: Text(en
                  ? 'Show more ($extra left)'
                  : 'Pokaż więcej (pozostało $extra)'),
            ),
          if (r.topUpGrosze > 0)
            _AmountRow(
                label: en ? 'Daily top-ups' : 'Dopłaty do minimum',
                grosze: r.topUpGrosze),
        ],
      ],
    );
  }

  Widget _line(BuildContext context, PieceworkLine l) {
    final w = l.weld;
    final en = widget.en;
    final info = [
      w.date.trim(),
      if (w.pipeName.trim().isNotEmpty) w.pipeName.trim(),
      if (w.projectName.trim().isNotEmpty) w.projectName.trim(),
      if (l.splitBetween > 1)
        en ? 'Share 1/${l.splitBetween}' : 'Udział 1/${l.splitBetween}',
      if (widget.result.rates.mode == PieceworkMode.di && l.weldDi != null)
        '${diNumberText(l.weldDi!, en: en, approx: l.diApprox)} DI',
    ];
    return Column(
      key: ValueKey('piecework-line-${w.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AmountRow(
            label: w.weldNo.trim().isEmpty
                ? (en ? 'Weld' : 'Spoina')
                : w.weldNo.trim(),
            grosze: l.netGrosze,
            strong: true),
        Text(info.join(' · '),
            style: TextStyle(fontSize: 13, color: context.calcTextSec)),
        if (l.deductionGrosze > 0 || l.repairPayGrosze > 0)
          Text(
              [
                '${en ? 'Value' : 'Wartość'} ${formatPln(l.valueGrosze)}',
                if (l.deductionGrosze > 0)
                  '${en ? 'Deduction' : 'Potrącenie'} ${formatPln(-l.deductionGrosze)}',
                if (l.repairPayGrosze > 0)
                  '${en ? 'Repairs' : 'Naprawy'} +${formatPln(l.repairPayGrosze)}',
              ].join('\n'),
              style: TextStyle(fontSize: 13, color: context.calcText)),
        Divider(height: 16, color: context.calcBorder),
      ],
    );
  }
}

/// Kwota główna ekranu w stylu [Readout] — liczba zmniejsza się, zamiast
/// łamać się w pół na wąskim telefonie z dużym tekstem.
class _TotalReadout extends StatelessWidget {
  final String label;
  final String value;
  final String unit;

  const _TotalReadout({
    super.key,
    required this.label,
    required this.value,
    required this.unit,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: context.calcTextMut,
            letterSpacing: 1.4,
          ),
        ),
        const SizedBox(height: 6),
        CopyOnLongPress(
          value: value,
          label: label,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kMinTapTarget),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 36,
                  height: 1.0,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                  color: context.calcArc,
                  fontFeatures: [
                    FontFeature.tabularFigures(),
                    FontFeature.slashedZero(),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          unit.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: context.calcTextMut,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          height: 2,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [context.calcArc, context.calcArc.withValues(alpha: 0)],
            ),
          ),
        ),
      ],
    );
  }
}

/// Wiersz „etykieta ........ 1 234,56 zł" jak [MoneyRow], ale kwota nie
/// rozpycha wiersza: zajmuje najwyżej połowę szerokości i w razie potrzeby
/// się zmniejsza (wąski telefon, duży tekst, kwota sześciocyfrowa).
/// Przytrzymanie kopiuje kwotę — cel dotyku ≥ 48 dp.
class _AmountRow extends StatelessWidget {
  final String label;
  final int grosze;
  final bool strong;

  const _AmountRow({
    super.key,
    required this.label,
    required this.grosze,
    this.strong = false,
  });

  @override
  Widget build(BuildContext context) {
    final value = formatPln(grosze);
    return CopyOnLongPress(
      value: value,
      label: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinTapTarget),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: LayoutBuilder(
            builder: (context, c) => Row(
              children: [
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                        fontSize: strong ? 15 : 13.5,
                        fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                        color: strong ? context.calcText : context.calcTextSec,
                      )),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: c.maxWidth * 0.5),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      value,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: strong ? 16 : 14,
                        fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                        color: strong ? context.calcArc : context.calcText,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Dwa kafelki obok siebie; na wąskim ekranie jeden pod drugim.
class _Tiles extends StatelessWidget {
  final List<Widget> children;
  const _Tiles({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < 360) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              children[i],
            ],
          ],
        );
      }
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: children[i]),
            ],
          ],
        ),
      );
    });
  }
}
