// Kalkulator przedmuchu TIG, energii liniowej (kJ/mm) i preheat/interpass.
// Logika: lib/domain/welding/tig_weld_calc.dart. Wyniki orientacyjne — wiąże WPS.

import 'package:flutter/material.dart';

import '../../domain/welding/heat_input.dart';
import '../../domain/welding/tig_weld_calc.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../widgets/field_caption.dart';
import '../../widgets/help_button.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';
import '../quotes/quote_widgets.dart';

class TigWeldCalcPage extends StatefulWidget {
  const TigWeldCalcPage({super.key});

  @override
  State<TigWeldCalcPage> createState() => _TigWeldCalcPageState();
}

class _TigWeldCalcPageState extends State<TigWeldCalcPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);

  final _od = TextEditingController(text: '60,3');
  final _wall = TextEditingController(text: '2,0');
  final _len = TextEditingController(text: '1000');
  final _flow = TextEditingController(text: '15');
  final _e90 = TextEditingController(text: '0');
  final _e45 = TextEditingController(text: '0');
  final _valves = TextEditingController(text: '0');
  final _extra = TextEditingController();
  final _target = TextEditingController(text: '50');
  final _nOverride = TextEditingController();
  final _measured = TextEditingController();

  WeldingProcess _process = WeldingProcess.gtaw;
  final _u = TextEditingController(text: '12');
  final _i = TextEditingController(text: '100');
  final _v = TextEditingController(text: '100');
  final _eta = TextEditingController();
  final _wpsMin = TextEditingController();
  final _wpsMax = TextEditingController();
  bool _austeniticHi = true;

  PreheatMaterialGroup _group = PreheatMaterialGroup.austenitic;
  final _thick = TextEditingController(text: '3');
  final _carbon = TextEditingController();

  bool get _en => context.language == AppLanguage.en;

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in [
      _od, _wall, _len, _flow, _e90, _e45, _valves, _extra, _target,
      _nOverride, _measured, _u, _i, _v, _eta, _wpsMin, _wpsMax, _thick,
      _carbon,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  String _n(double v, [int d = 1]) {
    if (!v.isFinite) return '—';
    final s = v.toStringAsFixed(d);
    return _en ? s : s.replaceAll('.', ',');
  }

  double? _parse(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return parseDecimal(t);
  }

  int? _parseCount(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return 0;
    final v = parseDecimal(t);
    if (v == null || v != v.roundToDouble()) return null;
    return v.toInt();
  }

  String _purgeProblem(TigPurgeProblem p) => switch (p) {
        TigPurgeProblem.geometry => context.tr(
            pl: 'Geometria: OD, ścianka i długość > 0, a OD większe niż 2 × ścianka.',
            en: 'Geometry: OD, wall and length > 0, and OD greater than 2 × wall.'),
        TigPurgeProblem.flow => context.tr(
            pl: 'Przepływ argonu musi być większy od 0 L/min.',
            en: 'Argon flow must be greater than 0 L/min.'),
        TigPurgeProblem.fittings => context.tr(
            pl: 'Kolana i zawory: liczby całkowite 0…40.',
            en: 'Elbows and valves: whole numbers from 0 to 40.'),
        TigPurgeProblem.extraVolume => context.tr(
            pl: 'Dodatkowa objętość: liczba ≥ 0 L.',
            en: 'Extra volume: a number ≥ 0 L.'),
        TigPurgeProblem.targetPpm => context.tr(
            pl: 'Cel O₂: liczba większa od 0 i mniejsza niż 210 000 ppm.',
            en: 'O₂ target: a number greater than 0 and below 210 000 ppm.'),
        TigPurgeProblem.volumeChanges => context.tr(
            pl: 'Liczba wymian objętości: liczba większa od 0.',
            en: 'Volume changes: a number greater than 0.'),
        TigPurgeProblem.measuredPpm => context.tr(
            pl: 'Pomiar O₂: liczba ≥ 0 ppm.',
            en: 'O₂ reading: a number ≥ 0 ppm.'),
        TigPurgeProblem.outOfRange => context.tr(
            pl: 'Dane są poza zakresem obliczeń.',
            en: 'Values are outside the calculation range.'),
      };

  String _hiProblem(HeatInputGuideProblem p) => switch (p) {
        HeatInputGuideProblem.voltage => context.tr(
            pl: 'Napięcie: liczba większa od 0 i nie większa niż 80 V.',
            en: 'Voltage: a number greater than 0 and at most 80 V.'),
        HeatInputGuideProblem.current => context.tr(
            pl: 'Prąd: liczba większa od 0 i nie większa niż 2000 A.',
            en: 'Current: a number greater than 0 and at most 2000 A.'),
        HeatInputGuideProblem.travel => context.tr(
            pl: 'Prędkość: liczba większa od 0 i nie większa niż 5000 mm/min.',
            en: 'Travel speed: a number greater than 0 and at most 5000 mm/min.'),
        HeatInputGuideProblem.efficiency => context.tr(
            pl: 'Sprawność k: liczba z przedziału (0; 1].',
            en: 'Efficiency k: a number in (0; 1].'),
        HeatInputGuideProblem.wpsRange => context.tr(
            pl: 'Zakres WPS: min nie może być większe od max, a max musi być > 0.',
            en: 'WPS range: min cannot exceed max, and max must be > 0.'),
        HeatInputGuideProblem.uncomputable => context.tr(
            pl: 'Z tych danych nie da się policzyć energii liniowej.',
            en: 'Heat input cannot be calculated from these values.'),
      };

  String _groupLabel(PreheatMaterialGroup g) => switch (g) {
        PreheatMaterialGroup.carbon =>
          context.tr(pl: 'Stal węglowa (P-No 1)', en: 'Carbon steel (P-No 1)'),
        PreheatMaterialGroup.lowAlloy => context.tr(
            pl: 'Niskostopowa (P-No 3)', en: 'Low-alloy (P-No 3)'),
        PreheatMaterialGroup.crMo125 => '1,25Cr-0,5Mo (P-No 4)',
        PreheatMaterialGroup.crMo225 => '2,25Cr-1Mo (P-No 5A)',
        PreheatMaterialGroup.highCrMo =>
          context.tr(pl: '5–9Cr (P-No 5B)', en: '5–9Cr (P-No 5B)'),
        PreheatMaterialGroup.martensitic => context.tr(
            pl: 'Martenzytyczna (P-No 6)', en: 'Martensitic (P-No 6)'),
        PreheatMaterialGroup.austenitic => context.tr(
            pl: 'Austenityczna nierdzewna (P-No 8)',
            en: 'Austenitic stainless (P-No 8)'),
        PreheatMaterialGroup.duplex => 'Duplex',
        PreheatMaterialGroup.p91 => 'P91 / P-No 15E',
        PreheatMaterialGroup.aluminium =>
          context.tr(pl: 'Aluminium', en: 'Aluminium'),
        PreheatMaterialGroup.nickel =>
          context.tr(pl: 'Stopy niklu', en: 'Nickel alloys'),
      };

  String _processLabel(WeldingProcess p) => switch (p) {
        WeldingProcess.gtaw => 'TIG 141',
        WeldingProcess.gmaw => 'MIG/MAG 131/135',
        WeldingProcess.smaw => 'MMA 111',
        WeldingProcess.saw => 'SAW 121',
        WeldingProcess.fcawG => 'FCAW-G',
        WeldingProcess.fcawS => 'FCAW-S',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Przedmuch Tig, energia i preheat',
            en: 'Tig purge, arc energy and preheat')),
        actions: [HelpButton(help: kHelpTigWeldCalc)],
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabs: [
            Tab(text: context.tr(pl: 'Przedmuch', en: 'Purge')),
            Tab(text: context.tr(pl: 'Energia kJ/mm', en: 'Arc energy')),
            Tab(text: context.tr(pl: 'Preheat / interpass', en: 'Preheat / interpass')),
          ],
        ),
      ),
      body: WorkspaceBody(
        child: TabBarView(
          controller: _tabs,
          children: [
            _purgeTab(),
            _heatTab(),
            _preheatTab(),
          ],
        ),
      ),
    );
  }

  Widget _purgeTab() {
    final od = _parse(_od);
    final wall = _parse(_wall);
    final len = _parse(_len);
    final flow = _parse(_flow);
    final e90 = _parseCount(_e90);
    final e45 = _parseCount(_e45);
    final valves = _parseCount(_valves);
    final extra = _extra.text.trim().isEmpty ? 0.0 : _parse(_extra);
    final target = _parse(_target);
    final nOver = _nOverride.text.trim().isEmpty ? null : _parse(_nOverride);
    final measured =
        _measured.text.trim().isEmpty ? null : _parse(_measured);

    TigPurgeOutcome? outcome;
    final parseFail = od == null ||
        wall == null ||
        len == null ||
        flow == null ||
        e90 == null ||
        e45 == null ||
        valves == null ||
        extra == null ||
        target == null ||
        (_nOverride.text.trim().isNotEmpty && nOver == null) ||
        (_measured.text.trim().isNotEmpty && measured == null);
    if (!parseFail) {
      outcome = computeTigPurge(TigPurgeInput(
        odMm: od,
        wallMm: wall,
        lengthMm: len,
        flowLpm: flow,
        elbows90: e90,
        elbows45: e45,
        valves: valves,
        extraVolumeL: extra,
        targetPpm: target,
        volumeChanges: nOver,
        measuredPpm: measured,
      ));
    }

    return ListView(
      key: const ValueKey('tig-purge-list'),
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        QuoteNotice(
          key: const ValueKey('tig-purge-disclaimer'),
          adaptToDark: true,
          color: kWarn,
          icon: Icons.warning_amber_outlined,
          text: context.tr(
            pl: 'Czas i zużycie są orientacyjne (pełne wymieszanie / N wymian). '
                'Przed spawaniem sprawdź tlen analizatorem. Wiąże WPS i specyfikacja.',
            en: 'Time and gas use are indicative (perfect mixing / N volume changes). '
                'Check oxygen with an analyser before welding. The WPS and specification are binding.',
          ),
        ),
        _field(_od, 'tig-od', context.tr(pl: 'Średnica zewnętrzna OD', en: 'Outside diameter OD'), 'mm'),
        _field(_wall, 'tig-wall', context.tr(pl: 'Grubość ścianki', en: 'Wall thickness'), 'mm'),
        _field(_len, 'tig-len', context.tr(pl: 'Długość odcinka / spoola', en: 'Section / spool length'), 'mm'),
        _field(_flow, 'tig-flow', context.tr(pl: 'Przepływ argonu', en: 'Argon flow'), 'L/min'),
        const SizedBox(height: 8),
        Text(context.tr(pl: 'Kolana i zawory (opcjonalnie)', en: 'Elbows and valves (optional)'),
            style: TextStyle(color: context.calcTextSec, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        _field(_e90, 'tig-e90', context.tr(pl: 'Kolana 90° LR', en: '90° LR elbows'), 'szt.', false),
        _field(_e45, 'tig-e45', context.tr(pl: 'Kolana 45° LR', en: '45° LR elbows'), 'szt.', false),
        _field(_valves, 'tig-valves', context.tr(pl: 'Zawory', en: 'Valves'), 'szt.', false),
        _field(_extra, 'tig-extra', context.tr(pl: 'Dodatkowa objętość', en: 'Extra volume'), 'L'),
        _field(_target, 'tig-target', context.tr(pl: 'Cel tlenu', en: 'Oxygen target'), 'ppm O₂'),
        _field(_nOverride, 'tig-n', context.tr(pl: 'Wymiany objętości (puste = zalecane)', en: 'Volume changes (empty = recommended)')),
        _field(_measured, 'tig-o2', context.tr(pl: 'Pomiar O₂ (kontrola)', en: 'O₂ reading (check)'), 'ppm'),
        const SizedBox(height: 8),
        if (parseFail)
          QuoteNotice(
            key: const ValueKey('tig-purge-error'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
              pl: 'Uzupełnij pola liczbami. Puste, NaN i nieskończoność nie dają wyniku.',
              en: 'Fill the fields with numbers. Empty, NaN and infinity give no result.',
            ),
          )
        else if (outcome!.result == null)
          QuoteNotice(
            key: const ValueKey('tig-purge-error'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: outcome.problems.map(_purgeProblem).join('\n'),
          )
        else
          _purgeResults(outcome.result!),
      ],
    );
  }

  Widget _purgeResults(TigPurgeResult r) {
    final timeMin = r.timeSec / 60.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            Readout(
              key: const ValueKey('tig-purge-volume'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Objętość wnętrza', en: 'Internal volume'),
              value: _n(r.totalVolumeL, 3),
              unit: 'L',
              hot: true,
            ),
            Readout(
              key: const ValueKey('tig-purge-n'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Zalecane wymiany N', en: 'Recommended changes N'),
              value: _n(r.recommendedChanges, 2),
            ),
            Readout(
              key: const ValueKey('tig-purge-time'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Czas przedmuchu', en: 'Purge time'),
              value: _n(r.timeSec, 0),
              unit: 's  ·  ${_n(timeMin, 2)} min',
              hot: true,
            ),
            Readout(
              key: const ValueKey('tig-purge-gas'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Zużycie argonu', en: 'Argon consumption'),
              value: _n(r.gasL, 2),
              unit: 'L',
            ),
            Readout(
              key: const ValueKey('tig-purge-residual'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Szacowany O₂ po N', en: 'Estimated O₂ after N'),
              value: _n(r.estimatedResidualPpm, 1),
              unit: 'ppm',
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            pl: 'Rura ${_n(r.pipeVolumeL, 3)} L + kształtki ${_n(r.fittingsVolumeL, 3)} L. '
                'ID ${_n(r.idMm, 1)} mm. Użyte N = ${_n(r.usedChanges, 2)}.',
            en: 'Pipe ${_n(r.pipeVolumeL, 3)} L + fittings ${_n(r.fittingsVolumeL, 3)} L. '
                'ID ${_n(r.idMm, 1)} mm. Used N = ${_n(r.usedChanges, 2)}.',
          ),
          style: TextStyle(color: context.calcTextSec, height: 1.35),
        ),
        if (r.oxygenOk != null) ...[
          const SizedBox(height: 8),
          QuoteNotice(
            key: ValueKey(r.oxygenOk! ? 'tig-o2-ok' : 'tig-o2-high'),
            adaptToDark: true,
            color: r.oxygenOk! ? context.calcPass : context.calcFail,
            icon: r.oxygenOk! ? Icons.check_circle_outline : Icons.error_outline,
            text: r.oxygenOk!
                ? context.tr(
                    pl: 'Pomiar ${_n(r.measuredPpm!, 0)} ppm ≤ cel ${_n(r.targetPpm, 0)} ppm.',
                    en: 'Reading ${_n(r.measuredPpm!, 0)} ppm ≤ target ${_n(r.targetPpm, 0)} ppm.')
                : context.tr(
                    pl: 'Pomiar ${_n(r.measuredPpm!, 0)} ppm powyżej celu ${_n(r.targetPpm, 0)} ppm — przedmuchuj dalej.',
                    en: 'Reading ${_n(r.measuredPpm!, 0)} ppm is above the ${_n(r.targetPpm, 0)} ppm target — keep purging.'),
          ),
        ],
      ],
    );
  }

  Widget _heatTab() {
    final u = _parse(_u);
    final i = _parse(_i);
    final v = _parse(_v);
    final eta = _eta.text.trim().isEmpty ? null : _parse(_eta);
    final wMin = _wpsMin.text.trim().isEmpty ? null : _parse(_wpsMin);
    final wMax = _wpsMax.text.trim().isEmpty ? null : _parse(_wpsMax);
    final parseFail = u == null ||
        i == null ||
        v == null ||
        (_eta.text.trim().isNotEmpty && eta == null) ||
        (_wpsMin.text.trim().isNotEmpty && wMin == null) ||
        (_wpsMax.text.trim().isNotEmpty && wMax == null);

    HeatInputGuideOutcome? outcome;
    if (!parseFail) {
      outcome = computeHeatInputGuide(HeatInputGuideInput(
        volts: u,
        amps: i,
        travelMmPerMin: v,
        process: _process,
        efficiencyOverride: eta,
        wpsMinKjMm: wMin,
        wpsMaxKjMm: wMax,
        austeniticStainless: _austeniticHi,
      ));
    }

    return ListView(
      key: const ValueKey('tig-hi-list'),
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        QuoteNotice(
          adaptToDark: true,
          color: kWarn,
          icon: Icons.warning_amber_outlined,
          text: context.tr(
            pl: 'HI [kJ/mm] = U·I·60 / (1000·v) · k wg EN 1011-1 (TIG 0,6; MIG/MAG i MMA 0,8; SAW 1,0). '
                'Porównuj z WPS w tej samej konwencji.',
            en: 'HI [kJ/mm] = U·I·60 / (1000·v) · k per EN 1011-1 (TIG 0.6; MIG/MAG and MMA 0.8; SAW 1.0). '
                'Compare with the WPS in the same convention.',
          ),
        ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in [
            WeldingProcess.gtaw,
            WeldingProcess.gmaw,
            WeldingProcess.smaw,
            WeldingProcess.saw,
          ])
            ChoiceChip(
              key: ValueKey('tig-proc-${p.code}'),
              label: Text(_processLabel(p)),
              selected: _process == p,
              onSelected: (_) => setState(() => _process = p),
            ),
        ]),
        const SizedBox(height: 12),
        _field(_u, 'tig-u', context.tr(pl: 'Napięcie U', en: 'Voltage U'), 'V'),
        _field(_i, 'tig-i', context.tr(pl: 'Prąd I', en: 'Current I'), 'A'),
        _field(_v, 'tig-v', context.tr(pl: 'Prędkość v', en: 'Travel speed v'), 'mm/min'),
        _field(_eta, 'tig-eta', context.tr(pl: 'k z WPS (puste = EN 1011-1)', en: 'k from WPS (empty = EN 1011-1)')),
        _field(_wpsMin, 'tig-wps-min', context.tr(pl: 'WPS min', en: 'WPS min'), 'kJ/mm'),
        _field(_wpsMax, 'tig-wps-max', context.tr(pl: 'WPS max', en: 'WPS max'), 'kJ/mm'),
        SwitchListTile(
          key: const ValueKey('tig-austenitic'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.tr(
              pl: 'Stal nierdzewna austenityczna',
              en: 'Austenitic stainless steel')),
          subtitle: Text(context.tr(
              pl: 'Ostrzeżenie przy HI > 1,5 kJ/mm, gdy WPS nie podaje max.',
              en: 'Warn when HI > 1.5 kJ/mm and the WPS gives no max.')),
          value: _austeniticHi,
          onChanged: (v) => setState(() => _austeniticHi = v),
        ),
        if (parseFail)
          QuoteNotice(
            key: const ValueKey('tig-hi-error'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
              pl: 'Uzupełnij U, I i v liczbami. Puste, NaN i nieskończoność nie dają wyniku.',
              en: 'Fill U, I and v with numbers. Empty, NaN and infinity give no result.',
            ),
          )
        else if (outcome!.result == null)
          QuoteNotice(
            key: const ValueKey('tig-hi-error'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: outcome.problems.map(_hiProblem).join('\n'),
          )
        else
          _heatResults(outcome.result!),
      ],
    );
  }

  Widget _heatResults(HeatInputGuideResult r) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            Readout(
              key: const ValueKey('tig-hi-result'),
              adaptiveSurface: true,
              label: context.tr(pl: 'Energia liniowa HI', en: 'Heat input HI'),
              value: _n(r.heatInputKjMm, 3),
              unit: 'kJ/mm',
              hot: true,
            ),
            Readout(
              adaptiveSurface: true,
              label: context.tr(pl: 'Energia łuku', en: 'Arc energy'),
              value: _n(r.arcEnergyKjMm, 3),
              unit: 'kJ/mm',
            ),
            Readout(
              adaptiveSurface: true,
              label: 'k',
              value: _n(r.efficiency, 1),
              unit: 'EN 1011-1',
            ),
          ],
        ),
        if (r.typicalWindowWarning)
          QuoteNotice(
            key: const ValueKey('tig-hi-window'),
            adaptToDark: true,
            color: kWarn,
            icon: Icons.info_outline,
            text: context.tr(
              pl: 'Parametry są poza typowym oknem tego procesu. Wynik jest policzony, ale sprawdź WPS.',
              en: 'Parameters are outside the typical window for this process. The result is calculated; check the WPS.',
            ),
          ),
        if (r.austeniticWarning)
          QuoteNotice(
            key: const ValueKey('tig-hi-austenitic'),
            adaptToDark: true,
            color: kWarn,
            icon: Icons.warning_amber_outlined,
            text: context.tr(
              pl: 'HI powyżej 1,5 kJ/mm — typowy max WPS dla stali austenitycznej często leży niżej. Wiąże Twój WPS.',
              en: 'HI is above 1.5 kJ/mm — a typical austenitic WPS max is often lower. Your WPS is binding.',
            ),
          ),
        if (r.wpsVerdict == WpsRangeVerdict.inRange)
          QuoteNotice(
            key: const ValueKey('tig-hi-wps-ok'),
            adaptToDark: true,
            color: context.calcPass,
            icon: Icons.check_circle_outline,
            text: context.tr(pl: 'Wynik mieści się w zakresie WPS.', en: 'The result is within the WPS range.'),
          ),
        if (r.wpsVerdict == WpsRangeVerdict.belowMin ||
            r.wpsVerdict == WpsRangeVerdict.aboveMax)
          QuoteNotice(
            key: const ValueKey('tig-hi-wps-out'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
              pl: 'Wynik jest poza zakresem WPS.',
              en: 'The result is outside the WPS range.',
            ),
          ),
      ],
    );
  }

  Widget _preheatTab() {
    final t = _parse(_thick);
    final c = _carbon.text.trim().isEmpty ? null : _parse(_carbon);
    final parseFail =
        t == null || (_carbon.text.trim().isNotEmpty && c == null);
    final result = parseFail
        ? null
        : computePreheatGuide(
            group: _group,
            thicknessMm: t,
            carbonPct: c,
          );

    return ListView(
      key: const ValueKey('tig-preheat-list'),
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        QuoteNotice(
          key: const ValueKey('tig-preheat-disclaimer'),
          adaptToDark: true,
          color: kWarn,
          icon: Icons.warning_amber_outlined,
          text: context.tr(
            pl: 'Wartości orientacyjne wg grupy materiałowej i grubości (EN 1011-2 / ASME). '
                'Obowiązuje WPS. To nie jest temperatura wymagana.',
            en: 'Indicative values by material group and thickness (EN 1011-2 / ASME). '
                'The WPS applies. This is not a required temperature.',
          ),
        ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final g in PreheatMaterialGroup.values)
            ChoiceChip(
              key: ValueKey('tig-group-${g.name}'),
              label: Text(_groupLabel(g)),
              selected: _group == g,
              onSelected: (_) => setState(() => _group = g),
            ),
        ]),
        const SizedBox(height: 12),
        _field(_thick, 'tig-thick', context.tr(pl: 'Grubość', en: 'Thickness'), 'mm'),
        if (_group == PreheatMaterialGroup.carbon)
          _field(_carbon, 'tig-carbon',
              context.tr(pl: 'Węgiel C (puste = strona bezpieczna)', en: 'Carbon C (empty = safe side)'), '%'),
        if (parseFail || result == null)
          QuoteNotice(
            key: const ValueKey('tig-preheat-error'),
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
              pl: 'Podaj grubość większą od 0 i nie większą niż 200 mm.',
              en: 'Enter a thickness greater than 0 and at most 200 mm.',
            ),
          )
        else ...[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              Readout(
                key: const ValueKey('tig-preheat-min'),
                adaptiveSurface: true,
                label: context.tr(pl: 'Min. preheat', en: 'Min. preheat'),
                value: '${result.minPreheatC}',
                unit: '°C',
                hot: true,
              ),
              if (result.minInterpassC != null)
                Readout(
                  key: const ValueKey('tig-interpass-min'),
                  adaptiveSurface: true,
                  label: context.tr(pl: 'Min. międzyściegowa', en: 'Min. interpass'),
                  value: '${result.minInterpassC}',
                  unit: '°C',
                ),
              Readout(
                key: const ValueKey('tig-interpass-max'),
                adaptiveSurface: true,
                label: context.tr(pl: 'Max międzyściegowa', en: 'Max interpass'),
                value: '${result.maxInterpassC}',
                unit: '°C',
                hot: true,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _en ? result.sourceEn : result.sourcePl,
            style: TextStyle(color: context.calcTextSec, height: 1.35),
          ),
        ],
      ],
    );
  }

  Widget _field(
    TextEditingController c,
    String key,
    String label,
    [String? unit, bool decimal = true]) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: FieldCaption(
          label: label,
          builder: (fieldLabel, _) => TextField(
            key: ValueKey(key),
            controller: c,
            keyboardType: numberKeyboard(decimal: decimal),
            inputFormatters: numberInputFormatters(decimal: decimal),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: fieldLabel,
              suffixText: unit,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
      );
}
