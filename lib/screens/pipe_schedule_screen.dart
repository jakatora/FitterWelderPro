import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import '../widgets/fitter_size_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/pipe_schedules.dart';

import '../domain/fitter/size_query.dart';
import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/clipboard_helper.dart';

const _kCard = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kOrange = Color(0xFF09695E);
const _kMuted = kTextMut; // token motywu (kontrast ≥ 4,5:1)

/// What the table cells show.
enum ScheduleView { wall, inside, mass }

bool _knownSchedule(String value) =>
    kSchedulesCarbon.contains(value) || kSchedulesStainless.contains(value);

/// Wall thickness lookup per ASME B36.10M (CS: STD, 40, 80, 160, XS, XXS) and
/// ASME B36.19M (SS: 5S, 10S, 40S, 80S). Long-press a cell to copy.
/// The view chips switch the cells between wall, inside diameter (OD − 2t)
/// and kg/m — same table, the three readings a fitter actually asks for.
class PipeScheduleScreen extends StatefulWidget {
  const PipeScheduleScreen({super.key, this.initialDn, this.initialSchedule});
  final int? initialDn;
  final String? initialSchedule;

  @override
  State<PipeScheduleScreen> createState() => _PipeScheduleScreenState();
}

class _PipeScheduleScreenState extends State<PipeScheduleScreen> {
  String _q = '';
  String? _initialSchedule;

  ScheduleView _view = ScheduleView.wall;
  bool _stainless = false;
  bool _userChoseView = false;
  final _filter = TextEditingController();

  // Autosave view mode so a fitter checking kg/m for SS pipe doesn't have to
  // re-toggle every time they switch tabs to glance at an iso or torque calc.
  static const _kPrefShowMass = 'pipe_schedule.show_mass';
  static const _kPrefView = 'pipe_schedule.view';
  static const _kPrefStainless = 'pipe_schedule.stainless';

