import '../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n/app_language.dart';
import '../services/orbital_tig.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/workspace_body.dart';
import '../widgets/field_pair.dart';
import '../widgets/field_caption.dart';

const _symbols = ['Segoe UI', 'Noto Sans', 'Arial Unicode MS'];

/// Fixed minimum number of decimals without changing the entered dimensions.
String _number(double value, [int digits = 0]) {
  final fixed = value.toStringAsFixed(digits);
  return double.tryParse(fixed) == value ? fixed : value.toString();
}

typedef _Run = ({double od, double wall, double volts, OrbitalEstimate estimate});

final _kHelpOrbital = ScreenHelp(
  titlePl: 'Orbital TIG — parametry startowe',
  titleEn: 'Orbital TIG — starting parameters',
  bodyPl:
      'Szacuje prąd w czterech kolejnych sektorach, '
      'prędkość obrotu, czas spoiny i energię liniową dla cienkościennej rury '
      'spawanej autogenicznie (bez drutu). Wartości startowe — produkcja zawsze wg WPS.',
  bodyEn:
      'Estimates current in four successive sectors, '
      'travel speed, weld time and heat input for thin-wall autogenous tube '
      '(no filler). Starting values — production parameters always per the WPS.',
  stepsPl: [
    HelpStep('OD', 'Średnica zewnętrzna rury w mm (np. 25.4).'),
    HelpStep('t', 'Grubość ścianki w mm (np. 1.65). Musi być < OD/2.'),
    HelpStep('V', 'Napięcie łuku 6–20 V (typowo 8–12 V dla 316L).'),
    HelpStep('OK', 'Sprawdź przygotowanie złącza i graniczny poziom tlenu w WPS.'),
  ],
  stepsEn: [
    HelpStep('OD', 'Tube outside diameter in mm (e.g. 25.4).'),
    HelpStep('t', 'Wall thickness in mm (e.g. 1.65). Must be < OD/2.'),
    HelpStep('V', 'Arc voltage 6–20 V (typically 8–12 V for 316L).'),
    HelpStep('OK', 'Check joint preparation and the oxygen limit in the WPS.'),
  ],
);

/// Orbital TIG starting-parameter helper for thin-wall stainless tube.
class OrbitalTigScreen extends StatefulWidget {
  const OrbitalTigScreen({super.key});

  @override
  State<OrbitalTigScreen> createState() => _OrbitalTigScreenState();
}

class _OrbitalTigScreenState extends State<OrbitalTigScreen> {
  final _od = TextEditingController();
  final _wall = TextEditingController();
  final _volts = TextEditingController(text: '10');

  // Welder stamp / WPS ref — optional traceability tag stamped onto the
  // copied parameter string so a foreman receiving the paste knows WHO ran
  // the head and against WHICH procedure. Kept as one free-text field to
  // avoid adding rows the welder must tap through in gloves.
  final _trace = TextEditingController();

