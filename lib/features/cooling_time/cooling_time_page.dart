// Czas stygnięcia t8/5 (EN 1011-2:2001 zał. D): wynik, werdykt względem
// okna z WPS / od producenta stali, podpowiedź odwrotna (jakie Q, jakie T0)
// i wykres t8/5 w funkcji energii liniowej. Logika: domain/welding/
// cooling_time.dart; energia liniowa: domain/welding/heat_input.dart.
// Uwagi w zastrzeżeniu (stale C-Mn i niskostopowe, równe grubości, Q²
// w 2D) — za opracowaniami Ovako, MIGAL.CO i Lorch (źródła [O] [M] [L]
// w cooling_time.dart); zakresu stosowania z tekstu normy nie potwierdzono,
// więc ekran go nie przypisuje normie.

import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workshop_calculation.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/welding/cooling_time.dart';

import '../../domain/welding/heat_input.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../quotes/quote_widgets.dart';
import '../../widgets/workspace_body.dart';
import '../../widgets/field_caption.dart';

class CoolingTimePage extends StatefulWidget {
  const CoolingTimePage({super.key});

  @override
  State<CoolingTimePage> createState() => _CoolingTimePageState();
}

class _CoolingTimePageState extends State<CoolingTimePage> {
  // Q ≈ 1 kJ/mm, T0 100 °C, blacha 20 mm, ścieg wypełniający czołowej —
  // typowy punkt wyjścia dla S690; okno 5–15 s to tylko przykład.
  final _q = TextEditingController(text: '1,0');
  final _u = TextEditingController(text: '28');
  final _i = TextEditingController(text: '250');
  final _v = TextEditingController(text: '350');
  final _t0 = TextEditingController(text: '100');
  final _d = TextEditingController(text: '20');
  final _wMin = TextEditingController(text: '5');
  final _wMax = TextEditingController(text: '15');

  /// true — Q liczone z U, I, v i k procesu; false — Q wpisane z WPS.
  bool _fromParams = false;
  WeldingProcess _process = WeldingProcess.gmaw;
  WeldShape _shape = WeldShape.buttFillRun;

  @override
  void dispose() {
    for (final c in [_q, _u, _i, _v, _t0, _d, _wMin, _wMax]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _en => context.language == AppLanguage.en;

  /// Liczba z przecinkiem w PL, kropką w EN — stała liczba miejsc.
  String _n(double v, [int decimals = 1]) {
    final s = v.toStringAsFixed(decimals);
    return _en ? s : s.replaceAll('.', ',');
  }

  double? _parse(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return parseDecimal(t);
  }

  double? _parseWindow(TextEditingController c) => c.text.trim().isEmpty
      ? null
      : (parseDecimal(c.text.trim()) ?? double.nan);

  /// Q [kJ/mm] wg EN 1011-1 (z k). Z parametrów — przez heat_input.dart.
  double? get _heatInput {
    if (!_fromParams) return _parse(_q);
    final u = _parse(_u), i = _parse(_i), v = _parse(_v);
    if (u == null || i == null || v == null) return null;
    return heatInputKJPerMm(
      volts: u,
      amps: i,
      travelMmPerMin: v,
      standard: HeatInputStandard.en1011,
      efficiency: _process.thermalEfficiency,
    );
  }

  String _shapeLabel(WeldShape s) => switch (s) {
        WeldShape.beadOnPlate =>
          context.tr(pl: 'Ścieg na blasze', en: 'Bead on plate'),
        WeldShape.buttFillRun =>
          context.tr(pl: 'Wypełnienie czołowej', en: 'Butt weld fill run'),
        WeldShape.filletCorner => context.tr(
            pl: 'Pachwinowa 1-ściegowa, narożna',
            en: 'Single-run fillet, corner'),
        WeldShape.filletTee => context.tr(
            pl: 'Pachwinowa 1-ściegowa, teowa',
            en: 'Single-run fillet, T-joint'),
      };

  String _shapeFactors(WeldShape s) {
    final f2 =
        s.hasF2Range ? '${_n(s.f2Min, 2)}–${_n(s.f2Max, 2)}' : _n(s.f2Min, 2);
    return 'F2 = $f2 · F3 = ${_n(s.f3, 2)}';
  }

  Widget _field(
    TextEditingController c,
    String label, {
    required Key key,
    String? unit,
    String? helper,
    bool signed = false,
  }) =>
      FieldCaption(
        label: label,
        helper: helper,
        builder: (fieldLabel, fieldHelper) => TextField(
          key: key,
          controller: c,
          keyboardType: numberKeyboard(signed: signed),
          inputFormatters: numberInputFormatters(signed: signed),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: fieldLabel,
            suffixText: unit,
            helperText: fieldHelper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _caption(String text) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, color: context.calcTextMut, height: 1.35)),
      );

  @override
  Widget build(BuildContext context) {
    final q = _heatInput;
    final t0 = _parse(_t0);
    final d = _parse(_d);
    // Niepusta, ale nieczytelna granica okna („5,5,5”) to błąd wpisu —
    // NaN daje werdykt „złe okno”, a nie po cichu „brak granicy”.
    final wMin = _parseWindow(_wMin);
    final wMax = _parseWindow(_wMax);

    final problems = <String>[
      if (q == null || q <= 0)
        _fromParams
            ? context.tr(
                pl: 'Podaj napięcie, prąd i prędkość spawania (> 0).',
                en: 'Enter voltage, current and travel speed (> 0).')
            : context.tr(
                pl: 'Podaj energię liniową Q (> 0 kJ/mm).',
                en: 'Enter the heat input Q (> 0 kJ/mm).'),
      if (t0 == null || t0 >= 500)
        context.tr(
            pl: 'Podaj temperaturę podgrzewania / międzyściegową (poniżej 500 °C).',
            en: 'Enter the preheat / interpass temperature (below 500 °C).'),
      if (d == null || d <= 0)
        context.tr(
            pl: 'Podaj grubość blachy (> 0 mm).',
            en: 'Enter the plate thickness (> 0 mm).'),
    ];
    final r = problems.isEmpty
        ? coolingTime(
            heatInputKjMm: q!, preheatC: t0!, thicknessMm: d!, shape: _shape)
        : null;
    if (r == null && problems.isEmpty) {
      problems.add(context.tr(
          pl: 'Dane są poza zakresem obliczeń. Sprawdź Q, temperaturę i grubość.',
          en: 'Values are outside the calculation range. Check Q, temperature and thickness.'));
    }

    return Scaffold(
      appBar: workshopAppBar(context,
          actions: [
            CalculationReportButton(
                reportBuilder: r == null ||
                        checkT85Window(r.t85MinS, r.t85MaxS,
                                min: wMin, max: wMax) ==
                            T85Verdict.invalidWindow
                    ? null
                    : () => _report(r, wMin, wMax))
          ],
          title: Text(
              context.tr(pl: 'Czas stygnięcia t8/5', en: 'Cooling time t8/5'))),
      body: WorkspaceBody(
          child: ListView(
        key: const ValueKey('cool-list'),
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          _energySection(q),
          _jointSection(),
          _windowSection(),
          if (r == null)
            QuoteNotice(
              adaptToDark: true,
              color: context.calcFail,
              icon: Icons.error_outline,
              text: problems.join('\n'),
            )
          else ...[
            _resultSection(r, wMin, wMax),
            _inverseSection(r, wMin, wMax),
            _chartSection(r, wMin, wMax),
          ],
          _disclaimer(),
        ],
      )),
    );
  }