  @override
  void initState() {
    super.initState();
    if (widget.initialDn != null) {
      _q = 'DN${widget.initialDn}';
      _filter.text = _q;
    }
    final initial = widget.initialSchedule;
    if (initial != null && _knownSchedule(initial)) {
      _initialSchedule = initial;
      _stainless = kSchedulesStainless.contains(initial);
    }
    _loadPrefs().catchError((Object e, StackTrace s) {
      debugPrint('PipeSchedule preferences: ${e.runtimeType}');
    });
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _userChoseView) return;
    final view = prefs.getString(_kPrefView);
    final showMass = prefs.getBool(_kPrefShowMass); // pre-ID versions
    final stainless = prefs.getBool(_kPrefStainless);
    if (_initialSchedule != null ||
        (view == null && showMass == null && stainless == null)) {
      return;
    }
    setState(() {
      final byName = ScheduleView.values.where((v) => v.name == view);
      if (byName.isNotEmpty) {
        _view = byName.first;
      } else if (showMass == true) {
        _view = ScheduleView.mass;
      }
      if (stainless != null) _stainless = stainless;
    });
  }

  Future<void> _savePrefs() async {
    _userChoseView = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await Future.wait([
        prefs.setString(_kPrefView, _view.name),
        prefs.setBool(_kPrefShowMass, _view == ScheduleView.mass),
        prefs.setBool(_kPrefStainless, _stainless),
      ]);
      if (saved.every((ok) => ok)) return;
    } catch (_) {
      // The reference table still works if device preferences are unavailable.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(context.tr(
        pl: 'Nie udało się zapamiętać widoku. Tabela nadal działa.',
        en: 'Could not save your view. You can still use the table.',
      ))));
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  List<PipeRow> get _rows {
    final dn = markedDn(_q);
    if (dn != null && kPipeWalls.any((r) => r.dn == dn)) {
      return kPipeWalls.where((r) => r.dn == dn).toList();
    }
    return kPipeWalls
        .where((r) => sizeQueryMatches(_q, dn: r.dn, nps: r.nps, odMm: r.od))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _initialSchedule;
    final schedules = selected != null &&
            schedulesFor(stainless: _stainless).contains(selected)
        ? [
            selected,
            ...schedulesFor(stainless: _stainless).where((s) => s != selected)
          ]
        : schedulesFor(stainless: _stainless);
    final rows = _rows;
    final width = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final compact = width - 48 <
        (80 + kMinInteractiveDimension * schedules.length) *
            scale.clamp(1.0, double.infinity);
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Grubości ścianek / Sch', en: 'Wall thickness / Sch')),
      ),
      body: WorkspaceBody(
          maxWidth: 900,
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                  child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                  child: TextField(
                    controller: _filter,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => FocusScope.of(context).unfocus(),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _q.isEmpty
                          ? null
                          : IconButton(
                              tooltip: context.tr(
                                  pl: 'Wyczyść wyszukiwanie',
                                  en: 'Clear search'),
                              onPressed: () {
                                _filter.clear();
                                setState(() => _q = '');
                              },
                              icon: const Icon(Icons.clear),
                            ),
                      hintText: context.tr(
                          pl: 'DN50, 2", Ø60,3', en: 'DN50, 2", Ø60.3'),
                      isDense: true,
                    ),
                    onChanged: (v) => setState(() => _q = v),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      ChoiceChip(
                        label: Text(
                            context.tr(pl: 'CS — B36.10M', en: 'CS — B36.10M')),
                        selected: !_stainless,
                        onSelected: (_) {
                          setState(() => _stainless = false);
                          _savePrefs();
                        },
                      ),
                      ChoiceChip(
                        label: Text(
                            context.tr(pl: 'SS — B36.19M', en: 'SS — B36.19M')),
                        selected: _stainless,
                        onSelected: (_) {
                          setState(() => _stainless = true);
                          _savePrefs();
                        },
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final v in ScheduleView.values)
                        ChoiceChip(
                          label: Text(switch (v) {
                            ScheduleView.wall =>
                              context.tr(pl: 'Ścianka mm', en: 'Wall mm'),
                            ScheduleView.inside =>
                              context.tr(pl: 'ID mm', en: 'ID mm'),
                            ScheduleView.mass => 'kg/m',
                          }),
                          selected: _view == v,
                          onSelected: (_) {
                            setState(() => _view = v);
                            _savePrefs();
                          },
                        ),
                    ],
                  ),
                ),
                if (!compact)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _caption(context),
                        style: TextStyle(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            fontSize: 11),
                      ),
                    ),
                  ),
                if (!compact && rows.isNotEmpty) const FitterTableHint(),
                if (!compact) _Header(schedules: schedules),
              ])),
              if (rows.isEmpty)
                SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.search_off,
                                size: 48, color: _kMuted),
                            const SizedBox(height: 12),
                            Text(
                              context.tr(
                                  pl: 'Brak wyników dla "${_q.trim()}"',
                                  en: 'No results for "${_q.trim()}"'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Color(0xFF203039),
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              context.tr(
                                  pl: 'Spróbuj: DN50, 2", 100',
                                  en: 'Try: DN50, 2", 100'),
                              textAlign: TextAlign.center,
                              style:
                                  const TextStyle(color: _kMuted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ))
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
                  sliver: SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (_, i) => _Row(
                      row: rows[i],
                      compact: compact,
                      schedules: schedules,
                      view: _view,
                      stainless: _stainless,
                    ),
                  ),
                ),
            ],
          )),
    );
  }

  String _caption(BuildContext context) {
    final norm = _stainless
        ? context.tr(
            pl: 'ASME B36.19M (nierdzewna) — 40S/80S ≠ 40/80 od NPS 10–12',
            en: 'ASME B36.19M (stainless) — 40S/80S ≠ 40/80 from NPS 10–12')
        : context.tr(
            pl: 'ASME B36.10M (węglowa / stopowa)',
            en: 'ASME B36.10M (carbon / alloy)');
    return switch (_view) {
      ScheduleView.wall => norm,
      ScheduleView.inside => '$norm · ID = OD − 2t',
      ScheduleView.mass => '$norm · ${_density(context, _stainless)}',
    };
  }
}

String _density(BuildContext context, bool stainless) {
  final density = stainless ? kDensityStainless : kDensityCarbon;
  final text = context.language == AppLanguage.pl
      ? density.toString().replaceAll('.', ',')
      : density.toString();
  return 'ρ $text kg/dm³${stainless ? ' (316/316L)' : ''}';
}

String? _cellText(PipeRow row, String s, ScheduleView view, bool stainless) {
  switch (view) {
    case ScheduleView.wall:
      return row.walls[s]?.toStringAsFixed(2);
    case ScheduleView.inside:
      return insideDiameterMm(row, s)?.toStringAsFixed(2);
    case ScheduleView.mass:
      return massPerMeter(row, s, stainless: stainless)?.toStringAsFixed(1);
  }
}

/// One-line "DN50 Ø60.3 (mm CS) | STD:3.91 40:3.91 …" summary the fitter
/// pastes into a chat to convey the full pipe spec without screenshotting.
String _rowSummary(PipeRow row,
    {required List<String> schedules,
    required ScheduleView view,
    required bool stainless}) {
  final unit = switch (view) {
    ScheduleView.wall => 'mm',
    ScheduleView.inside => 'ID mm',
    ScheduleView.mass => 'kg/m',
  };
  final tag = stainless ? ' SS B36.19M' : ' CS B36.10M';
  final parts = <String>[];
  for (final s in schedules) {
    final v = _cellText(row, s, view, stainless);
    if (v == null) continue;
    parts.add('$s:$v');
  }
  return 'DN${row.dn} Ø${row.od.toStringAsFixed(1)} ($unit$tag) | '
      '${parts.join(' ')}';
}