  _Run? _run;
  String? _error;
  // P1-30: per-field error surfacing — keeps the cross-field banner free for the
  // real-vs-impossible (wall > OD/2) error while parse / range complaints show
  // under the offending field.
  String? _odError;
  String? _wallError;
  String? _voltsError;
  // P1-19: debounce mid-typing recompute so a welder paging through 25.4 doesn't
  // see the wall>OD/2 banner flash for one frame while the digits are still
  // being keyed in. Also lets us key the recompute off the SETTLED text rather
  // than every single character.
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _od.dispose();
    _wall.dispose();
    _volts.dispose();
    _trace.dispose();
    super.dispose();
  }

  double? _p(String s) =>
      s.trim().isEmpty ? null : parseDecimal(s);

  // P1-19: schedule a recompute ~150 ms after the last keystroke. If another
  // keystroke arrives the prior timer is cancelled — only the trailing edge
  // fires _calc.
  void _scheduleCalc() {
    _debounce?.cancel();
    // A previous report must not be copied with new dimensions.
    setState(() {
      _run = null;
      _error = _odError = _wallError = _voltsError = null;
    });
    _debounce = Timer(const Duration(milliseconds: 150), _calc);
  }

  void _calc() {
    if (!mounted) return;
    setState(() {
      _error = null;
      _run = null;
      _odError = null;
      _wallError = null;
      _voltsError = null;
      final odTxt = _od.text.trim();
      final wallTxt = _wall.text.trim();
      final voltsTxt = _volts.text.trim();
      final od = _p(odTxt);
      final wall = _p(wallTxt);
      // P1-30: if the user typed something in volts that doesn't parse OR is
      // out of the 6–20 V band we flag it and DO NOT silently fall through to
      // the 10 V default. Empty stays 10 V (label hint communicates the range).
      double v = 10;
      if (voltsTxt.isNotEmpty) {
        final parsed = _p(voltsTxt);
        if (parsed == null) {
          _voltsError = context.tr(
              pl: 'Sprawdź wartość', en: 'Check value');
        } else if (parsed < 0) {
          // P1-30: reject negative V (no negative voltage on a constant-current
          // power source for orbital TIG).
          _voltsError = context.tr(
              pl: 'Napięcie nie może być ujemne',
              en: 'Voltage cannot be negative');
        } else if (parsed < 6 || parsed > 20) {
          _voltsError = context.tr(
              pl: 'Sprawdź wartość (6–20 V)',
              en: 'Check value (6–20 V)');
        } else {
          v = parsed;
        }
      }
      // P1-30: OD sanity band 0 < OD ≤ 1000 mm — covers everything from
      // hypodermic-tube up to small-bore process pipe; anything beyond is a
      // typo, not a real orbital head.
      if (odTxt.isNotEmpty) {
        if (od == null) {
          _odError = context.tr(pl: 'Sprawdź wymiar', en: 'Check value');
        } else if (od < 0) {
          _odError = context.tr(
              pl: 'OD nie może być ujemne', en: 'OD cannot be negative');
        } else if (od == 0 || od > 1000) {
          _odError = context.tr(pl: 'Sprawdź wymiar', en: 'Check value');
        }
      }
      // P1-30: wall sanity band 0 < t ≤ 25 mm.
      if (wallTxt.isNotEmpty) {
        if (wall == null) {
          _wallError = context.tr(pl: 'Sprawdź wymiar', en: 'Check value');
        } else if (wall < 0) {
          _wallError = context.tr(
              pl: 'Ścianka nie może być ujemna',
              en: 'Wall cannot be negative');
        } else if (wall == 0 || wall > 25) {
          _wallError = context.tr(pl: 'Sprawdź wymiar', en: 'Check value');
        }
      }
      // P1-19: don't surface "fill these in" / "wall>OD/2" while the welder is
      // still typing into an empty field — bail out silently and let the next
      // debounce tick re-evaluate.
      if (odTxt.isEmpty || wallTxt.isEmpty) {
        return;
      }
      if (_odError != null || _wallError != null || _voltsError != null) {
        return;
      }
      if (od == null || od <= 0) {
        _error = context.tr(
            pl: 'Podaj średnicę zewnętrzną rury OD (mm)',
            en: 'Enter tube outside diameter OD (mm)');
        return;
      }
      if (wall == null || wall <= 0) {
        _error = context.tr(
            pl: 'Podaj grubość ścianki (mm)',
            en: 'Enter wall thickness (mm)');
        return;
      }
      // P1-19: cross-field "wall > OD/2" only fires when BOTH fields are
      // settled and non-empty (guarded above). No more mid-typing flash.
      if (wall >= od / 2) {
        _error = context.tr(
            pl: 'Ścianka musi być mniejsza niż połowa OD',
            en: 'Wall must be less than half the OD');
        return;
      }
      // Model range: autogenous thin-wall tube. Outside it — a message, not
      // an extrapolated number (168 × 6 mm gave 308 A, 273 × 10 mm 513 A).
      switch (checkOrbitalRange(odMm: od, wallMm: wall)) {
        case OrbitalRange.invalidGeometry:
        case OrbitalRange.belowResolution:
          _error = context.tr(pl: 'Wymiary poza zakresem kalkulatora. Sprawdź wartości w mm.',
              en: 'Dimensions outside calculator range. Check the values in mm.');
          return;
        case OrbitalRange.wallTooThick:
          _error = context.tr(
              pl: 'Ścianka > ${kOrbitalMaxWallMm.toStringAsFixed(0)} mm — poza zakresem '
                  'orbitalu autogenicznego (bez drutu). Potrzebna faza, drut i kilka '
                  'przejść — parametry wg WPS i programu głowicy.',
              en: 'Wall > ${kOrbitalMaxWallMm.toStringAsFixed(0)} mm — outside autogenous '
                  '(no filler) orbital. A bevel, filler wire and several passes are '
                  'needed — parameters per the WPS and the weld head program.');
          return;
        case OrbitalRange.currentTooHigh:
          _error = context.tr(
              pl: 'Prąd bazowy > ${kOrbitalMaxCurrentA.toStringAsFixed(0)} A — poza '
                  'zakresem modelu dla cienkościennych rurek. Parametry wg WPS '
                  'i programu głowicy.',
              en: 'Base current > ${kOrbitalMaxCurrentA.toStringAsFixed(0)} A — outside '
                  'the thin-wall tube model. Parameters per the WPS and the weld '
                  'head program.');
          return;
        case OrbitalRange.ok:
          break;
      }
      _run = (od: od, wall: wall, volts: v,
          estimate: estimateOrbital(odMm: od, wallMm: wall, arcVolts: v));
    });
  }

  // P1-04: AppBar "Wyczyść" handler — wipes every input controller and the
  // computed estimate so the welder can start a fresh tube without manually
  // long-pressing each field in gloves. _volts is restored to the documented
  // default (10 V) so the next calc still has a sane fallback.
  void _clearAll() {
    _debounce?.cancel();
    FocusScope.of(context).unfocus();
    _od.clear();
    _wall.clear();
    _trace.clear();
    _volts.text = '10';
    setState(() {
      _run = null;
      _error = null;
      _odError = null;
      _wallError = null;
      _voltsError = null;
    });

  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    final e = run?.estimate;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(context.tr(
            pl: 'Orbital TIG — parametry', en: 'Orbital TIG — parameters')),
        actions: [
          // P1-04: explicit reset/clear-all so the welder doesn't have to
          // long-press every TextField between back-to-back tube setups.
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
            onPressed: _clearAll,
          ),
          // P1-14: in-AppBar Help — surfaces the assumptions (autogenous,
          // thin-wall, starting values only) without leaving the screen.
          HelpButton(help: _kHelpOrbital),
        ],
      ),
      body: WorkspaceBody(child: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          // ── DISCLAIMER ──────────────────────────────────────────────────
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Icon(Icons.warning_amber_rounded,
                      color: colors.primary, size: 18),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    label: context.tr(pl: 'Ostrzeżenie', en: 'Warning'),
                    child: Text(
                      context.tr(
                        pl: 'Wartości startowe do próby. '
                            'Parametry produkcyjne zawsze wg WPS i zatwierdzonej spoiny próbnej.',
                        en: 'Starting values for a test coupon. '
                            'Production parameters always per the WPS and a qualified test weld.',
                      ),
                      style: TextStyle(color: colors.onSurface, fontSize: 12, height: 1.4),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Joint checks stay ahead of the inputs.
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.tips_and_updates_outlined,
                    color: colors.primary, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr(
                      pl: 'Sprawdź przygotowanie złącza, elektrodę i przedmuch. Porównaj pomiar O₂ z limitem w WPS lub specyfikacji.',
                      en: 'Check fit-up, electrode and purge. Compare the measured O₂ with the WPS or project limit.',
                    ),
                    style: TextStyle(color: colors.onSurface, fontFamilyFallback: _symbols,
                        fontSize: 13, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // ── INPUTS ──────────────────────────────────────────────────────
          FieldPair(
            left: _field(
                  _od,
                  context.tr(pl: 'OD rury (mm)', en: 'Tube OD (mm)'),
                  hint: '25.4',
                  errorText: _odError,
                ),
            right: _field(
                  _wall,
                  context.tr(pl: 'Ścianka (mm)', en: 'Wall (mm)'),
                  hint: '1.65',
                  errorText: _wallError,
                ),
          ),
          const SizedBox(height: 10),
          _field(
            _volts,
            context.tr(pl: 'Napięcie łuku (V)', en: 'Arc voltage (V)'),
            hint: '10',
            errorText: _voltsError,
          ),
          const SizedBox(height: 10),
          FieldCaption(
            label: context.tr(
              pl: 'Stempel spawacza / WPS (opc.)',
              en: 'Welder stamp / WPS (opt.)',
            ),
            builder: (fieldLabel, _) => TextField(
              key: const ValueKey('orb-trace'),
              controller: _trace,
              textCapitalization: TextCapitalization.characters,
              // P1-13: cap stamp/WPS at 40 chars and deny newlines so the line
              // pasted into clipboard/PDF stays single-line and predictable —
              // a welder pasting a 200-char dump into the foreman chat would
              // break the parameter trace block in the messenger.
              maxLength: 40,
              inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\r\n]'))],
              decoration: InputDecoration(
                labelText: fieldLabel,
                hintText: context.tr(pl: 'QA-12 · WPS-04', en: 'QA-12 · WPS-04'),
                hintStyle: TextStyle(color: colors.onSurfaceVariant),
                counterText: '',
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
                pl: 'TIG bez drutu · rura ze stali austenitycznej do 3 mm ścianki. Puste pole napięcia oznacza 10 V.',
                en: 'Autogenous TIG · austenitic stainless tube with wall up to 3 mm. Blank voltage defaults to 10 V.'),
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
          ),
          const SizedBox(height: 16),

          if (_error != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colors.error.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.error.withValues(alpha: 0.3)),
              ),
              child: Text(_error!,
                  style: TextStyle(color: colors.error, fontSize: 13)),
            ),

          if (run != null && e != null) ...[
            Text('Ø${_number(run.od, 1)} × ${_number(run.wall, 2)} mm  ·  ${_number(run.volts)} V',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            _ResultCard(
              title: context.tr(pl: 'Prąd w sektorach', en: 'Sector currents'),
              children: [
                // Levels compensate the tube heating up during the orbit;
                // which position each sector covers depends on the start
                // point — so no position names (review G4).
                _LevelRow(level: 1, name: context.tr(pl: 'Sektor 1 (start)', en: 'Sector 1 (start)'), amps: e.levelCurrentA[0]),
                _LevelRow(level: 2, name: context.tr(pl: 'Sektor 2', en: 'Sector 2'), amps: e.levelCurrentA[1]),
                _LevelRow(level: 3, name: context.tr(pl: 'Sektor 3', en: 'Sector 3'), amps: e.levelCurrentA[2]),
                _LevelRow(level: 4, name: context.tr(pl: 'Sektor 4 (koniec)', en: 'Sector 4 (end)'), amps: e.levelCurrentA[3]),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    context.tr(
                        pl: 'Położenie sektorów zależy od punktu startu i programu głowicy.',
                        en: 'Sector positions depend on the start point and the weld head program.'),
                    style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _ResultCard(
              title: context.tr(pl: 'Geometria i czas', en: 'Geometry & time'),
              children: [
                _DataRow(
                    label: context.tr(pl: 'Obwód spoiny', en: 'Weld circumference'),
                    value: '${e.circumferenceMm.toStringAsFixed(1)} mm'),
                _DataRow(
                    label: context.tr(pl: 'Prędkość liniowa', en: 'Travel speed'),
                    value: '${_speed(e)} mm/min'),
                _DataRow(
                    label: context.tr(pl: 'Obroty głowicy', en: 'Rotation speed'),
                    value: '${e.rotationRpm.toStringAsFixed(3)} rpm'),
                _DataRow(
                    label: context.tr(pl: 'Czas spoiny (1 obrót)', en: 'Weld time (1 rev)'),
                    value: '${e.weldTimeSec.toStringAsFixed(1)} s',
                    primary: true),
                _DataRow(
                    label: context.tr(pl: 'Liczba przejść', en: 'Passes'),
                    value: '${e.passes}'),
                if (e.passes > 1)
                  _DataRow(
                    label: context.tr(pl: 'Łącznie · ${e.passes} obroty', en: 'Total · ${e.passes} revolutions'),
                    value: '${e.totalTravelSec.toStringAsFixed(1)} s',
                    primary: true),
                Text(_assumptions(context), style: TextStyle(
                    color: colors.onSurfaceVariant, fontSize: 12, fontFamilyFallback: _symbols)),
                const Divider(height: 20),
                _DataRow(
                    label: context.tr(
                        pl: 'Energia liniowa (orient.) — EN 1011-1, η 0,6',
                        en: 'Heat input (approx.) — EN 1011-1, η 0.6'),
                    value: '${e.heatInputKJmm.toStringAsFixed(2)} kJ/mm'),
                _DataRow(
                    label: context.tr(
                        pl: 'Energia łuku — ASME IX QW-409.1, bez η',
                        en: 'Arc energy — ASME IX QW-409.1, no η'),
                    value: '${e.arcEnergyKJmm.toStringAsFixed(2)} kJ/mm'),
              ],
            ),
            const SizedBox(height: 10),
            // Quick action: copy the whole parameter set in one tap so the
            // welder can paste it into a WPS form or a chat with the foreman
            // without long-pressing every row individually.
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  if (_run != run) return;
                  await copyToClipboard(context, _report(context, run),
                      label: context.tr(pl: 'Parametry', en: 'Parameters'));
                },
                icon: const Icon(Icons.copy_all_outlined, size: 18),
                label: Text(context.tr(
                    pl: 'Kopiuj wszystkie parametry',
                    en: 'Copy all parameters')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.primary,
                  side: BorderSide(color: colors.primary.withValues(alpha: 0.4)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ),
          ],
        ],
      )),
    );
  }

  String _speed(OrbitalEstimate e) =>
      double.parse(e.travelSpeedMmMin.toStringAsPrecision(12)).toString();

  String _assumptions(BuildContext context) => context.tr(
      pl: 'Czas przy stałej prędkości, bez zakładki, ramp i gazu. Energia dla prądu bazowego przed zaokrągleniem, nie średnia z całego obrotu.',
      en: 'Constant speed, excluding overlap, ramps and gas times. Energy uses the unrounded base current, not the average over the orbit.');

  String _report(BuildContext context, _Run run) {
    final e = run.estimate;
    final trace = _trace.text.trim();
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    return [
      tr('Orbital TIG · szacunek do próby · wiąże WPS',
          'Orbital TIG · test estimate · follow the WPS'),
      'OD ${_number(run.od, 1)} × t ${_number(run.wall, 2)} mm · U=${_number(run.volts)} V',
      [for (var i = 0; i < e.levelCurrentA.length; i++)
        'L${i + 1} ${e.levelCurrentA[i].toStringAsFixed(0)} A'].join(' · '),
      '${tr('Obwód', 'Circumference')} ${e.circumferenceMm.toStringAsFixed(1)} mm · '
          '${_speed(e)} mm/min · ${e.rotationRpm.toStringAsFixed(3)} rpm',
      '${tr('Jeden obrót', 'One revolution')} ${e.weldTimeSec.toStringAsFixed(1)} s · '
          '${tr('Liczba przejść', 'Passes')} ${e.passes}',
      if (e.passes > 1) '${tr('Łącznie', 'Total')} ${e.totalTravelSec.toStringAsFixed(1)} s',
      '${tr('Energia liniowa', 'Heat input')} (η=0.6) ${e.heatInputKJmm.toStringAsFixed(2)} kJ/mm',
      '${tr('Energia łuku', 'Arc energy')} ${e.arcEnergyKJmm.toStringAsFixed(2)} kJ/mm',
      _assumptions(context),
      if (trace.isNotEmpty) '${tr('Stempel/WPS', 'Stamp/WPS')} · $trace',
    ].join('\n');
  }

  Widget _field(TextEditingController c, String label,
      {String? hint, String? errorText}) {
    final colors = Theme.of(context).colorScheme;
    return FieldCaption(
      label: label,
      builder: (fieldLabel, _) => TextField(
        key: ValueKey(c == _od ? 'orb-od' : c == _wall ? 'orb-wall' : 'orb-volts'),
        controller: c,
        keyboardType: numberKeyboard(),
        // P1-30: only digits + decimal separator allowed — no minus sign, so the
        // hardware keyboard cannot inject a negative OD/wall/V in the first
        // place. Defence-in-depth: _calc still rejects negatives in case the
        // controller is mutated programmatically.
        inputFormatters: numberInputFormatters(),
        decoration: InputDecoration(
          labelText: fieldLabel,
          hintText: hint == null
              ? null
              : context.tr(pl: 'np. $hint', en: 'e.g. $hint'),
          hintStyle: TextStyle(color: colors.onSurfaceVariant),
          // P1-30: per-field error surfaced inline (parse failure / out-of-band
          // / negative) so the welder sees WHICH field is the problem without
          // hunting through a single cross-field banner.
          errorText: errorText,
          errorMaxLines: 4,
        ),
        // P1-19: debounced — coalesces a burst of digits into a single calc on
        // the trailing edge so the wall>OD/2 banner can't flash mid-typing.
        onChanged: (_) => _scheduleCalc(),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const _ResultCard({required this.title, required this.children});
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title,
              style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .1)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }
}