  // ── Wejście ────────────────────────────────────────────────────────────

  Widget _energySection(double? q) {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Energia liniowa Q', en: 'Heat input Q'),
      subtitle: context.tr(
          pl: 'Q wg EN 1011-1 — z k procesu: Q = k·U·I·60/(v·1000). Energia łuku '
              'z WPS wg ASME IX (bez k) to inna liczba.',
          en: 'Q per EN 1011-1 — with the process factor k: Q = k·U·I·60/(v·1000). '
              'ASME IX arc energy (no k) is a different number.'),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ChoiceChip(
              key: const ValueKey('cool-mode-q'),
              label: Text(context.tr(pl: 'Q z WPS', en: 'Q from WPS')),
              selected: !_fromParams,
              onSelected: (_) => setState(() => _fromParams = false),
            ),
            ChoiceChip(
              key: const ValueKey('cool-mode-params'),
              label: Text(context.tr(pl: 'Z U, I, v', en: 'From U, I, v')),
              selected: _fromParams,
              onSelected: (_) => setState(() => _fromParams = true),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (!_fromParams)
          _field(_q, context.tr(pl: 'Energia liniowa Q', en: 'Heat input Q'),
              key: const ValueKey('cool-q'), unit: 'kJ/mm')
        else ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final p in WeldingProcess.values)
                ChoiceChip(
                  key: ValueKey('cool-process-${p.name}'),
                  label: Text(p.euLabel),
                  selected: _process == p,
                  onSelected: (_) => setState(() => _process = p),
                ),
            ],
          ),
          _caption(context.tr(
              pl: 'k = ${_n(_process.thermalEfficiency, 1)} (EN 1011-1 tab. 1)',
              en: 'k = ${_n(_process.thermalEfficiency, 1)} (EN 1011-1 Table 1)')),
          const SizedBox(height: 10),
          FieldPair(
            left: _field(_u, context.tr(pl: 'Napięcie U', en: 'Voltage U'),
                key: const ValueKey('cool-u'), unit: 'V'),
            right: _field(_i, context.tr(pl: 'Prąd I', en: 'Current I'),
                key: const ValueKey('cool-i'), unit: 'A'),
          ),
          const SizedBox(height: 10),
          _field(
              _v, context.tr(pl: 'Prędkość spawania v', en: 'Travel speed v'),
              key: const ValueKey('cool-v'), unit: 'mm/min'),
          if (q != null && q > 0)
            _caption(context.tr(
                pl: 'Q = ${_n(q, 2)} kJ/mm', en: 'Q = ${_n(q, 2)} kJ/mm')),
        ],
      ],
    );
  }

  Widget _jointSection() {
    return QuoteSection(
      adaptToDark: true,
      title:
          context.tr(pl: 'Złącze i temperatura', en: 'Joint and temperature'),
      children: [
        FieldPair(
          left: _field(
              _t0,
              context.tr(
                  pl: 'Podgrzewanie / międzyściegowa T0',
                  en: 'Preheat / interpass T0'),
              key: const ValueKey('cool-t0'),
              unit: '°C',
              signed: true),
          right: _field(
              _d, context.tr(pl: 'Grubość blachy d', en: 'Plate thickness d'),
              key: const ValueKey('cool-d'), unit: 'mm'),
        ),
        const SizedBox(height: 14),
        Text(context.tr(pl: 'Rodzaj spoiny', en: 'Type of weld'),
            style: TextStyle(color: context.calcTextSec, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in WeldShape.values)
              ChoiceChip(
                key: ValueKey('cool-shape-${s.name}'),
                label: Text(_shapeLabel(s)),
                selected: _shape == s,
                onSelected: (_) => setState(() => _shape = s),
              ),
          ],
        ),
        _caption(context.tr(
            pl: '${_shapeFactors(_shape)} (EN 1011-2 tabl. D.1)',
            en: '${_shapeFactors(_shape)} (EN 1011-2 Table D.1)')),
      ],
    );
  }

  Widget _windowSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Okno t8/5', en: 't8/5 window'),
      subtitle: context.tr(
          pl: 'Z WPS albo zaleceń producenta stali. Wystarczy jedna granica.',
          en: 'From the WPS or the steel maker. One limit is enough.'),
      children: [
        FieldPair(
          left:
              _field(_wMin, 'min', key: const ValueKey('cool-wmin'), unit: 's'),
          right:
              _field(_wMax, 'max', key: const ValueKey('cool-wmax'), unit: 's'),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (n, p) in _windowExamples.indexed)
              ActionChip(
                key: ValueKey('cool-preset-$n'),
                label: Text('${p.steel} · ${_n(p.min, 0)}–${_n(p.max, 0)} s'),
                onPressed: () => setState(() {
                  _wMin.text = _n(p.min, 0);
                  _wMax.text = _n(p.max, 0);
                }),
              ),
          ],
        ),
        _caption(context.tr(
            pl: 'Przykłady z kart producentów (SSAB „Welding of Strenx”, '
                'Dillinger) — sprawdź aktualne wydanie karty swojej stali.',
            en: 'Examples from steel makers’ leaflets (SSAB “Welding of '
                'Strenx”, Dillinger) — check the current sheet for your steel.')),
      ],
    );
  }

  /// Przykładowe okna t8/5 z kart producentów (stan na 2026-10):
  ///  • SSAB „Welding of Strenx” (2026): Strenx 960 E / 1100 E / 1300 E
  ///    5–15 s; Strenx 700 E / 900 E 5–20 s.
  ///  • Dillinger, karty DILLIMAX: 690 — 5–20 s; 890 — 5–12 s.
  /// Producenci zmieniają zalecenia między wydaniami (np. Strenx 700 w 2018
  /// miał 5–25 s), dlatego to tylko skróty do wpisania, nie dane wiążące.
  static const _windowExamples = <({String steel, double min, double max})>[
    (steel: 'Strenx 960 E', min: 5, max: 15),
    (steel: 'Strenx 700 E', min: 5, max: 20),
    (steel: 'DILLIMAX 890', min: 5, max: 12),
    (steel: 'DILLIMAX 690', min: 5, max: 20),
  ];

  // ── Wynik ──────────────────────────────────────────────────────────────

  String _tText(double a, double b) =>
      (b - a).abs() < 0.05 ? _n(a) : '${_n(a)}–${_n(b)}';

  String _flowText(HeatFlow f) => f == HeatFlow.threeD
      ? context.tr(
          pl: 'przepływ 3D (gruba blacha)', en: '3D flow (thick plate)')
      : context.tr(
          pl: 'przepływ 2D (cienka blacha)', en: '2D flow (thin plate)');

  String _boundary(double v) =>
      v == double.tryParse(v.toStringAsFixed(1)) ? _n(v) : _exact(v);

  String _windowText(double? wMin, double? wMax) {
    if (wMin != null && wMax != null) {
      return '${_boundary(wMin)}–${_boundary(wMax)} s';
    }
    if (wMin != null) return '≥ ${_boundary(wMin)} s';
    return '≤ ${_boundary(wMax!)} s';
  }

  String _exact(double v) {
    final s = v.toString().replaceFirst(RegExp(r'\.0$'), '');
    return _en ? s : s.replaceAll('.', ',');
  }

  String _report(CoolingTimeResult r, double? min, double? max) {
    final verdict = checkT85Window(r.t85MinS, r.t85MaxS, min: min, max: max);
    final status = switch (verdict) {
      T85Verdict.inWindow => context.tr(pl: 'W oknie', en: 'Within window'),
      T85Verdict.partly =>
        context.tr(pl: 'Częściowo poza oknem', en: 'Partly outside'),
      T85Verdict.tooShort => context.tr(pl: 'Za krótko', en: 'Too short'),
      T85Verdict.tooLong => context.tr(pl: 'Za długo', en: 'Too long'),
      _ => context.tr(pl: 'Bez oceny', en: 'No assessment'),
    };
    return [
      context.tr(
          pl: 'Czas stygnięcia 800–500 °C', en: 'Cooling time 800–500 °C'),
      't8/5 = ${_tText(r.t85MinS, r.t85MaxS)} s · $status',
      if (min != null || max != null)
        context.tr(
            pl: 'Okno · ${_windowText(min, max)}',
            en: 'Window · ${_windowText(min, max)}'),
      '${_shapeLabel(r.shape)} · ${_flowText(r.flow)}',
      'Q = ${_exact(r.heatInputKjMm)} kJ/mm',
      if (_fromParams)
        '${_process.euLabel} · k = ${_n(_process.thermalEfficiency)} · ${_exact(_parse(_u)!)} V · ${_exact(_parse(_i)!)} A · ${_exact(_parse(_v)!)} mm/min',
      'T0 = ${_exact(r.preheatC)} °C · d = ${_exact(r.thicknessMm)} mm',
      'd_t = ${_n(r.transitionThicknessMm)} mm',
      context.tr(
          pl: 'Szacunek wg EN 1011-2:2001, zał. D. Sprawdź wartości i okno z WPS oraz kartą stali.',
          en: 'Estimate per EN 1011-2:2001 Annex D. Verify inputs and window against the WPS and steel datasheet.'),
    ].join('\n');
  }

  Widget _resultSection(CoolingTimeResult r, double? wMin, double? wMax) {
    final verdict = checkT85Window(r.t85MinS, r.t85MaxS, min: wMin, max: wMax);
    final (fLo, fHi) = r.shapeFactor;
    final fName = r.flow == HeatFlow.threeD ? 'F3' : 'F2';
    final fText = (fHi - fLo).abs() < 1e-9
        ? '$fName = ${_n(fLo, 2)}'
        : '$fName = ${_n(fLo, 2)}–${_n(fHi, 2)}';
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Wynik', en: 'Result'),
      children: [
        Readout(
          adaptiveSurface: true,
          key: const ValueKey('cool-result'),
          label: 't8/5',
          value: _tText(r.t85MinS, r.t85MaxS),
          unit: 's · ${_flowText(r.flow)}',
          hot: true,
        ),
        const SizedBox(height: 12),
        _verdictNotice(verdict, r, wMin, wMax),
        _kv(context.tr(pl: 'Energia liniowa Q', en: 'Heat input Q'),
            '${_n(r.heatInputKjMm, 2)} kJ/mm'),
        _kv(
            context.tr(
                pl: 'Grubość przejściowa d_t', en: 'Transition thickness d_t'),
            '${_n(r.transitionThicknessMm)} mm'),
        _kv(
            context.tr(pl: 'Model', en: 'Model'),
            r.flow == HeatFlow.threeD
                ? context.tr(pl: '3D (d ≥ d_t)', en: '3D (d ≥ d_t)')
                : context.tr(pl: '2D (d < d_t)', en: '2D (d < d_t)')),
        _kv(context.tr(pl: 'Współczynnik kształtu', en: 'Shape factor'), fText),
        _kv(context.tr(pl: 't8/5 wg wzoru 3D', en: 't8/5 by 3D equation'),
            '${_n(r.t85ThreeDS)} s'),
        _kv(context.tr(pl: 't8/5 wg wzoru 2D', en: 't8/5 by 2D equation'),
            '${_tText(r.t85TwoDMinS, r.t85TwoDMaxS)} s'),
      ],
    );
  }

  Widget _verdictNotice(
      T85Verdict v, CoolingTimeResult r, double? wMin, double? wMax) {
    final lo = wMin == null ? '—' : _boundary(wMin);
    final hi = wMax == null ? '—' : _boundary(wMax);
    // Przy granicy wynik z 1 miejscem („5,0 s”) wyglądałby jak sprzeczność
    // z werdyktem „poniżej 5,0 s” — w werdykcie 2 miejsca.
    final t2 = (r.t85MaxS - r.t85MinS).abs() < 0.005
        ? _n(r.t85MinS, 2)
        : '${_n(r.t85MinS, 2)}–${_n(r.t85MaxS, 2)}';
    final (Color color, IconData icon, String text) = switch (v) {
      T85Verdict.notSet => (
          context.calcTextSec,
          Icons.info_outline,
          context.tr(
              pl: 'Wpisz okno t8/5 z WPS lub od producenta stali, żeby '
                  'dostać werdykt i podpowiedź.',
              en: 'Enter the t8/5 window from the WPS or the steel maker to '
                  'get a verdict and a hint.'),
        ),
      T85Verdict.invalidWindow => (
          context.calcFail,
          Icons.error_outline,
          context.tr(
              pl: 'Okno t8/5: wpisz liczby > 0, min nie większe niż max.',
              en: 't8/5 window: enter numbers > 0, min not above max.'),
        ),
      T85Verdict.inWindow => (
          context.calcPass,
          Icons.check_circle_outline,
          context.tr(
              pl: 'W oknie ${_windowText(wMin, wMax)}.',
              en: 'Within the ${_windowText(wMin, wMax)} window.'),
        ),
      T85Verdict.tooShort => (
          context.calcFail,
          Icons.ac_unit,
          context.tr(
              pl: 'Za krótko — $t2 s, poniżej $lo s. Stygnie za szybko: '
                  'ryzyko twardej, kruchej SWC. Zwiększ Q albo T0.',
              en: 'Too short — $t2 s, below $lo s. Cools too fast: risk of '
                  'a hard, brittle HAZ. Raise Q or T0.'),
        ),
      T85Verdict.tooLong => (
          context.calcFail,
          Icons.local_fire_department_outlined,
          context.tr(
              pl: 'Za długo — $t2 s, powyżej $hi s. Stygnie za wolno: '
                  'spadek udarności i wytrzymałości SWC. Zmniejsz Q albo T0.',
              en: 'Too long — $t2 s, above $hi s. Cools too slowly: loss of '
                  'HAZ toughness and strength. Lower Q or T0.'),
        ),
      T85Verdict.partly => (
          context.calcWarn,
          Icons.warning_amber_outlined,
          context.tr(
              pl: 'Częściowo poza oknem ${_windowText(wMin, wMax)}: dla tej '
                  'spoiny pachwinowej norma podaje F2 jako przedział '
                  '(${_shapeFactors(r.shape)}), więc wynik też jest przedziałem. '
                  'Ustaw parametry tak, żeby cały przedział mieścił się w oknie.',
              en: 'Partly outside the ${_windowText(wMin, wMax)} window: for this '
                  'fillet weld the standard gives F2 as a range '
                  '(${_shapeFactors(r.shape)}), so the result is a range too. '
                  'Set the parameters so the whole range fits.'),
        ),
    };
    return KeyedSubtree(
      key: ValueKey('cool-verdict-${v.name}'),
      child:
          QuoteNotice(adaptToDark: true, color: color, icon: icon, text: text),
    );
  }

  Widget _kv(String k, String v) => CopyOnLongPress(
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

  // ── Podpowiedź odwrotna ────────────────────────────────────────────────

  String _rangeText(List<SolvedRange> ranges, String unit, int decimals) {
    return ranges
        .map((s) => _bounded(s.min, s.max, unit, decimals))
        .join(context.tr(pl: ' albo ', en: ' or '));
  }

  // Round toward the interior. Nearest rounding can put both displayed
  // endpoints outside the calculated interval. Do not extrapolate past
  // the finite search domain.
  String _bounded(double lo, double hi, String unit, int decimals) {
    for (var precision = decimals; precision <= 6; precision++) {
      final scale = math.pow(10, precision).toDouble();
      final a = (lo * scale).ceilToDouble() / scale;
      final b = (hi * scale).floorToDouble() / scale;
      if (a > b) continue;
      if (a == b) return '${_n(a, precision)} $unit';
      return '${_n(a, precision)}–${_n(b, precision)} $unit';
    }
    return context.tr(
        pl: 'Bardzo wąski zakres. Sprawdź dane w WPS.',
        en: 'Very narrow range. Check the WPS.');
  }

  Widget _inverseSection(CoolingTimeResult r, double? wMin, double? wMax) {
    final windowOk = (wMin != null || wMax != null) &&
        checkT85Window(r.t85MinS, r.t85MaxS, min: wMin, max: wMax) !=
            T85Verdict.invalidWindow;
    if (!windowOk) return const SizedBox.shrink();
    final qRanges = heatInputRangesForWindow(
        preheatC: r.preheatC,
        thicknessMm: r.thicknessMm,
        shape: r.shape,
        min: wMin,
        max: wMax);
    final tRanges = preheatRangesForWindow(
        heatInputKjMm: r.heatInputKjMm,
        thicknessMm: r.thicknessMm,
        shape: r.shape,
        min: wMin,
        max: wMax);

    // Z U, I, k: przedział Q → przedział prędkości (odwrotnie: większe Q =
    // mniejsza prędkość).
    String? speedText;
    if (_fromParams && qRanges.isNotEmpty) {
      final u = _parse(_u), i = _parse(_i);
      if (u != null && i != null) {
        String speed(SolvedRange s) {
          final k = _process.thermalEfficiency;
          final vFast = travelSpeedForHeatInput(
              volts: u, amps: i, efficiency: k, heatInputKjMm: s.min);
          final vSlow = travelSpeedForHeatInput(
              volts: u, amps: i, efficiency: k, heatInputKjMm: s.max);
          if (vFast == null || vSlow == null) return '';
          return _bounded(vSlow, vFast, 'mm/min', 0);
        }

        speedText = qRanges
            .map(speed)
            .where((s) => s.isNotEmpty)
            .join(context.tr(pl: ' albo ', en: ' or '));
      }
    }

    final none = context.tr(
        pl: 'brak rozwiązania w sprawdzanym zakresie',
        en: 'no solution in the checked range');
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Jak trafić w okno', en: 'How to hit the window'),
      subtitle: context.tr(
          pl: 'Zakresy modelu dla zmiany jednego parametru. Sprawdź je z WPS.',
          en: 'Model ranges when changing one input. Check against the WPS.'),
      children: [
        _kv(
          context.tr(
              pl: 'Energia Q (T0 = ${_exact(r.preheatC)} °C)',
              en: 'Heat input Q (T0 = ${_exact(r.preheatC)} °C)'),
          qRanges.isEmpty ? none : _rangeText(qRanges, 'kJ/mm', 2),
        ),
        if (speedText != null && speedText.isNotEmpty)
          _kv(
            context.tr(
                pl: 'Prędkość przy ${_n(_parse(_u)!, 0)} V / ${_n(_parse(_i)!, 0)} A',
                en: 'Travel speed at ${_n(_parse(_u)!, 0)} V / ${_n(_parse(_i)!, 0)} A'),
            speedText,
          ),
        _kv(
          context.tr(
              pl: 'Temperatura T0 (Q = ${_n(r.heatInputKjMm, 2)} kJ/mm)',
              en: 'Temperature T0 (Q = ${_n(r.heatInputKjMm, 2)} kJ/mm)'),
          tRanges.isEmpty ? none : _rangeText(tRanges, '°C', 0),
        ),
        _caption(context.tr(
            pl: 'T0 nie niżej niż minimum podgrzewania z WPS (zimne pęknięcia, '
                'EN 1011-2 zał. C) i nie wyżej niż maks. temperatura '
                'międzyściegowa z WPS.',
            en: 'T0 not below the WPS minimum preheat (cold cracking, '
                'EN 1011-2 Annex C) and not above the WPS maximum interpass '
                'temperature.')),
      ],
    );
  }

  // ── Wykres ─────────────────────────────────────────────────────────────

  Widget _chartSection(CoolingTimeResult r, double? wMin, double? wMax) {
    final validWindow =
        checkT85Window(r.t85MinS, r.t85MaxS, min: wMin, max: wMax) !=
            T85Verdict.invalidWindow;
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 't8/5 w funkcji Q', en: 't8/5 versus Q'),
      subtitle: context.tr(
          pl: 'T0 = ${_exact(r.preheatC)} °C, d = ${_exact(r.thicknessMm)} mm. '
              'Pas — okno t8/5, punkt — Twoje Q, kreska — przejście 3D/2D.',
          en: 'T0 = ${_exact(r.preheatC)} °C, d = ${_exact(r.thicknessMm)} mm. '
              'Band — t8/5 window, dot — your Q, dashed line — 3D/2D switch.'),
      children: [
        CoolingTimeChart(
          key: const ValueKey('cool-chart'),
          result: r,
          windowMin: validWindow ? wMin : null,
          windowMax: validWindow ? wMax : null,
          semanticLabel: context.tr(
              pl: 'Wykres czasu t8/5 w funkcji energii liniowej',
              en: 'Chart of t8/5 versus heat input'),
        ),
      ],
    );
  }

  // ── Zastrzeżenie ───────────────────────────────────────────────────────

  Widget _disclaimer() {
    return QuoteNotice(
      adaptToDark: true,
      text: context.tr(
          pl: 'Model uproszczony z EN 1011-2:2001 zał. D — szacunek, nie pomiar. '
              'Wiążą WPS/WPQR i zalecenia producenta stali; wynik nie zastępuje '
              'kwalifikacji technologii. Uwagi z opracowań przytaczających te wzory '
              '(nie cytat z normy): wzory dotyczą stali węglowo-manganowych '
              'i niskostopowych; liczone dla elementów o równej grubości — przy '
              'różnych grubościach wynik jest orientacyjny; w przepływie 2D błąd Q '
              'wchodzi do kwadratu. Q musi być energią liniową wg EN 1011-1 (z k), '
              'a T0 — temperaturą przed danym ściegiem.',
          en: 'Simplified model from EN 1011-2:2001 Annex D — an estimate, not a '
              'measurement. The WPS/WPQR and the steel maker’s recommendations are '
              'binding; this does not replace procedure qualification. Notes from '
              'publications quoting these equations (not a quote from the '
              'standard): they apply to C-Mn and low-alloy steels; they assume '
              'members of equal thickness — with unequal thickness the result is '
              'indicative only; in 2D flow an error in Q is squared. Q must be the '
              'EN 1011-1 heat input (with k) and T0 the temperature before the pass.'),
    );
  }
}