class _Header extends StatelessWidget {
  final List<String> schedules;
  const _Header({required this.schedules});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kBorder),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 70,
            child: Text('DN / OD',
                style: TextStyle(
                    color: _kMuted, fontSize: 10, fontWeight: FontWeight.w700)),
          ),
          ...schedules.map((s) => Expanded(
                child: Text(s,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: _kOrange,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4)),
              )),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final PipeRow row;
  final bool compact;
  final List<String> schedules;
  final ScheduleView view;
  final bool stainless;
  const _Row({
    required this.row,
    required this.compact,
    required this.schedules,
    required this.view,
    required this.stainless,
  });

  @override
  Widget build(BuildContext context) {
    final colors = fitterTableColors(context);
    void openDetails() {
      FocusScope.of(context).unfocus();
      final unit = view == ScheduleView.mass ? 'kg/m' : 'mm';
      final quantity = switch (view) {
        ScheduleView.wall =>
          context.tr(pl: 'Grubość ścianki', en: 'Wall thickness'),
        ScheduleView.inside =>
          context.tr(pl: 'Średnica wewnętrzna', en: 'Inside diameter'),
        ScheduleView.mass => context.tr(pl: 'Masa rury', en: 'Pipe mass'),
      };
      showFitterSizeSheet(
        context,
        title: 'DN ${row.dn} · NPS ${row.nps}"',
        subtitle:
            '${stainless ? 'ASME B36.19M' : 'ASME B36.10M'} · OD ${row.od.toStringAsFixed(1)} mm · $quantity',
        note: view == ScheduleView.mass ? _density(context, stainless) : null,
        readings: [
          for (final s in schedules)
            (
              'Sch $s',
              switch (_cellText(row, s, view, stainless)) {
                final value? => '$value $unit',
                null => null,
              }
            )
        ],
      );
    }

    return FitterSizeRow(
      semanticLabel: context.tr(
          pl: 'Wymiary rury DN ${row.dn}', en: 'DN ${row.dn} pipe dimensions'),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      onTap: openDetails,
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                      child: CopyOnLongPress(
                    value: _rowSummary(row,
                        schedules: schedules, view: view, stainless: stainless),
                    label: 'DN${row.dn}',
                    onTap: openDetails,
                    child: Text('DN${row.dn}',
                        style: TextStyle(
                            color: colors.text,
                            fontSize: 16,
                            fontWeight: FontWeight.w800)),
                  )),
                  Icon(Icons.chevron_right, color: colors.muted),
                ]),
                Text('NPS ${row.nps}" · OD ${row.od.toStringAsFixed(1)} mm',
                    style: TextStyle(color: colors.muted)),
                if (view == ScheduleView.mass)
                  Text(_density(context, stainless),
                      style: TextStyle(color: colors.muted)),
                const SizedBox(height: 6),
                Wrap(spacing: 14, runSpacing: 6, children: [
                  for (final schedule in schedules)
                    if (_cellText(row, schedule, view, stainless)
                        case final value?)
                      CopyOnLongPress(
                          value: value,
                          label: 'DN${row.dn} Sch $schedule',
                          onTap: openDetails,
                          child: Text(
                              'Sch $schedule · $value ${view == ScheduleView.mass ? 'kg/m' : 'mm'}',
                              style: TextStyle(
                                  color: colors.blue,
                                  fontWeight: FontWeight.w600))),
                ]),
              ],
            )
          : Row(
              children: [
                SizedBox(
                  width: 70,
                  // Long-press the DN/OD cell to copy the whole row as one line.
                  child: CopyOnLongPress(
                    onTap: openDetails,
                    value: _rowSummary(row,
                        schedules: schedules, view: view, stainless: stainless),
                    label: 'DN${row.dn}',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('DN${row.dn}',
                            style: TextStyle(
                                color: colors.text,
                                fontSize: 13,
                                fontWeight: FontWeight.w800)),
                        Text('Ø ${row.od.toStringAsFixed(1)}',
                            style:
                                TextStyle(color: colors.muted, fontSize: 10)),
                      ],
                    ),
                  ),
                ),
                ...schedules.map((s) {
                  final txt = _cellText(row, s, view, stainless);
                  if (txt == null) {
                    return Expanded(
                      child: Text('—',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.muted, fontSize: 12)),
                    );
                  }
                  return Expanded(
                    child: CopyOnLongPress(
                      onTap: openDetails,
                      value: txt,
                      label: 'DN${row.dn} Sch $s',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(txt,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: colors.blue,
                                fontSize: 12,
                                fontWeight: FontWeight.w700)),
                      ),
                    ),
                  );
                }),
              ],
            ),
    );
  }
}
