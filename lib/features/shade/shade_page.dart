// Filtr przyłbicy: stopień zaciemnienia. Proces + prąd (przy gazie:
// przepływ i grubość) → zalecany numer skali wg EN 169 i dla porównania
// wg ANSI Z49.1 / OSHA. Tabele, źródła i rozbieżności:
// domain/welding/shade_number.dart.
//
// Zasady ekranu: puste pole to komunikat, nie wynik; liczba ponad limit
// wejścia (np. > 2000 A) to błąd pola; na granicy przedziału wyższy
// stopień — poza przepływem gazu wg EN 169, gdzie norma jawnie daje granicę
// przedziałowi niższemu („q ≤ 70 → 4”, zapis „70 < q ≤ 200 l/h”); poza
// tabelą nie pokazujemy wyniku z granicznego przedziału. Udostępnianie
// wymaga obu odczytów w zakresie.
// Bez zapisu i bez bazy.

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/welding/shade_number.dart';

import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../utils/haptic.dart';
import '../../widgets/number_field.dart';
import '../quotes/quote_widgets.dart';
import '../../widgets/workspace_body.dart';

/// Udostępnienie tekstu — wstrzykiwane w testach.
typedef ShadeShareText = Future<void> Function(String text, String subject);

Future<void> _defaultShareText(String text, String subject) async {
  await Share.share(text, subject: subject);
}

class ShadePage extends StatefulWidget {
  const ShadePage({super.key, this.shareText = _defaultShareText});

  final ShadeShareText shareText;

  @override
  State<ShadePage> createState() => _ShadePageState();
}

class _ShadePageState extends State<ShadePage> {
  final _current = TextEditingController();
  final _oxygen = TextEditingController();
  final _acetylene = TextEditingController();
  TextEditingController get _flow =>
      _process == ShadeProcess.oxyCutting ? _oxygen : _acetylene;

  ColorScheme? get _dark => Theme.of(context).brightness == Brightness.dark
      ? Theme.of(context).colorScheme
      : null;
  final _thickness = TextEditingController();

  ShadeProcess _process = ShadeProcess.mma;
  bool _sharing = false;