/// Wykres t8/5(Q) dla bieżącego T0, d i rodzaju spoiny.
class CoolingTimeChart extends StatelessWidget {
  const CoolingTimeChart({
    super.key,
    required this.result,
    required this.semanticLabel,
    this.windowMin,
    this.windowMax,
    this.height = 220,
  });

  final CoolingTimeResult result;
  final double? windowMin;
  final double? windowMax;
  final String semanticLabel;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      image: true,
      child: ExcludeSemantics(
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: CustomPaint(
            painter: CoolingTimePainter(
              dark: Theme.of(context).brightness == Brightness.dark,
              result: result,
              windowMin: windowMin,
              windowMax: windowMax,
              decimalComma: context.language != AppLanguage.en,
              textScale: MediaQuery.textScalerOf(context).scale(1),
            ),
          ),
        ),
      ),
    );
  }
}

/// Malarz wykresu — publiczny, żeby test mógł sprawdzić skale osi.
class CoolingTimePainter extends CustomPainter {
  CoolingTimePainter({
    required this.result,
    this.windowMin,
    this.windowMax,
    this.decimalComma = true,
    this.textScale = 1,
    this.dark = false,
  });

  final CoolingTimeResult result;
  final double? windowMin;
  final double? windowMax;
  final bool decimalComma;
  final double textScale;
  final bool dark;

