// Warunki do spawania na otwartym terenie: temperatura, wilgotność, punkt
// rosy, wiatr, opad, metoda, osłona, materiał → werdykt, lista warunków do
// odhaczenia, zalecenia (każde z podstawą), zapis do historii, tekst i PDF.
//
// Logika i źródła: lib/domain/welding/weather_conditions.dart. Dane wpisuje
// spawacz — ekran nie pobiera pogody z internetu.

import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workshop_calculation.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'package:share_plus/share_plus.dart';

import '../../domain/welding/weather_conditions.dart';
import '../../i18n/app_language.dart';
import '../../services/weather_check_export.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../utils/haptic.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../quotes/quote_widgets.dart';
import 'weather_check_store.dart';
import 'weather_history_view.dart';
import 'weather_thresholds_view.dart';
import '../../widgets/workspace_body.dart';
import '../../widgets/field_caption.dart';

/// Udostępnienie tekstu — wstrzykiwane w testach.
typedef WeatherShareText = Future<void> Function(String text, String subject);

/// Udostępnienie PDF — wstrzykiwane w testach.
typedef WeatherSharePdf = Future<void> Function(
    WeatherCheckRecord record, bool english);

Future<void> _defaultShareText(String text, String subject) async {
  await Share.share(text, subject: subject);
}

class WeatherCheckPage extends StatelessWidget {
  const WeatherCheckPage({
    super.key,
    this.now,
    this.shareText = _defaultShareText,
    this.sharePdf,
    this.store,
  });

  /// Zegar (test podaje stałą datę).
  final DateTime Function()? now;
  final WeatherShareText shareText;
  final WeatherSharePdf? sharePdf;
  final WeatherCheckStore? store;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        builder: (_, session) => _WeatherCheckBody(
          session: session,
          now: now,
          shareText: shareText,
          sharePdf: sharePdf ??
              (record, english) => WeatherCheckExport.sharePdf(record,
                  english: english, mayShare: () => session.isCurrent),
          store: store ?? WeatherCheckStore(captureOwner: session.captureOwner),
        ),
      );
}

class _WeatherCheckBody extends StatefulWidget {
  const _WeatherCheckBody({
    required this.session,
    required this.now,
    required this.shareText,
    required this.sharePdf,
    required this.store,
  });

  final LocalRecordSession session;
  final DateTime Function()? now;
  final WeatherShareText shareText;
  final WeatherSharePdf sharePdf;
  final WeatherCheckStore store;

  @override
  State<_WeatherCheckBody> createState() => _WeatherCheckPageState();
}

class _WeatherCheckPageState extends State<_WeatherCheckBody> {
  final _ambient = TextEditingController();
  final _rh = TextEditingController();
  final _surface = TextEditingController();
  final _wind = TextEditingController();
  final _wps = TextEditingController();
  final _place = TextEditingController();

  WindUnit _windUnit = WindUnit.ms;
  Precipitation _precip = Precipitation.none;
  WeatherProcess _process = WeatherProcess.mma111;
  WeatherShelter _shelter = WeatherShelter.none;
  WeatherMaterial _material = WeatherMaterial.carbonSteel;
  SurfaceState _surfaceState = SurfaceState.unchecked;
  WeatherThresholds _thresholds = WeatherThresholds.defaults;

  /// Zapisane progi były uszkodzone i część zastąpiono domyślnymi.
  bool _thresholdsRepaired = false;

  /// Wiatr KANONICZNIE w m/s, pełna precyzja. Pole tekstowe tylko go
  /// pokazuje w wybranej jednostce — przełączenie jednostki ani wybór
  /// z Beauforta nie zaokrągla wartości, z której liczy się werdykt.
  double? _windMs;

  /// Stopień Beauforta wybrany z opisu (null — wpisano liczbę).
  BeaufortLevel? _beaufort;

  /// Odhaczone warunki (kody). Każda zmiana pomiaru je czyści — warunek
  /// odhaczony dla innych liczb nie przechodzi na nowe.
  final Set<String> _checked = {};
  int _historyCount = 0;