class _LevelRow extends StatelessWidget {
  final int level;
  final String name;
  final double amps;
  const _LevelRow({required this.level, required this.name, required this.amps});
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text('$level',
                style: TextStyle(
                    color: colors.primary, fontSize: 12, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(name,
                style: TextStyle(color: colors.onSurface, fontSize: 13)),
          ),
          CopyOnLongPress(
            value: amps.toStringAsFixed(0),
            label: 'L$level',
            child: Text('${amps.toStringAsFixed(0)} A',
                style: TextStyle(
                    color: colors.primary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

class _DataRow extends StatelessWidget {
  final String label;
  final String value;
  final bool primary;
  const _DataRow({required this.label, required this.value, this.primary = false});
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: LayoutBuilder(builder: (context, box) {
        final name = Text(label, style: TextStyle(color: colors.onSurfaceVariant,
            fontSize: 13, fontFamilyFallback: _symbols));
        final reading = CopyOnLongPress(
          value: value,
          label: label,
          child: Text(value, style: TextStyle(
              color: primary ? colors.primary : colors.onSurface,
              fontSize: primary ? 18 : 14, fontWeight: FontWeight.w800)),
        );
        if (box.maxWidth < 300 * MediaQuery.textScalerOf(context).scale(14) / 14) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, reading]);
        }
        return Row(children: [Expanded(child: name), const SizedBox(width: 10), reading]);
      }),
    );
  }
}