  /// „Ładna” górna granica osi (1; 2; 2,5; 5 × 10ⁿ) nie mniejsza niż [v].
  static double niceCeil(double v) {
    if (!v.isFinite || v <= 0) return 1;
    final e = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    final f = v / e;
    final n = f <= 1
        ? 1.0
        : f <= 2
            ? 2.0
            : f <= 2.5
                ? 2.5
                : f <= 5
                    ? 5.0
                    : 10.0;
    return (n * e).isFinite ? n * e : v;
  }

  /// Krok siatki (1; 2; 5 × 10ⁿ) nie mniejszy niż [v].
  static double niceStep(double v) {
    if (!v.isFinite || v <= 0) return 1;
    final e = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    final f = v / e;
    final n = f <= 1
        ? 1.0
        : f <= 2
            ? 2.0
            : f <= 5
                ? 5.0
                : 10.0;
    return (n * e).isFinite ? n * e : v;
  }

  /// Górna granica osi Q [kJ/mm]: co najmniej 2 i 1,6 × bieżące Q.
  static double qTop(double q) => niceCeil(math.max(2.0, 1.6 * q));

  /// Górna granica osi t8/5 [s].
  static double tTop(double t, double? wMax) => niceCeil(math
      .max(10.0, math.max(1.4 * t, 1.5 * (wMax ?? 0)))
      .clamp(10.0, double.maxFinite)
      .toDouble());