  @override
  void dispose() {
    for (final c in [_current, _oxygen, _acetylene, _thickness]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _en => context.language == AppLanguage.en;

  /// Pole: puste → null, nieczytelne → NaN (domena odróżnia oba).
  double? _read(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return parseDecimal(t) ?? double.nan;
  }

  ShadeInput get _input => ShadeInput(
        process: _process,
        currentA: _read(_current),
        gasFlowLh: _read(_flow),
        thicknessMm: _read(_thickness),
      );

  String _v(double v) => formatShadeValue(v, en: _en);

  // ── Udostępnianie ──────────────────────────────────────────────────────

  Future<void> _share(ShadeAdvice a) async {
    if (_sharing || a.comparisonShade == null) return;
    setState(() => _sharing = true);
    try {
      final text = shadeShareText(a, en: _en);
      unawaited(Haptic.tap());
      await widget.shareText(
          text,
          context.tr(
              pl: 'Stopień zaciemnienia filtra', en: 'Welding filter shade'));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się udostępnić wyniku.',
                en: 'Could not share the result.'))));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  // ── Budowa ekranu ──────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final input = _input;
    final problems = shadeProblems(input);
    final advice = computeShade(input);

    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(context.tr(
              pl: 'Filtr przyłbicy: stopień zaciemnienia',
              en: 'Welding filter: shade number'))),
      body: WorkspaceBody(
          child: ListView(
        key: const ValueKey('shade-list'),
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          _processSection(),
          _inputSection(problems),
          if (advice == null && _missing(problems))
            KeyedSubtree(
              key: const ValueKey('shade-prompt'),
              child: QuoteNotice(
                adaptToDark: true,
                color: _dark?.onSurfaceVariant ?? kTextSec,
                icon: Icons.edit_outlined,
                text: _process.isGas
                    ? context.tr(
                        pl:
                            'Wpisz przepływ gazu i grubość materiału, aby porównać obie tabele.',
                        en:
                            'Enter the gas flow and material thickness to compare both tables.')
                    : context.tr(
                        pl: 'Wpisz prąd w amperach z ustawień źródła lub z WPS.',
                        en: 'Enter the current in amperes from the power source or WPS.'),
              ),
            ),
          if (advice != null) ...[
            if (advice.comparisonShade == null)
              _resultSection(advice)
            else
              CopyOnLongPress(
                value: shadeShareText(advice, en: _en),
                child: _resultSection(advice),
              ),
            if (advice.comparisonShade != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: FilledButton.icon(
                  key: const ValueKey('shade-share'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                    backgroundColor: kArc,
                    foregroundColor: kOnArc,
                  ),
                  onPressed: _sharing ? null : () => unawaited(_share(advice)),
                  icon: const Icon(Icons.share_outlined),
                  label: Text(
                      context.tr(
                          pl: 'Udostępnij wynik', en: 'Share the result'),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
          ],
          _rowSection(advice),
          _notesSection(),
          KeyedSubtree(
            key: const ValueKey('shade-sources'),
            child: QuoteNotice(
              adaptToDark: true,
              color: kWarn,
              icon: Icons.menu_book_outlined,
              text: context.tr(
                  pl: 'Źródła: EN 169:2002 — tabela doboru (norma wycofana '
                      'w 2022 r., zastąpiona przez EN ISO 16321; tabela za '
                      'DGUV Regel 112-192 zał. 2 i DGUV Information 209-010, '
                      'tabl. 3). OSHA 29 CFR 1910.133(a)(5) — minimum. '
                      'ANSI Z49.1:2005 — zalecany (za OSHA FS-3499). '
                      'Orientacyjnie: decyduje instrukcja przyłbicy i ocena '
                      'ryzyka na stanowisku.',
                  en: 'Sources: EN 169:2002 — selection table (withdrawn in '
                      '2022, replaced by EN ISO 16321; table via DGUV Regel '
                      '112-192 annex 2 and DGUV Information 209-010, table 3). '
                      'OSHA 29 CFR 1910.133(a)(5) — minimum. ANSI Z49.1:2005 '
                      '— suggested (via OSHA FS-3499). Guidance only: the '
                      'helmet manual and the workplace risk assessment '
                      'govern.'),
            ),
          ),
        ],
      )),
    );
  }

  bool _missing(List<ShadeProblem> p) =>
      p.contains(ShadeProblem.currentMissing) ||
      p.contains(ShadeProblem.gasInputMissing);

  Widget _caption(String text, {Key? key}) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(text,
            key: key,
            style: TextStyle(
                fontSize: 12,
                color: _dark?.onSurfaceVariant ?? kTextMut,
                height: 1.35)),
      );

  Widget _field(TextEditingController c, String label,
          {required Key key,
          required String unit,
          String? helper,
          String? error}) =>
      TextField(
        key: key,
        controller: c,
        keyboardType: numberKeyboard(),
        inputFormatters: numberInputFormatters(),
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: label,
          suffixText: unit,
          helperText: helper,
          helperMaxLines: 3,
          errorText: error,
          errorMaxLines: 3,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      );

  // ── Wejście ────────────────────────────────────────────────────────────

  Widget _processSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Proces', en: 'Process'),
      children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final p in ShadeProcess.values)
            Semantics(
              selected: _process == p,
              child: OutlinedButton(
                key: ValueKey('shade-proc-${p.name}'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: _process == p
                      ? _dark?.onPrimaryContainer ?? kOnArc
                      : _dark?.onSurface ?? kText,
                  backgroundColor:
                      _process == p ? _dark?.primaryContainer ?? kArc : null,
                  side: BorderSide(color: _dark?.outlineVariant ?? kBorder),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontSize: 14,
                      fontWeight:
                          _process == p ? FontWeight.w700 : FontWeight.w500),
                ),
                onPressed: () => setState(() => _process = p),
                child: Text(p.label(en: _en), textAlign: TextAlign.center),
              ),
            ),
        ]),
        _caption(_processNote(_process),
            key: const ValueKey('shade-proc-note')),
      ],
    );
  }

  String _processNote(ShadeProcess p) => switch (p) {
        ShadeProcess.mma => context.tr(
            pl: 'EN 169: „elektrody otulone”. ANSI: SMAW.',
            en: 'EN 169: "covered electrodes". ANSI: SMAW.'),
        ShadeProcess.mag => context.tr(
            pl: 'Drut lity i proszkowy w osłonie gazu. EN 169: „MAG”. '
                'ANSI: GMAW i FCAW.',
            en: 'Solid and flux-cored wire with shielding gas. EN 169: '
                '"MAG". ANSI: GMAW and FCAW.'),
        ShadeProcess.migHeavy => context.tr(
            pl: 'EN 169: „MIG na metalach ciężkich” — stale, stale stopowe, '
                'miedź i jej stopy. ANSI nie rozróżnia metalu (GMAW).',
            en: 'EN 169: "MIG with heavy metals" — steels, alloy steels, '
                'copper and its alloys. ANSI does not split by metal (GMAW).'),
        ShadeProcess.migLight => context.tr(
            pl: 'EN 169: „MIG na stopach lekkich” (aluminium). Przy tym samym '
                'prądzie tabela daje do 1 stopnia ciemniej niż dla stali. '
                'ANSI nie rozróżnia metalu (GMAW).',
            en: 'EN 169: "MIG with light alloys" (aluminium). At the same '
                'current the table gives up to 1 shade darker than for '
                'steel. ANSI does not split by metal (GMAW).'),
        ShadeProcess.tig => context.tr(
            pl: 'EN 169: „TIG”, tabela od 10 A. ANSI: GTAW.',
            en: 'EN 169: "TIG", table from 10 A. ANSI: GTAW.'),
        ShadeProcess.arcGouging => context.tr(
            pl: 'Elektroda węglowa i sprężone powietrze. ANSI: CAC-A.',
            en: 'Carbon electrode and compressed air. ANSI: CAC-A.'),
        ShadeProcess.plasmaCutting => context.tr(
            pl: 'EN 169 obejmuje cięcie plazmowe od 100 A. OSHA: wartości dla '
                'łuku widocznego wprost — gdy łuk zasłania cięty materiał, '
                'można jaśniej.',
            en: 'EN 169 covers plasma cutting from 100 A. OSHA: values for an '
                'arc seen directly — when the workpiece hides the arc, a '
                'lighter filter may be used.'),
        ShadeProcess.plasmaWelding => context.tr(
            pl: 'EN 169: wiersz „spawanie mikroplazmowe” (w tabeli do 300 A). '
                'ANSI: PAW.',
            en: 'EN 169: the "microplasma arc welding" row (up to 300 A in '
                'the table). ANSI: PAW.'),
        ShadeProcess.gasWelding => context.tr(
            pl: 'EN 169 dobiera po przepływie acetylenu — podaje go producent '
                'palnika dla nasadki. ANSI/OSHA — po grubości materiału. '
                'Z topnikiem (np. aluminium) płomień świeci na żółto — OSHA '
                'zaleca filtr pochłaniający żółtą linię sodu.',
            en: 'EN 169 selects by acetylene flow — the torch maker gives it '
                'for each tip. ANSI/OSHA — by material thickness. With flux '
                '(e.g. aluminium) the flame glows yellow — OSHA recommends a '
                'filter that absorbs the yellow sodium line.'),
        ShadeProcess.oxyCutting => context.tr(
            pl: 'EN 169 dobiera po przepływie tlenu tnącego (cięcie wzdłuż '
                'linii). ANSI/OSHA — po grubości materiału.',
            en: 'EN 169 selects by cutting oxygen flow (cutting along a '
                'line). ANSI/OSHA — by material thickness.'),
      };

  /// Błąd pola: nie liczba / ≤ 0 albo ponad limit wejścia.
  String? _fieldError(List<ShadeProblem> problems, ShadeProblem invalid,
      ShadeProblem tooHigh, double max, String unit) {
    if (problems.contains(invalid)) {
      return context.tr(
          pl: 'Wpisz liczbę większą od 0.',
          en: 'Enter a number greater than 0.');
    }
    if (problems.contains(tooHigh)) {
      return context.tr(
          pl: 'Za dużo — najwyżej ${_v(max)} $unit. Sprawdź wpisaną liczbę.',
          en: 'Too high — at most ${_v(max)} $unit. Check the number.');
    }
    return null;
  }

  Widget _inputSection(List<ShadeProblem> problems) {
    if (!_process.isGas) {
      final cutting = _process == ShadeProcess.plasmaCutting ||
          _process == ShadeProcess.arcGouging;
      return QuoteSection(
        adaptToDark: true,
        title: context.tr(pl: 'Parametry', en: 'Parameters'),
        children: [
          _field(
            _current,
            cutting
                ? context.tr(
                    pl: 'Prąd cięcia / żłobienia I',
                    en: 'Cutting / gouging current I')
                : context.tr(pl: 'Prąd spawania I', en: 'Welding current I'),
            key: const ValueKey('shade-current'),
            unit: 'A',
            error: _fieldError(problems, ShadeProblem.currentInvalid,
                ShadeProblem.currentTooHigh, kShadeMaxCurrentA, 'A'),
          ),
        ],
      );
    }
    final oxy = _process == ShadeProcess.oxyCutting;
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Parametry', en: 'Parameters'),
      children: [
        _field(
          _flow,
          oxy
              ? context.tr(pl: 'Tlen tnący', en: 'Cutting oxygen')
              : context.tr(pl: 'Acetylen', en: 'Acetylene'),
          key: const ValueKey('shade-flow'),
          unit: 'l/h',
          helper: context.tr(
              pl: 'Z tabeli producenta palnika dla tej nasadki.',
              en: 'From the torch maker\'s table for this tip.'),
          error: _fieldError(problems, ShadeProblem.flowInvalid,
              ShadeProblem.flowTooHigh, kShadeMaxFlowLh, 'l/h'),
        ),
        const SizedBox(height: 12),
        _field(
          _thickness,
          context.tr(pl: 'Grubość materiału', en: 'Material thickness'),
          key: const ValueKey('shade-thickness'),
          unit: 'mm',
          error: _fieldError(problems, ShadeProblem.thicknessInvalid,
              ShadeProblem.thicknessTooHigh, kShadeMaxThicknessMm, 'mm'),
        ),
      ],
    );
  }

  // ── Wynik ──────────────────────────────────────────────────────────────

  Widget _resultSection(ShadeAdvice a) {
    final e = a.en;
    final s = a.ansi;
    final shade = a.comparisonShade;
    final accent = _dark?.primary ?? kArc;
    final warning = _dark?.error ?? kFail;

    Widget rangeNotice(String source, ShadeLookup lookup, String id) {
      final below = lookup.range == ShadeRange.below;
      final range = formatTableRange(lookup.table, en: _en);
      final value = '${_v(lookup.value)} ${lookup.table.unit.symbol}';
      return KeyedSubtree(
        key: ValueKey('shade-$id-${lookup.range.name}'),
        child: QuoteNotice(
          adaptToDark: true,
          color: warning,
          icon: Icons.warning_amber_outlined,
          text: _en
              ? '$source · $value is ${below ? "below" : "above"} the range ($range).'
              : '$source · $value ${below ? "poniżej" : "powyżej"} zakresu ($range).',
        ),
      );
    }

    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Stopień zaciemnienia', en: 'Shade number'),
      children: [
        if (shade != null) ...[
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$shade',
                  key: const ValueKey('shade-comparison'),
                  style: TextStyle(
                      color: accent,
                      fontSize: 32,
                      fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 12),
            Expanded(
                child: Text(
                    context.tr(
                        pl: 'Najwyższy stopień w porównaniu',
                        en: 'Highest shade in comparison'),
                    style: TextStyle(
                        color: _dark?.onSurface ?? kText,
                        fontSize: 15,
                        fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 12),
        ],
        KeyedSubtree(
          key: const ValueKey('shade-status'),
          child: QuoteNotice(
            adaptToDark: true,
            color: shade == null ? kWarn : accent,
            icon: shade == null
                ? Icons.warning_amber_outlined
                : Icons.info_outline,
            text: shadeStatus(a, en: _en),
          ),
        ),
        if (shade != null && shade > kTypicalAutoDarkeningMax)
          KeyedSubtree(
            key: const ValueKey('shade-over13'),
            child: QuoteNotice(
              adaptToDark: true,
              text: context.tr(
                pl: 'Sprawdź zakres filtra. Przyłbica ze skalą do 13 nie obejmuje stopnia $shade.',
                en: 'Check the filter range. A helmet rated up to 13 does not cover shade $shade.',
              ),
            ),
          ),
        if (e != null && e.range != ShadeRange.within)
          rangeNotice('EN 169', e, 'en'),
        if (s != null && s.range != ShadeRange.within)
          rangeNotice('ANSI/OSHA', s, 'ansi'),
        if (e != null && e.range == ShadeRange.within) ...[
          _kv('EN 169:2002', formatShade(e), valueKey: 'shade-en'),
          _caption(formatBand(e, en: _en),
              key: const ValueKey('shade-en-band')),
        ],
        if (s != null && s.range == ShadeRange.within) ...[
          if (e?.range == ShadeRange.within) const Divider(height: 24),
          _kv(
              context.tr(
                  pl: 'ANSI Z49.1 · zalecany', en: 'ANSI Z49.1 · suggested'),
              formatAnsiSuggested(s),
              valueKey: 'shade-ansi-suggested'),
          _kv(context.tr(pl: 'Minimum OSHA', en: 'OSHA minimum'),
              formatShade(s),
              valueKey: 'shade-osha-min'),
          _caption('${a.process.ansiCode} · ${formatBand(s, en: _en)}',
              key: const ValueKey('shade-ansi-band')),
          if (s.band.suggestedHigh == null)
            _caption(context.tr(
                pl: 'W tym zakresie podano tylko minimum.',
                en: 'Only a minimum is given for this range.')),
        ],
        if (s?.range == ShadeRange.within && a.process.isGas)
          _caption(context.tr(
              pl: 'Grubość wg ANSI/OSHA: na granicy przedziału przyjmujemy wyższy stopień.',
              en: 'For ANSI/OSHA thickness limits we use the higher shade at the boundary.')),
      ],
    );
  }

  /// Cały wiersz EN 169 procesu — do doboru zakresu filtra przy zakupie.
  Widget _rowSection(ShadeAdvice? a) {
    final t = en169Table(_process);
    final current = a?.en;
    final rows = <Widget>[];
    var lower = t.from;
    for (final b in t.bands) {
      final l = ShadeLookup(
          table: t,
          band: b,
          from: lower,
          range: ShadeRange.within,
          value: lower);
      final on = a?.comparisonShade != null &&
          current != null &&
          current.band.upTo == b.upTo;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(
            width: 40,
            child: Text('${b.shade}',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color:
                        on ? _dark?.primary ?? kArc : _dark?.onSurface ?? kText,
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          Expanded(
            child: Text(formatBand(l, en: _en),
                style: TextStyle(
                    fontSize: 13.5,
                    color: on
                        ? _dark?.primary ?? kArc
                        : _dark?.onSurfaceVariant ?? kTextSec,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w400)),
          ),
        ]),
      ));
      lower = b.upTo;
    }
    return KeyedSubtree(
      key: const ValueKey('shade-row'),
      child: QuoteSection(
        adaptToDark: true,
        title: context.tr(
            pl: 'Tabela EN 169 — ${_process.label(en: false)}',
            en: 'EN 169 table — ${_process.label(en: true)}'),
        subtitle: [
          context.tr(
              pl: 'Tabela archiwalna z 2002 r.',
              en: 'Historical table from 2002.'),
          shadeBoundaryRule(t, en: _en),
        ].join(' '),
        children: rows,
      ),
    );
  }

  // ── Uwagi ──────────────────────────────────────────────────────────────

  Widget _note(String key, String title, String body) => Padding(
        key: ValueKey(key),
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: _dark?.onSurface ?? kText)),
            const SizedBox(height: 4),
            Text(body,
                style: TextStyle(
                    fontSize: 13,
                    color: _dark?.onSurfaceVariant ?? kTextSec,
                    height: 1.4)),
          ],
        ),
      );

  Widget _notesSection() {
    return QuoteSection(
      adaptToDark: true,
      key: const ValueKey('shade-notes'),
      title: context.tr(pl: 'Ważne', en: 'Important'),
      children: [
        _note(
          'shade-note-bystanders',
          context.tr(pl: 'Pomocnik i osoby obok', en: 'Helper and bystanders'),
          context.tr(
              pl: 'Kto patrzy na łuk — pomocnik, dozór pożarowy — potrzebuje '
                  'tego samego stopnia co spawacz (OSHA FS-3499). Pomocnik, '
                  'który nie patrzy wprost w łuk, może mieć okulary o niższym '
                  'stopniu, np. 1–4 (DGUV 209-010). Stanowisko odgrodź '
                  'zasłonami spawalniczymi EN ISO 25980 — im ciemniejsze, tym '
                  'lepiej pochłaniają UV; ekrany z gołej blachy odbijają UV.',
              en: 'Anyone who watches the arc — helper, fire watch — needs the '
                  'same shade as the welder (OSHA FS-3499). A helper who does '
                  'not look straight into the arc may wear glasses with a '
                  'lower shade, e.g. 1–4 (DGUV 209-010). Screen the work area '
                  'with EN ISO 25980 welding curtains — the darker, the more '
                  'UV they absorb; bare sheet-metal screens reflect UV.'),
        ),
        _note(
          'shade-note-adf',
          context.tr(
              pl: 'Przyłbica samościemniająca (EN 379)',
              en: 'Auto-darkening helmet (EN 379)'),
          context.tr(
              pl: 'Oznaczenie np. „3/9–13 … 1/1/1/2 EN 379”: 3 — stopień '
                  'w stanie jasnym, 9–13 — zakres w stanie ciemnym. Cztery '
                  'cyfry to klasy: optyczna, rozproszenia światła, '
                  'jednorodności i zależności od kąta patrzenia — 1 najlepsza, '
                  '3 najsłabsza. Stan jasny (zwykle 3–4) nie służy do '
                  'spawania: jeśli filtr nie ściemni się po zajarzeniu łuku, '
                  'przerwij pracę. Ochrona UV/IR dobrego filtra działa stale, '
                  'także w stanie jasnym (np. 3M Speedglas 9100 — jak 13).',
              en: 'Marking e.g. "3/9–13 … 1/1/1/2 EN 379": 3 — light-state '
                  'shade, 9–13 — dark-state range. The four digits are the '
                  'classes: optical, diffusion of light, homogeneity and '
                  'angle dependence — 1 best, 3 worst. The light state '
                  '(usually 3–4) is not for welding: if the filter does not '
                  'darken when the arc strikes, stop work. A good filter\'s '
                  'UV/IR protection is permanent, in the light state too '
                  '(e.g. 3M Speedglas 9100 — as shade 13).'),
        ),
        _note(
          'shade-note-conditions',
          context.tr(
              pl: 'Tabela = przeciętne warunki',
              en: 'The table assumes average conditions'),
          context.tr(
              pl: 'EN 169: zależnie od warunków o 1 stopień ciemniej albo '
                  'jaśniej — położenie względem łuku, oświetlenie stanowiska, '
                  'indywidualna wrażliwość wzroku. Długi łuk — o 1 ciemniej '
                  '(DGUV 209-010). OSHA/ANSI: zacznij od filtra za ciemnego, '
                  'by widzieć spoinę, i rozjaśniaj do dobrej widoczności — '
                  'nie poniżej minimum.',
              en: 'EN 169: one shade darker or lighter depending on '
                  'conditions — position relative to the arc, local lighting, '
                  'the welder\'s own eyes. Long arc — one shade darker (DGUV '
                  '209-010). OSHA/ANSI: start with a shade too dark to see '
                  'the weld zone, then go lighter until you see it well — '
                  'never below the minimum.'),
        ),
        _note(
          'shade-note-skin',
          context.tr(pl: 'Skóra i UV', en: 'Skin and UV'),
          context.tr(
              pl: 'UV z łuku parzy skórę jak słońce — także szyję między '
                  'kołnierzem a przyłbicą. Zakryj całe ciało: zapięty '
                  'kołnierz, osłona szyi, rękawice; odsłonięte miejsca — krem '
                  'z filtrem UV do spawania (DGUV 209-010). Przyłbica nagłowna '
                  'osłania też skronie — lepsza niż tarcza ręczna.',
              en: 'Arc UV burns skin like the sun — including the neck between '
                  'the collar and the helmet. Cover the whole body: buttoned '
                  'collar, neck cover, gloves; exposed skin — a welding UV '
                  'cream (DGUV 209-010). A head-mounted helmet also covers '
                  'the temples — better than a hand shield.'),
        ),
      ],
    );
  }

  Widget _kv(String k, String v, {required String valueKey}) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(children: [
          Expanded(
              child: Text(k,
                  style: TextStyle(
                      fontSize: 14,
                      color: _dark?.onSurfaceVariant ?? kTextSec))),
          const SizedBox(width: 8),
          Text(v,
              key: ValueKey(valueKey),
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: _dark?.onSurface ?? kText,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      );
}