  /// Ile wpisów historii pominięto przy odczycie (uszkodzone); -1 — cały
  /// zapis nieczytelny.
  int _historySkipped = 0;
  bool _busyPdf = false;
  bool _busyText = false;
  bool _saving = false;
  bool _loading = true;
  bool _readFailed = false;
  bool get _busy => _saving || _busyText || _busyPdf;
  final _resultKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final c in [_ambient, _rh, _surface, _wind, _wps, _place]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.session.isCurrent) return;
    if (!_loading) {
      setState(() {
        _loading = true;
        _readFailed = false;
      });
    }
    var t = WeatherThresholds.defaults;
    var repaired = false;
    var count = 0;
    var skipped = 0;
    try {
      final th = await widget.store.loadThresholdsDetailed();
      t = th.thresholds;
      repaired = th.repaired;
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        setState(() {
          _loading = false;
          _readFailed = true;
        });
      }
      return;
    }
    try {
      final h = await widget.store.loadHistoryDetailed();
      count = h.records.length;
      skipped = h.unreadable ? -1 : h.skipped;
    } catch (_) {
      skipped = -1;
    }
    if (!mounted || !widget.session.isCurrent) return;
    setState(() {
      _loading = false;
      _thresholds = t;
      _thresholdsRepaired = repaired;
      _historyCount = count;
      _historySkipped = skipped;
    });
  }

  DateTime _now() => (widget.now ?? DateTime.now)();

  bool get _en => context.language == AppLanguage.en;

  String _n(double v, [int decimals = 1]) =>
      weatherNum(v, decimals: decimals, english: _en);

  /// Wartość wpisana / próg — z precyzją pola (do 2 miejsc, bez zer).
  String _v(double v) => weatherNumAuto(v, english: _en);

  /// Wiatr do pola: do 2 miejsc, zaokrąglony W GÓRĘ — pokazana prędkość
  /// nigdy nie jest mniejsza od tej, z której liczy się werdykt.
  String _windField(double ms) =>
      weatherNumAuto(ceilTo(windFromMs(ms, _windUnit), 2), english: _en);

  double? _parse(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return parseDecimal(t);
  }

  /// Pole z tekstem, który nie jest liczbą (np. sam „-”).
  bool _garbage(TextEditingController c) =>
      c.text.trim().isNotEmpty && parseDecimal(c.text) == null;

  void _changed() {
    setState(_checked.clear);
  }

  // ── Wejście → ocena ────────────────────────────────────────────────────

  ({List<String> problems, WeatherInput? input}) _readInput() {
    final ambient = _parse(_ambient);
    final rh = _parse(_rh);
    final surface = _parse(_surface);
    final wind = _windMs;
    final wps = _parse(_wps);
    final problems = <String>[
      for (final p in validateWeatherFields(
          ambientC: ambient,
          rhPct: rh,
          surfaceC: surface,
          windMs: wind,
          wpsPreheatC: wps))
        _problemText(p),
      if (_garbage(_surface))
        context.tr(
            pl: 'Temperatura powierzchni: wpisz liczbę albo zostaw puste.',
            en: 'Surface temperature: enter a number or leave it empty.'),
      if (_garbage(_wps))
        context.tr(
            pl: 'Podgrzewanie z WPS: wpisz liczbę albo zostaw puste.',
            en: 'WPS preheat: enter a number or leave it empty.'),
    ];
    if (problems.isNotEmpty) return (problems: problems, input: null);
    return (
      problems: const <String>[],
      input: WeatherInput(
        ambientC: ambient!,
        rhPct: rh!,
        surfaceC: surface,
        windMs: wind!,
        windUnit: _windUnit,
        precipitation: _precip,
        process: _process,
        shelter: _shelter,
        material: _material,
        wpsPreheatC: wps,
        surfaceState: _surfaceState,
      ),
    );
  }

  String _problemText(WeatherInputProblem p) => switch (p) {
        WeatherInputProblem.ambientMissing => context.tr(
            pl: 'Podaj temperaturę powietrza.',
            en: 'Enter the air temperature.'),
        WeatherInputProblem.ambientOutOfRange => context.tr(
            pl: 'Temperatura powietrza: od -60 do 60 °C.',
            en: 'Air temperature: -60 to 60 °C.'),
        WeatherInputProblem.rhMissing => context.tr(
            pl: 'Podaj wilgotność względną (higrometr, prognoza).',
            en: 'Enter the relative humidity (hygrometer, forecast).'),
        WeatherInputProblem.rhOutOfRange => context.tr(
            pl: 'Wilgotność: większa od 0 i najwyżej 100 %.',
            en: 'Humidity: above 0 and at most 100 %.'),
        WeatherInputProblem.surfaceOutOfRange => context.tr(
            pl: 'Temperatura powierzchni: od -60 do 400 °C.',
            en: 'Surface temperature: -60 to 400 °C.'),
        WeatherInputProblem.windMissing => context.tr(
            pl: 'Podaj prędkość wiatru albo wybierz ją ze skali Beauforta.',
            en: 'Enter the wind speed or pick it from the Beaufort scale.'),
        WeatherInputProblem.windOutOfRange => context.tr(
            pl: 'Wiatr: od 0 do 60 m/s (216 km/h).',
            en: 'Wind: 0 to 60 m/s (216 km/h).'),
        WeatherInputProblem.wpsPreheatOutOfRange => context.tr(
            pl: 'Podgrzewanie z WPS: od -60 do 400 °C.',
            en: 'WPS preheat: -60 to 400 °C.'),
      };

  WeatherCheckRecord _record(WeatherAssessment a) {
    final now = _now();
    return WeatherCheckRecord.fromAssessment(
      id: now.microsecondsSinceEpoch.toString(),
      takenAt: now,
      place: _place.text.trim(),
      assessment: a,
      checked: _checked,
    );
  }

  // ── Akcje ──────────────────────────────────────────────────────────────

  Future<void> _save(WeatherAssessment a) async {
    if (!widget.session.isCurrent || _busy) return;
    setState(() => _saving = true);
    final r = _record(a);
    ({List<WeatherCheckRecord> records, int dropped})? res;
    try {
      res = await widget.store.add(r);
    } catch (e) {
      debugPrint('[weather] save failed: $e');
    }
    if (!mounted || !widget.session.isCurrent) return;
    setState(() => _saving = false);
    const max = WeatherCheckStore.maxRecords;
    final String message;
    if (res == null) {
      message = context.tr(
          pl: 'Nie udało się zapisać pomiaru.',
          en: 'Could not save the check.');
    } else {
      unawaited(Haptic.saved());
      final n = res.records.length;
      setState(() {
        _historyCount = n;
        // Uszkodzony zapis został skopiowany (…_corrupt) i nadpisany.
        _historySkipped = 0;
      });
      message = res.dropped > 0
          ? context.tr(
              pl: 'Zapisano. Usunięto najstarsze wpisy ponad limit $max: '
                  '${res.dropped}.',
              en: 'Saved. Oldest entries over the $max limit removed: '
                  '${res.dropped}.')
          : n >= WeatherCheckStore.warnRecords
              ? context.tr(
                  pl: 'Zapisano. Historia: $n z $max — po przekroczeniu '
                      'najstarsze wpisy będą usuwane; udostępnij starsze.',
                  en: 'Saved. History: $n of $max — beyond that the oldest '
                      'entries are removed; share older ones.')
              : context.tr(pl: 'Zapisano w historii.', en: 'Saved to history.');
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _shareText(WeatherAssessment a) async {
    if (!widget.session.isCurrent || _busy) return;
    unawaited(Haptic.tap());
    final en = _en;
    setState(() => _busyText = true);
    try {
      await widget.shareText(weatherCheckText(_record(a), english: en),
          weatherCheckSubject(english: en));
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
              key: const ValueKey('wx-text-failed'),
              content: Text(context.tr(
                  pl: 'Nie udało się udostępnić tekstu. Spróbuj ponownie.',
                  en: 'Could not share text. Try again.'))));
      }
    } finally {
      if (mounted && widget.session.isCurrent) {
        setState(() => _busyText = false);
      }
    }
  }

  Future<void> _sharePdf(WeatherAssessment a) async {
    if (_busy || !widget.session.isCurrent) return;
    final en = _en;
    setState(() => _busyPdf = true);
    try {
      await widget.sharePdf(_record(a), en);
    } catch (e) {
      debugPrint('[weather] pdf export failed: $e');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się przygotować PDF.',
              en: 'Could not prepare the PDF.')),
        ));
      }
    } finally {
      if (mounted && widget.session.isCurrent) setState(() => _busyPdf = false);
    }
  }

  Future<void> _openThresholds() async {
    if (!widget.session.isCurrent) return;
    final t =
        await Navigator.of(context).push<WeatherThresholds>(MaterialPageRoute(
            builder: (_) => LocalRecordScope(
                  originSession: widget.session,
                  restartOnAccountChange: false,
                  builder: (_, __) =>
                      WeatherThresholdsView(initial: _thresholds),
                )));
    if (t == null || !mounted || !widget.session.isCurrent) return;
    setState(() {
      _thresholds = t;
      _checked.clear();
    });
    var saved = true;
    try {
      await widget.store.saveThresholds(t);
    } catch (e) {
      debugPrint('[weather] thresholds save failed: $e');
      saved = false;
    }
    if (!mounted || !widget.session.isCurrent) return;
    if (saved) {
      setState(() => _thresholdsRepaired = false);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie udało się zapisać progów — obowiązują tylko do '
                'zamknięcia ekranu.',
            en: 'Could not save the thresholds — they apply only until this '
                'screen is closed.')),
      ));
    }
  }

  Future<void> _openHistory() async {
    if (!widget.session.isCurrent) return;
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => LocalRecordScope(
              originSession: widget.session,
              restartOnAccountChange: false,
              builder: (_, __) => WeatherHistoryView(
                session: widget.session,
                store: widget.store,
                shareText: widget.shareText,
                sharePdf: widget.sharePdf,
              ),
            )));
    if (!mounted || !widget.session.isCurrent) return;
    try {
      final h = await widget.store.loadHistoryDetailed();
      if (mounted && widget.session.isCurrent) {
        setState(() {
          _historyCount = h.records.length;
          _historySkipped = h.unreadable ? -1 : h.skipped;
        });
      }
    } catch (_) {}
  }

  /// Wpisany tekst → kanoniczne m/s (pełna precyzja).
  void _windTyped() {
    final v = _parse(_wind);
    setState(() {
      _windMs = v == null ? null : windToMs(v, _windUnit);
      _beaufort = null;
      _checked.clear();
    });
  }

  /// Zmiana jednostki tylko PRZERYSOWUJE pole — [_windMs] zostaje bez zmian,
  /// więc werdykt nie zależy od wyświetlanej jednostki.
  void _setUnit(WindUnit u) {
    if (u == _windUnit) return;
    setState(() {
      _windUnit = u;
      final ms = _windMs;
      if (ms != null) _wind.text = _windField(ms);
    });
  }

  void _pickBeaufort(BeaufortLevel b) {
    unawaited(Haptic.tap());
    setState(() {
      _beaufort = b;
      _windMs = b.maxMs;
      _wind.text = _windField(b.maxMs);
      _checked.clear();
    });
  }

  // ── Budowa ekranu ──────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_loading || _readFailed) {
      return Scaffold(
          appBar: workshopAppBar(context,
              title: Text(context.tr(
                  pl: 'Warunki do spawania', en: 'Welding conditions'))),
          body: Center(
              child: _loading
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(context.tr(
                            pl: 'Nie udało się wczytać progów projektu. Bez nich ocena warunków jest wstrzymana.',
                            en: 'Could not read the project thresholds. Assessment paused until they are loaded.')),
                        TextButton.icon(
                            key: const ValueKey('wx-load-retry'),
                            onPressed: _load,
                            icon: const Icon(Icons.refresh),
                            label: Text(context.tr(
                                pl: 'Ponów odczyt', en: 'Retry loading'))),
                      ]))));
    }
    final read = _readInput();
    final a =
        read.input == null ? null : assessWeather(read.input!, _thresholds);
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(
            context.tr(pl: 'Warunki do spawania', en: 'Welding conditions')),
        actions: [
          CalculationReportButton(
              session: widget.session,
              reportBuilder: a == null
                  ? null
                  : () => weatherCheckText(_record(a), english: _en)),
          IconButton(
            key: const ValueKey('wx-thresholds'),
            tooltip: context.tr(pl: 'Ustawienia progów', en: 'Thresholds'),
            constraints: const BoxConstraints(
                minWidth: kMinTapTarget, minHeight: kMinTapTarget),
            onPressed: _openThresholds,
            icon: const Icon(Icons.tune),
          ),
          IconButton(
            key: const ValueKey('wx-history'),
            tooltip: context.tr(
                pl: 'Historia pomiarów ($_historyCount)',
                en: 'Check history ($_historyCount)'),
            constraints: const BoxConstraints(
                minWidth: kMinTapTarget, minHeight: kMinTapTarget),
            onPressed: _busy ? null : _openHistory,
            icon: Badge(
              isLabelVisible: _historyCount > 0,
              label: Text('$_historyCount'),
              child: const Icon(Icons.history),
            ),
          ),
        ],
      ),
      // Werdykt zawsze na dole ekranu — spawacz widzi skutek każdej zmiany
      // pola bez przewijania do wyniku.
      bottomNavigationBar: _verdictBar(a),
      // Ekran jest krótki — budujemy go całego (nie ListView), żeby
      // „Szczegóły” z paska zawsze miały dokąd przewinąć.
      body: WorkspaceBody(
          child: SingleChildScrollView(
        key: const ValueKey('wx-list'),
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_thresholdsRepaired)
              QuoteNotice(
                adaptToDark: true,
                key: const ValueKey('wx-thresholds-repaired'),
                color: context.calcFail,
                icon: Icons.report_problem_outlined,
                text: context.tr(
                    pl: 'Zapisane progi były uszkodzone — nieczytelne wartości '
                        'zastąpiono domyślnymi (z norm). Jeśli projekt ma '
                        'własne progi, wpisz je ponownie w „Ustawieniach '
                        'progów”.',
                    en: 'The saved thresholds were damaged — unreadable values '
                        'were replaced with the defaults (code values). If the '
                        'project has its own thresholds, enter them again in '
                        '“Thresholds”.'),
              ),
            if (_historySkipped != 0)
              QuoteNotice(
                adaptToDark: true,
                key: const ValueKey('wx-history-damaged'),
                color: context.calcFail,
                icon: Icons.report_problem_outlined,
                text: _historyDamagedText(_historySkipped),
              ),
            if (!_thresholds.isDefault) _customThresholdsNotice(),
            _measureSection(),
            _windSection(),
            _precipSection(),
            _processSection(),
            _materialSection(),
            if (a == null)
              QuoteNotice(
                adaptToDark: true,
                key: const ValueKey('wx-problems'),
                color: context.calcTextSec,
                icon: Icons.edit_note,
                text: read.problems.isEmpty
                    ? context.tr(
                        pl: 'Nie da się policzyć punktu rosy dla tych danych.',
                        en: 'The dew point cannot be computed for these values.')
                    : read.problems.join('\n'),
              )
            else ...[
              KeyedSubtree(key: _resultKey, child: _resultSection(a)),
              if (a.stops.isNotEmpty) _stopsSection(a),
              if (a.conditions.isNotEmpty) _conditionsSection(a),
              _passedSection(a),
              if (a.recommendations.isNotEmpty) _recommendationsSection(a),
              _saveSection(a),
            ],
            QuoteNotice(
              adaptToDark: true,
              key: const ValueKey('wx-disclaimer'),
              text: weatherDisclaimer(english: _en),
            ),
          ],
        ),
      )),
    );
  }

  String _historyDamagedText(int skipped) => skipped < 0
      ? context.tr(
          pl: 'Zapis historii pomiarów jest nieczytelny — nie da się go '
              'pokazać. Przy następnym zapisie jego kopia trafi pod '
              '„${WeatherCheckStore.corruptHistoryKey}”.',
          en: 'The saved check history is unreadable and cannot be shown. On '
              'the next save a copy is kept under '
              '“${WeatherCheckStore.corruptHistoryKey}”.')
      : context.tr(
          pl: 'Historia: $skipped uszkodzonych wpisów pominięto. Przy '
              'następnym zapisie kopia całego zapisu trafi pod '
              '„${WeatherCheckStore.corruptHistoryKey}”.',
          en: 'History: $skipped damaged entries skipped. On the next save a '
              'copy of the whole record is kept under '
              '“${WeatherCheckStore.corruptHistoryKey}”.');

  void _scrollToResult() {
    final ctx = _resultKey.currentContext;
    if (ctx == null) return;
    unawaited(Haptic.tap());
    unawaited(Scrollable.ensureVisible(ctx,
        duration: const Duration(milliseconds: 300), curve: Curves.easeOut));
  }

  Widget _verdictBar(WeatherAssessment? a) {
    final (Color color, IconData icon, String text) = a == null
        ? (
            context.calcTextSec,
            Icons.edit_note,
            FieldCaption.expandedFor(context)
                ? context.tr(
                    pl: 'Uzupełnij pomiar', en: 'Complete the measurement')
                : context.tr(
                    pl: 'Uzupełnij pomiar, żeby zobaczyć werdykt',
                    en: 'Complete the measurement to see the verdict'),
          )
        : switch (a.verdict) {
            WeatherVerdict.go => (
                context.calcPass,
                Icons.check_circle_outline,
                weatherVerdictText(a.verdict, english: _en)
              ),
            WeatherVerdict.conditional => (
                context.calcWarn,
                Icons.rule,
                weatherVerdictText(a.verdict, english: _en)
              ),
            WeatherVerdict.noGo => (
                context.calcFail,
                Icons.block,
                weatherVerdictText(a.verdict, english: _en)
              ),
          };
    final looser = a != null && a.looserThresholds.isNotEmpty;
    return Material(
      key: const ValueKey('wx-bar'),
      color: context.calcCard,
      shape: Border(top: BorderSide(color: color, width: 2)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Icon(icon, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        text,
                        key: a == null
                            ? null
                            : ValueKey('wx-bar-${a.verdict.name}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: a == null ? context.calcTextSec : color,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            height: 1.25),
                      ),
                      if (looser)
                        Text(
                          context.tr(
                              pl: 'Progi łagodniejsze niż normy!',
                              en: 'Thresholds looser than the codes!'),
                          key: const ValueKey('wx-bar-looser'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: context.calcFail,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700),
                        ),
                    ],
                  ),
                ),
              ),
              if (a != null)
                TextButton(
                  key: const ValueKey('wx-bar-details'),
                  style: TextButton.styleFrom(
                      foregroundColor: context.calcText,
                      minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
                  onPressed: _scrollToResult,
                  child: Text(context.tr(pl: 'Szczegóły', en: 'Details')),
                )
              else
                const SizedBox(height: kMinTapTarget),
            ],
          ),
        ),
      ),
    );
  }

  Widget _customThresholdsNotice() => QuoteNotice(
        adaptToDark: true,
        key: const ValueKey('wx-thresholds-custom'),
        color: context.calcWarn,
        icon: Icons.tune,
        text: context.tr(
            pl: 'Progi zmienione względem domyślnych (np. wg specyfikacji '
                'projektu). Domyślne przywrócisz w „Ustawieniach progów”.',
            en: 'Thresholds changed from the defaults (e.g. per the project '
                'specification). Restore them in “Thresholds”.'),
      );

  Widget _field(
    TextEditingController c,
    String label, {
    required Key key,
    String? unit,
    String? helper,
    String? hint,
    bool signed = false,
    VoidCallback? onChanged,
  }) =>
      FieldCaption(
        label: label,
        helper: helper,
        builder: (fieldLabel, fieldHelper) => TextField(
          key: key,
          controller: c,
          keyboardType: numberKeyboard(signed: signed),
          inputFormatters: numberInputFormatters(signed: signed),
          onChanged: (_) => (onChanged ?? _changed)(),
          decoration: InputDecoration(
            labelText: fieldLabel,
            suffixText: unit,
            helperText: fieldHelper,
            hintText: hint,
            helperMaxLines: 4,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _caption(String text, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.only(top: 6),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, color: context.calcTextMut, height: 1.35)),
      );

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(text,
            style: TextStyle(color: context.calcTextSec, fontSize: 13)),
      );

  Widget _chip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) =>
      ChoiceChip(
        key: key,
        label: Text(label),
        selected: selected,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        onSelected: (_) {
          unawaited(Haptic.tap());
          onTap();
        },
      );

  // ── Sekcje wejścia ─────────────────────────────────────────────────────

  Widget _measureSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Pomiar', en: 'Measurement'),
      subtitle: context.tr(
          pl: 'Termometr, higrometr; temperatury mogą być ujemne.',
          en: 'Thermometer, hygrometer; temperatures may be negative.'),
      children: [
        FieldPair(
          left: _field(_ambient,
              context.tr(pl: 'Temperatura powietrza', en: 'Air temperature'),
              key: const ValueKey('wx-ambient'), unit: '°C', signed: true),
          right: _field(_rh,
              context.tr(pl: 'Wilgotność względna', en: 'Relative humidity'),
              key: const ValueKey('wx-rh'), unit: '%'),
        ),
        const SizedBox(height: 10),
        _field(
          _surface,
          context.tr(
              pl: 'Temperatura powierzchni materiału',
              en: 'Base metal surface temperature'),
          key: const ValueKey('wx-surface'),
          unit: '°C',
          signed: true,
          helper: context.tr(
              pl: 'Termometr kontaktowy przy złączu. Puste = przyjmę '
                  'temperaturę powietrza.',
              en: 'Contact thermometer at the joint. Empty = air temperature '
                  'is assumed.'),
        ),
        _label(context.tr(
            pl: 'Stan powierzchni złącza (oglądnij i dotknij)',
            en: 'Joint surface (look and touch)')),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in SurfaceState.values)
              _chip(
                key: ValueKey('wx-surface-state-${s.name}'),
                label: s.label(_en),
                selected: _surfaceState == s,
                onTap: () => setState(() {
                  _surfaceState = s;
                  _checked.clear();
                }),
              ),
          ],
        ),
        _caption(context.tr(
            pl: 'Po deszczu, przy rosie albo z lodem na rurze złącze bywa '
                'mokre mimo braku opadu — AWS D1.1 zabrania spawania na '
                'mokrych powierzchniach.',
            en: 'After rain, with dew or ice on the pipe the joint can be wet '
                'with no precipitation — AWS D1.1 forbids welding on wet '
                'surfaces.')),
      ],
    );
  }

  Widget _windSection() {
    final ms = _windMs;
    return QuoteSection(
      adaptToDark: true,
      title:
          context.tr(pl: 'Wiatr przy stanowisku', en: 'Wind at the workplace'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final u in WindUnit.values)
              _chip(
                key: ValueKey('wx-unit-${u.name}'),
                label: windUnitLabel(u),
                selected: _windUnit == u,
                onTap: () => _setUnit(u),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _field(
          _wind,
          context.tr(pl: 'Prędkość wiatru', en: 'Wind speed'),
          key: const ValueKey('wx-wind'),
          unit: windUnitLabel(_windUnit),
          onChanged: _windTyped,
        ),
        if (ms != null)
          _caption(
            '${_windUnit == WindUnit.ms ? '= ${weatherNumAuto(ceilTo(msToKmh(ms), 1), maxDecimals: 1, english: _en)} km/h' : '= ${weatherNumAuto(ceilTo(ms, 2), english: _en)} m/s'}'
            ' · ${beaufortText(ms, english: _en)}'
            '${_beaufort == null ? '' : context.tr(pl: ' (górna granica stopnia — strona bezpieczna)', en: ' (upper bound of the force — safe side)')}',
            key: const ValueKey('wx-wind-caption'),
          ),
        const SizedBox(height: 6),
        ExpansionTile(
          key: const ValueKey('wx-beaufort'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text(
            context.tr(
                pl: 'Bez wiatromierza? Wybierz z objawów (Beaufort)',
                en: 'No anemometer? Pick from what you see (Beaufort)'),
            style: TextStyle(fontSize: 14, color: context.calcText),
          ),
          children: [
            for (final b in kBeaufortScale)
              ListTile(
                key: ValueKey('wx-bft-${b.force}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                selected: _beaufort?.force == b.force,
                selectedColor: kArc,
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: context.calcBorder,
                  child: Text('${b.force}',
                      style: TextStyle(
                          color: context.calcText,
                          fontWeight: FontWeight.w700)),
                ),
                title: Text(_en ? b.signsEn : b.signsPl),
                subtitle: Text(
                    '${_en ? b.nameEn : b.namePl} · ${_v(b.minMs)}–${_v(b.maxMs)} m/s'),
                onTap: () => _pickBeaufort(b),
              ),
          ],
        ),
      ],
    );
  }

  Widget _precipSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Opad', en: 'Precipitation'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final p in Precipitation.values)
              _chip(
                key: ValueKey('wx-precip-${p.name}'),
                label: p.label(_en),
                selected: _precip == p,
                onTap: () => setState(() {
                  _precip = p;
                  _checked.clear();
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _processSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Metoda i osłona', en: 'Process and shelter'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final p in WeatherProcess.values)
              _chip(
                key: ValueKey('wx-process-${p.name}'),
                label: p.label(_en),
                selected: _process == p,
                onTap: () => setState(() {
                  _process = p;
                  _checked.clear();
                }),
              ),
          ],
        ),
        _caption(_process.windSensitive
            ? context.tr(
                pl: 'Gaz osłonowy / płomień — wrażliwe na wiatr.',
                en: 'Shielding gas / flame — sensitive to wind.')
            : context.tr(
                pl: 'Bez gazu osłonowego — mniej wrażliwa na wiatr.',
                en: 'No shielding gas — less sensitive to wind.')),
        _label(context.tr(pl: 'Osłona stanowiska', en: 'Shelter')),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in WeatherShelter.values)
              _chip(
                key: ValueKey('wx-shelter-${s.name}'),
                label: s.label(_en),
                selected: _shelter == s,
                onTap: () => setState(() {
                  _shelter = s;
                  _checked.clear();
                }),
              ),
          ],
        ),
        _caption(context.tr(
            pl: 'Parawan chroni przed wiatrem, namiot także przed opadem '
                'i da się go ogrzać.',
            en: 'A windbreak stops wind; an enclosure also keeps off rain and '
                'snow and can be heated.')),
      ],
    );
  }

  Widget _materialSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Materiał', en: 'Material'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final m in WeatherMaterial.values)
              _chip(
                key: ValueKey('wx-material-${m.name}'),
                label: m.label(_en),
                selected: _material == m,
                onTap: () => setState(() {
                  _material = m;
                  _checked.clear();
                }),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _field(
          _wps,
          context.tr(pl: 'Min. podgrzewanie z WPS', en: 'Minimum WPS preheat'),
          key: const ValueKey('wx-wps'),
          unit: '°C',
          signed: true,
          helper: context.tr(
              pl: 'Puste = WPS nie wymaga albo nie wiesz — liczą się wtedy '
                  'tylko minima z norm.',
              en: 'Empty = the WPS has none or you do not know — only the '
                  'code minimums count.'),
        ),
      ],
    );
  }

  // ── Wynik ──────────────────────────────────────────────────────────────

  Widget _verdictBanner(WeatherAssessment a) {
    final v = a.verdict;
    final (Color color, IconData icon) = switch (v) {
      WeatherVerdict.go => (context.calcPass, Icons.check_circle_outline),
      WeatherVerdict.conditional => (context.calcWarn, Icons.rule),
      WeatherVerdict.noGo => (context.calcFail, Icons.block),
    };
    final all = a.conditions.isNotEmpty &&
        a.conditions.every((f) => _checked.contains(f.code));
    final sub = switch (v) {
      WeatherVerdict.go => context.tr(
          pl: 'Warunki atmosferyczne nie blokują spawania.',
          en: 'The weather does not prevent welding.'),
      WeatherVerdict.conditional => all
          ? context.tr(
              pl: 'Wszystkie warunki odhaczone — pilnuj ich w trakcie.',
              en: 'All conditions ticked — keep them in place while welding.')
          : context.tr(
              pl: 'Odhacz warunki z listy poniżej.',
              en: 'Tick the conditions in the list below.'),
      WeatherVerdict.noGo => context.tr(
          pl: 'Powody i co zmienić — poniżej.',
          en: 'Reasons and what to change — below.'),
    };
    return KeyedSubtree(
      key: ValueKey('wx-verdict-${v.name}'),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.55), width: 1.5),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(weatherVerdictText(v, english: _en),
                      style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: color,
                          height: 1.2)),
                  const SizedBox(height: 4),
                  Text(sub,
                      style: TextStyle(
                          fontSize: 13, color: context.calcText, height: 1.35)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(String k, String v, {Key? key}) => CopyOnLongPress(
        key: key,
        value: v,
        label: k,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                  child: Text(k,
                      style: TextStyle(
                          fontSize: 13.5, color: context.calcTextSec))),
              const SizedBox(width: 8),
              Flexible(
                child: Text(v,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: context.calcText,
                        fontFeatures: [FontFeature.tabularFigures()])),
              ),
            ],
          ),
        ),
      );

  Widget _resultSection(WeatherAssessment a) {
    final frost = a.frostPointC;
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Wynik', en: 'Result'),
      children: [
        _verdictBanner(a),
        if (weatherLooserWarning(a.thresholds, english: _en) case final w?)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('wx-looser-warning'),
            color: context.calcFail,
            icon: Icons.gpp_maybe_outlined,
            text: w,
          ),
        if (a.surfaceAssumed)
          QuoteNotice(
            adaptToDark: true,
            key: const ValueKey('wx-surface-assumed'),
            color: context.calcWarn,
            icon: Icons.thermostat,
            text: context.tr(
                pl: 'Założenie: temperatura powierzchni = temperatura '
                    'powietrza (${_v(a.surfaceC)} °C) — brak pomiaru '
                    'termometrem kontaktowym.',
                en: 'Assumption: surface temperature = air temperature '
                    '(${_v(a.surfaceC)} °C) — no contact thermometer '
                    'reading.'),
          ),
        Readout(
          adaptiveSurface: true,
          key: const ValueKey('wx-dew'),
          label: context.tr(pl: 'Punkt rosy', en: 'Dew point'),
          value: _n(a.dewPointC),
          unit: context.tr(
              pl: '°C · zapas ${weatherMarginText(a, english: false)} K',
              en: '°C · margin ${weatherMarginText(a, english: true)} K'),
          hot: true,
        ),
        const SizedBox(height: 10),
        if (frost != null)
          _kv(context.tr(pl: 'Punkt szronu', en: 'Frost point'),
              '${_n(frost)} °C',
              key: const ValueKey('wx-frost')),
        _kv(
            a.surfaceAssumed
                ? context.tr(
                    pl: 'Powierzchnia (założona)', en: 'Surface (assumed)')
                : context.tr(
                    pl: 'Powierzchnia (pomiar)', en: 'Surface (measured)'),
            '${_v(a.surfaceC)} °C'),
        _kv(
            context.tr(
                pl: 'Zapas nad punktem ${frost != null ? 'szronu' : 'rosy'}',
                en: 'Margin above ${frost != null ? 'frost' : 'dew'} point'),
            '${weatherMarginText(a, english: _en)} K',
            key: const ValueKey('wx-margin')),
        _kv(
            context.tr(
                pl: 'Min. temperatura materiału',
                en: 'Min. base metal temperature'),
            '${weatherNumMin(a.requiredMaterialC, english: _en)} °C',
            key: const ValueKey('wx-required')),
        _kv(
            context.tr(
                pl: 'Złącze utrzymuj co najmniej',
                en: 'Keep the joint at least at'),
            '${weatherNumMin(a.targetSurfaceC, english: _en)} °C',
            key: const ValueKey('wx-target')),
        _caption(context.tr(
            pl: 'Punkt rosy: wzór Magnusa, stałe Alduchov–Eskridge (1996) za '
                'Lawrence (2005); poniżej 0 °C także punkt szronu (Buck 1996) '
                '— liczy się wyższy. Zapas ≥ '
                '${_v(_thresholds.dewMarginK)} K — dobra praktyka '
                'z ISO 8502-4 (malowanie), nie wymóg norm spawalniczych.',
            en: 'Dew point: Magnus formula, Alduchov–Eskridge (1996) '
                'constants after Lawrence (2005); below 0 °C also the frost '
                'point (Buck 1996) — the higher one counts. Margin ≥ '
                '${_v(_thresholds.dewMarginK)} K — good practice from '
                'ISO 8502-4 (coating), not a welding-code requirement.')),
      ],
    );
  }

  Widget _findingRow(WeatherFinding f, IconData icon, Color color,
          {Key? key}) =>
      Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(f.text(_en),
                      style: TextStyle(
                          fontSize: 14, color: context.calcText, height: 1.35)),
                  if (f.basis.isNotEmpty)
                    _caption(
                        '${context.tr(pl: 'Podstawa', en: 'Basis')}: ${f.basisText(_en)}'),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _stopsSection(WeatherAssessment a) => QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Nie spawać, bo', en: 'Do not weld because'),
        children: [
          for (final f in a.stops)
            _findingRow(f, Icons.block, context.calcFail,
                key: ValueKey('wx-stop-${f.code}')),
        ],
      );

  Widget _conditionsSection(WeatherAssessment a) {
    final conds = a.conditions;
    final done = conds.where((f) => _checked.contains(f.code)).length;
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Warunki do spełnienia', en: 'Conditions to meet'),
      subtitle: context.tr(
          pl: 'Odhaczone: $done z ${conds.length}',
          en: 'Ticked: $done of ${conds.length}'),
      children: [
        for (final f in conds)
          CheckboxListTile(
            key: ValueKey('wx-cond-${f.code}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: kArc,
            checkColor: kOnArc,
            value: _checked.contains(f.code),
            onChanged: (v) {
              unawaited(Haptic.tap());
              setState(() {
                if (v == true) {
                  _checked.add(f.code);
                } else {
                  _checked.remove(f.code);
                }
              });
            },
            title: Text(f.text(_en),
                style: TextStyle(
                    fontSize: 14, color: context.calcText, height: 1.35)),
            subtitle: Text(
                '${context.tr(pl: 'Podstawa', en: 'Basis')}: ${f.basisText(_en)}',
                style: TextStyle(
                    fontSize: 12, color: context.calcTextMut, height: 1.35)),
          ),
      ],
    );
  }

  Widget _passedSection(WeatherAssessment a) => QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Sprawdzone — OK', en: 'Checked — OK'),
        children: [
          if (a.passed.isEmpty)
            Text(
                context.tr(
                    pl: 'Żaden punkt nie przeszedł bez uwag.',
                    en: 'No item passed without remarks.'),
                style: TextStyle(fontSize: 13, color: context.calcTextMut))
          else
            for (final f in a.passed)
              _findingRow(f, Icons.check_circle_outline, context.calcPass,
                  key: ValueKey('wx-ok-${f.code}')),
        ],
      );

  Widget _recommendationsSection(WeatherAssessment a) => QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Zalecenia', en: 'Recommendations'),
        children: [
          for (final f in a.recommendations)
            _findingRow(f, Icons.lightbulb_outline, context.calcTextSec,
                key: ValueKey('wx-rec-${f.code}')),
        ],
      );

  Widget _saveSection(WeatherAssessment a) => QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Zapis i udostępnianie', en: 'Save and share'),
        children: [
          FieldCaption(
            label: context.tr(
              pl: 'Miejsce / opis (opcjonalnie)',
              en: 'Location / description (optional)',
            ),
            builder: (fieldLabel, _) => TextField(
              key: const ValueKey('wx-place'),
              controller: _place,
              textCapitalization: TextCapitalization.sentences,
              maxLength: 120,
              decoration: InputDecoration(
                labelText: fieldLabel,
                hintText: context.tr(
                  pl: 'np. Estakada E-3, spoina 12',
                  en: 'e.g. Pipe rack E-3, weld 12',
                ),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                key: const ValueKey('wx-save'),
                onPressed: _busy ? null : () => _save(a),
                icon: const Icon(Icons.save_alt),
                label: Text(
                    context.tr(pl: 'Zapisz w historii', en: 'Save to history')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('wx-share-text'),
                onPressed: _busy ? null : () => _shareText(a),
                icon: const Icon(Icons.ios_share),
                label: Text(context.tr(pl: 'Tekst', en: 'Text')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('wx-share-pdf'),
                onPressed: _busy ? null : () => _sharePdf(a),
                icon: _busyPdf
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: context.calcArc))
                    : const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('PDF'),
              ),
            ],
          ),
        ],
      );
}