  CoolingTimeResult? _at(double q) => coolingTime(
      heatInputKjMm: q,
      preheatC: result.preheatC,
      thicknessMm: result.thicknessMm,
      shape: result.shape);

  @override
  void paint(Canvas canvas, Size size) {
    final labelSize = 10.0 * textScale.clamp(1.0, 1.6);
    final left = 30.0 + 8 * (textScale - 1).clamp(0, 1);
    final bottom = 16.0 + labelSize;
    const top = 8.0;
    const right = 8.0;
    final plot =
        Rect.fromLTRB(left, top, size.width - right, size.height - bottom);
    if (plot.width <= 10 || plot.height <= 10) return;

    final xMax = qTop(result.heatInputKjMm);
    final yMax = tTop(result.t85MaxS, windowMax ?? windowMin);
    double x(double q) => plot.left + plot.width * (q / xMax);
    double y(double t) => plot.bottom - plot.height * (t / yMax);

    final grid = Paint()
      ..color = (dark ? const Color(0xff464650) : kBorder)
      ..strokeWidth = 1;
    final labelStyle = TextStyle(
      color: (dark ? const Color(0xffd6d6de) : kTextMut),
      fontSize: labelSize,
      fontFamily: kWorkshopFontFamily,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    String fmt(double v) {
      if (v >= 10000) return v.toStringAsExponential(0).replaceAll('+', '');
      final s = v == v.roundToDouble()
          ? v.toStringAsFixed(0)
          : v.toStringAsFixed(v * 10 == (v * 10).roundToDouble() ? 1 : 2);
      return decimalComma ? s.replaceAll('.', ',') : s;
    }

    void label(String text, Offset anchor,
        {TextAlign align = TextAlign.center}) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final dx = switch (align) {
        TextAlign.right => anchor.dx - tp.width,
        TextAlign.left => anchor.dx,
        _ => anchor.dx - tp.width / 2,
      };
      tp.paint(
          canvas,
          Offset(dx.clamp(0.0, math.max(0.0, size.width - tp.width)).toDouble(),
              anchor.dy - tp.height / 2));
    }

    // Siatka.
    final yStep = niceStep(yMax / 4);
    for (var j = 0; j <= 5 && j * yStep <= yMax + 1e-9; j++) {
      final t = j * yStep;
      canvas.drawLine(Offset(plot.left, y(t)), Offset(plot.right, y(t)), grid);
      label(fmt(t), Offset(left - 4, y(t)), align: TextAlign.right);
    }
    final xStep = niceStep(xMax / 4);
    for (var j = 0; j <= 5 && j * xStep <= xMax + 1e-9; j++) {
      final q = j * xStep;
      canvas.drawLine(Offset(x(q), plot.top), Offset(x(q), plot.bottom), grid);
      label(fmt(q), Offset(x(q), plot.bottom + 4 + labelSize / 2));
    }
    label('s', Offset(plot.left + 4, plot.top + labelSize / 2),
        align: TextAlign.left);
    label('Q kJ/mm', Offset(plot.right, plot.bottom - labelSize / 2 - 2),
        align: TextAlign.right);

    canvas.save();
    canvas.clipRect(plot);

    // Okno t8/5 — pas.
    if (windowMin != null || windowMax != null) {
      final band = Rect.fromLTRB(
          plot.left, y(windowMax ?? yMax), plot.right, y(windowMin ?? 0));
      canvas.drawRect(
          band,
          Paint()
            ..color = (dark ? const Color(0xff92e2b1) : kPass)
                .withValues(alpha: 0.14));
      final edge = Paint()
        ..color =
            (dark ? const Color(0xff92e2b1) : kPass).withValues(alpha: 0.7)
        ..strokeWidth = 1;
      if (windowMin != null) {
        canvas.drawLine(Offset(plot.left, y(windowMin!)),
            Offset(plot.right, y(windowMin!)), edge);
      }
      if (windowMax != null) {
        canvas.drawLine(Offset(plot.left, y(windowMax!)),
            Offset(plot.right, y(windowMax!)), edge);
      }
    }

    // Przejście 3D → 2D.
    final qStar = transitionHeatInputKjMm(
        preheatC: result.preheatC, thicknessMm: result.thicknessMm);
    if (qStar != null && qStar > 0 && qStar < xMax) {
      _dashedLine(
          canvas,
          Offset(x(qStar), plot.top),
          Offset(x(qStar), plot.bottom),
          Paint()
            ..color = (dark ? const Color(0xffd6d6de) : kTextMut)
            ..strokeWidth = 1);
      label('3D', Offset(x(qStar) - 4, plot.top + labelSize),
          align: TextAlign.right);
      label('2D', Offset(x(qStar) + 4, plot.top + labelSize),
          align: TextAlign.left);
    }

    // Krzywa t8/5(Q); przerwana przy zmianie modelu (skok, gdy F2 ≠ F3).
    const n = 160;
    final lo = Path();
    final hi = Path();
    HeatFlow? prev;
    for (var k = 1; k <= n; k++) {
      final q = xMax * k / n;
      final r = _at(q);
      if (r == null) continue;
      final pLo = Offset(x(q), y(r.t85MinS));
      final pHi = Offset(x(q), y(r.t85MaxS));
      if (prev != r.flow) {
        lo.moveTo(pLo.dx, pLo.dy);
        hi.moveTo(pHi.dx, pHi.dy);
      } else {
        lo.lineTo(pLo.dx, pLo.dy);
        hi.lineTo(pHi.dx, pHi.dy);
      }
      prev = r.flow;
    }
    final line = Paint()
      ..color = (dark ? const Color(0xffeeeeee) : kText)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawPath(lo, line);
    if (result.shape.hasF2Range) canvas.drawPath(hi, line);

    // Bieżący punkt.
    final dot = Paint()..color = (dark ? const Color(0xff8ee6d7) : kArc);
    final px = x(result.heatInputKjMm);
    if (result.isRange) {
      canvas.drawLine(
          Offset(px, y(result.t85MinS)),
          Offset(px, y(result.t85MaxS)),
          Paint()
            ..color = (dark ? const Color(0xff8ee6d7) : kArc)
            ..strokeWidth = 4
            ..strokeCap = StrokeCap.round);
    }
    canvas.drawCircle(
        Offset(px, y((result.t85MinS + result.t85MaxS) / 2)), 5, dot);
    canvas.restore();
  }

  static void _dashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    const dash = 5.0;
    const gap = 4.0;
    final d = b - a;
    final len = d.distance;
    if (len == 0) return;
    final dir = d / len;
    var t = 0.0;
    while (t < len) {
      final end = math.min(t + dash, len);
      canvas.drawLine(a + dir * t, a + dir * end, paint);
      t = end + gap;
    }
  }

  @override
  bool shouldRepaint(CoolingTimePainter old) =>
      old.result.heatInputKjMm != result.heatInputKjMm ||
      old.result.preheatC != result.preheatC ||
      old.result.thicknessMm != result.thicknessMm ||
      old.result.shape != result.shape ||
      old.windowMin != windowMin ||
      old.windowMax != windowMax ||
      old.decimalComma != decimalComma ||
      old.dark != dark ||
      old.textScale != textScale;
}
