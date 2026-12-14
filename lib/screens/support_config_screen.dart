import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/support_spacing.dart';
import '../i18n/app_language.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/number_field.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class SupportConfigScreen extends StatefulWidget {
  const SupportConfigScreen({super.key});
  @override
  State<SupportConfigScreen> createState() => _SupportConfigScreenState();
}

class _SupportConfigScreenState extends State<SupportConfigScreen> {
  int _dn = 50;
  bool _waterFilled = true;
  bool _ownMargin = false;
  final _length = TextEditingController();
  final _scroll = ScrollController();
  final _tableScroll = ScrollController();

  @override
  void dispose() {
    _length.dispose();
    _scroll.dispose();
    _tableScroll.dispose();
    super.dispose();
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  String get _service =>
      _waterFilled ? _tr('Woda', 'Water') : _tr('Gaz / para', 'Gas / vapor');
  String _metres(int mm) =>
      _tr(formatMmAsMetres(mm).replaceAll('.', ','), formatMmAsMetres(mm));

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(_tr('Konfiguracja podpór', 'Support configuration')),
          bottom: TabBar(
            onTap: (_) => FocusScope.of(context).unfocus(),
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: _tr('Kalkulator', 'Calculator')),
              Tab(text: _tr('Tabela MSS', 'MSS table')),
              Tab(text: _tr('Typy', 'Types')),
              Tab(text: _tr('Zasady', 'Rules')),
            ],
          ),
        ),
        body: WorkspaceBody(
            child: TabBarView(
          children: [
            _calculator(),
            Builder(builder: _table),
            const _TypesTab(),
            const _RulesTab(),
          ],
        )),
      ),
    );
  }

  String get _scope => _tr(
        'Tylko prosty, poziomy odcinek stalowy o standardowej lub grubszej ściance, bez obciążeń skupionych między podporami. Przy zaworach, kołnierzach, zmianie kierunku lub odrębnych obliczeniach stosuj projekt.',
        'Straight horizontal runs of standard or heavier steel pipe without concentrated loads between supports. Follow the design for valves, flanges, changes of direction or calculated spans.',
      );

  Widget _calculator() {
    final colors = Theme.of(context).colorScheme;
    final spacing = maxSupportSpacingMm(_dn,
        liquidFilled: _waterFilled, ownMarginPct: _ownMargin ? 10 : 0);
    final input = parseSupportLength(_length.text);
    final error = switch (input.error) {
      SupportLengthError.invalid => _tr('Wpisz dodatnią długość w m lub mm.',
          'Enter a positive length in m or mm.'),
      SupportLengthError.tooLong =>
        _tr('Maks. 500 m. Sprawdź jednostkę.', 'Max 500 m. Check the unit.'),
      SupportLengthError.fraction => _tr('Podaj pełne milimetry, np. 3,001 m.',
          'Use whole millimetres, e.g. 3.001 m.'),
      null => null,
    };
    final layout =
        input.mm == null ? null : SupportLayout.calculate(input.mm!, spacing);
    return SingleChildScrollView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
          16, 18, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DropdownButtonFormField<int>(
          key: ValueKey('support-dn-$_dn'),
          initialValue: _dn,
          isExpanded: true,
          itemHeight: null,
          decoration: InputDecoration(
              labelText: _tr('Średnica nominalna', 'Nominal diameter')),
          items: [
            for (final s in kSupportSpans)
              DropdownMenuItem(
                  value: s.dn, child: Text('DN${s.dn}  (NPS ${s.nps}")')),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _dn = v);
          },
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _choice(true, _tr('Woda', 'Water'))),
          const SizedBox(width: 8),
          Expanded(child: _choice(false, _tr('Gaz / para', 'Gas / vapor'))),
        ]),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          value: _ownMargin,
          onChanged: (v) => setState(() => _ownMargin = v),
          title: Text(_tr('Własny zapas −10%', 'Own margin −10%'),
              style:
                  const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          subtitle: Text(
              _tr('Opcjonalne zmniejszenie rozstawu',
                  'Optional spacing reduction'),
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
        ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('support-length'),
          controller: _length,
          keyboardType: numberKeyboard(),
          // Zachowaj błędny wklejony wymiar w polu, aby stary wynik zniknął.
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[^\r\n]+'))
          ],
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: _length.text.trim().toLowerCase().endsWith('mm')
                ? _tr('Długość (mm)', 'Length (mm)')
                : _tr('Długość (m)', 'Length (m)'),
            hintText: _tr('np. 12,5 lub 12500 mm', 'e.g. 12.5 or 12500 mm'),
            errorText: error,
            errorMaxLines: 3,
            suffixIcon: _length.text.isEmpty
                ? null
                : IconButton(
                    key: const ValueKey('support-clear'),
                    tooltip: _tr('Wyczyść długość', 'Clear length'),
                    onPressed: () => setState(_length.clear),
                    icon: const Icon(Icons.close),
                  ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        if (error == null)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('DN$_dn  ·  $_service${_ownMargin ? '  ·  −10%' : ''}',
                        style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w700)),
                    _metric(
                        _tr('Limit rozstawu', 'Spacing limit'), spacing, 'mm'),
                    if (layout == null)
                      Text(
                          _tr('Wpisz długość, aby zobaczyć liczbę i położenie podpór.',
                              'Enter the length to see the support count and positions.'),
                          style: TextStyle(
                              color: colors.onSurfaceVariant, fontSize: 13))
                    else ...[
                      const Divider(height: 8),
                      _metric(_tr('Podpory łącznie', 'Total supports'),
                          layout.positions.length, _tr('szt.', 'pcs')),
                      Text(
                          _tr('Na końcach 2  ·  Pośrednie ${layout.intermediate}',
                              'End supports 2  ·  Intermediate ${layout.intermediate}'),
                          style: TextStyle(
                              color: colors.onSurfaceVariant, fontSize: 13)),
                      const SizedBox(height: 12),
                      _preview(layout),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        key: const ValueKey('support-open'),
                        onPressed: () => _openPlan(layout, spacing),
                        icon: const Icon(Icons.straighten),
                        label: Text(_tr('Pokaż odległości', 'View positions')),
                      ),
                      TextButton.icon(
                        key: const ValueKey('support-copy'),
                        onPressed: () =>
                            copyToClipboard(context, _report(layout, spacing)),
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: Text(_tr('Kopiuj zestawienie', 'Copy summary')),
                      ),
                    ],
                  ],
                )),
          ),
        const SizedBox(height: 12),
        Text(_tr('Rozstaw orientacyjny', 'Indicative spacing'),
            style: TextStyle(
                color: colors.onSurface, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(_scope,
            style: TextStyle(
                color: colors.onSurfaceVariant, fontSize: 13, height: 1.4)),
        const SizedBox(height: 8),
        Text(
            _tr('MSS SP-58 (2018), tab. 4. Dla wspólnych średnic zobacz też ASME B31.1 (2022), tab. 121.5-1, do 400 °C. Potwierdź masę medium, izolację i dopuszczalne ugięcie w projekcie.',
                'MSS SP-58 (2018), Table 4. For shared sizes see also ASME B31.1 (2022), Table 121.5-1, up to 400 °C. Confirm fluid weight, insulation and permitted sag in the design.'),
            style: TextStyle(
                color: colors.onSurfaceVariant, fontSize: 12, height: 1.4)),
      ]),
    );
  }

  Widget _choice(bool water, String label) {
    final colors = Theme.of(context).colorScheme;
    final selected = water == _waterFilled;
    return Semantics(
        selected: selected,
        child: OutlinedButton.icon(
          key: ValueKey(water ? 'support-water' : 'support-gas'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            foregroundColor: selected ? colors.onPrimary : colors.onSurface,
            backgroundColor: selected ? colors.primary : colors.surface,
            side: BorderSide(
                color: selected ? colors.primary : colors.outlineVariant),
          ),
          onPressed: () => setState(() => _waterFilled = water),
          icon: Icon(
              selected
                  ? Icons.check
                  : water
                      ? Icons.water_drop_outlined
                      : Icons.air,
              size: 18),
          label: Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14)),
        ));
  }

  Widget _metric(String label, int n, String unit) {
    final colors = Theme.of(context).colorScheme;
    return Row(children: [
      Expanded(
          flex: 10,
          child: Text(label,
              style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant))),
      const SizedBox(width: 6),
      Flexible(
          flex: n >= 10000 ? 13 : 10,
          child: Align(
            alignment: Alignment.centerRight,
            child: CopyOnLongPress(
                value: '$n',
                label: label,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('$n',
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 22,
                            color: colors.primary)),
                    Text(' $unit',
                        style: TextStyle(color: colors.primary, fontSize: 13))
                  ],
                )),
          )),
    ]);
  }

  String _range(SupportLayout layout) => layout.shortestMm == layout.longestMm
      ? '${layout.longestMm} mm'
      : '${layout.shortestMm}–${layout.longestMm} mm';

  Widget _preview(SupportLayout layout) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
          color: colors.primaryContainer,
          borderRadius: BorderRadius.circular(10)),
      child: Padding(
          padding: const EdgeInsets.all(12),
          child: DefaultTextStyle.merge(
            style: TextStyle(
                color: colors.onPrimaryContainer,
                fontSize: 13,
                fontWeight: FontWeight.w600),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 8, children: [
                Text(_tr(
                    'Przęsła (${layout.spans})', 'Spans (${layout.spans})')),
                Text(_range(layout)),
              ]),
              if (layout.spans <= 12) ...[
                const SizedBox(height: 8),
                ExcludeSemantics(
                    child: Stack(alignment: Alignment.topCenter, children: [
                  Padding(
                      padding: const EdgeInsets.fromLTRB(7, 3, 7, 0),
                      child: Container(
                          height: 4, color: colors.onPrimaryContainer)),
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final _ in layout.positions)
                          Flexible(
                              child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Icon(Icons.change_history,
                                      size: 15,
                                      color: colors.onPrimaryContainer))),
                      ]),
                ])),
              ],
              const SizedBox(height: 4),
              Row(children: [
                const Text('0 m'),
                Expanded(
                    child: Text('${_metres(layout.positions.last)} m',
                        textAlign: TextAlign.end)),
              ]),
            ]),
          )),
    );
  }

  String _report(SupportLayout layout, int limit) {
    final positions = layout.positions;
    return [
      _tr('Wstępny rozkład podpór', 'Preliminary support layout'),
      'DN$_dn · $_service · ${positions.last} mm',
      _tr('Limit rozstawu $limit mm', 'Spacing limit $limit mm') +
          (_ownMargin ? _tr(' (własny zapas −10%)', ' (own margin −10%)') : ''),
      _tr('Podpory łącznie ${positions.length}, w tym 2 skrajne',
          'Total supports ${positions.length} including 2 end supports'),
      _tr('Przęsła (${layout.spans}) · ${_range(layout)}',
          'Spans (${layout.spans}) · ${_range(layout)}'),
      _tr('Nr | od początku [mm] | od poprzedniej [mm]',
          'No. | from start [mm] | from previous [mm]'),
      for (var i = 0; i < positions.length; i++)
        '${i + 1} | ${positions[i]} | ${i == 0 ? "—" : positions[i] - positions[i - 1]}',
      'MSS SP-58 (2018), ${_tr("tab. 4", "Table 4")}',
      _scope,
      _tr('Przed montażem sprawdź rysunek podpór.',
          'Check the support drawing before installation.'),
    ].join('\n');
  }

  void _openPlan(SupportLayout layout, int limit) {
    FocusScope.of(context).unfocus();
    final positions = layout.positions;
    final report = _report(layout, limit);
    final colors = Theme.of(context).colorScheme;
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (page) => Scaffold(
              appBar: workshopAppBar(page,
                  title: Text(_tr('Odległości podpór', 'Support positions')),
                  actions: [
                    IconButton(
                      key: const ValueKey('support-plan-copy'),
                      tooltip: _tr('Kopiuj zestawienie', 'Copy summary'),
                      onPressed: () => copyToClipboard(page, report),
                      icon: const Icon(Icons.copy_rounded),
                    ),
                  ]),
              body: WorkspaceBody(
                  child: Column(children: [
                if (MediaQuery.sizeOf(page).height >= 380)
                  Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                      child: Text(
                          'DN$_dn  ·  $_service  ·  ${_metres(positions.last)} m${_ownMargin ? '  ·  −10%' : ''}',
                          style: TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.w700))),
                Container(
                  color: colors.surfaceContainerHighest,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(children: [
                    const SizedBox(width: 44, child: Text('#')),
                    Expanded(
                        child: Text(_tr('Od początku', 'From start'),
                            textAlign: TextAlign.end)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(_tr('Przęsło', 'Span'),
                            textAlign: TextAlign.end)),
                  ]),
                ),
                Expanded(
                    child: ListView.builder(
                  key: const ValueKey('support-plan-list'),
                  padding: EdgeInsets.only(
                      bottom: 24 + MediaQuery.viewPaddingOf(page).bottom),
                  itemCount: positions.length + 1,
                  itemBuilder: (_, i) {
                    if (i == positions.length) {
                      return Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(_scope));
                    }
                    final pos = positions[i];
                    final edge = i == 0 || i == positions.length - 1;
                    return Container(
                      color: edge ? colors.primaryContainer : colors.surface,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      child: DefaultTextStyle.merge(
                          style: TextStyle(
                              fontSize: 14,
                              color: edge
                                  ? colors.onPrimaryContainer
                                  : colors.onSurface),
                          child: Row(children: [
                            SizedBox(width: 44, child: Text('${i + 1}')),
                            Expanded(
                                child: Align(
                                    alignment: Alignment.centerRight,
                                    child: CopyOnLongPress(
                                        value: '$pos',
                                        child: Text('$pos mm',
                                            key:
                                                ValueKey('support-position-$i'),
                                            textAlign: TextAlign.end,
                                            style: const TextStyle(
                                                fontWeight:
                                                    FontWeight.w800))))),
                            const SizedBox(width: 10),
                            Expanded(
                                child: Text(
                                    i == 0
                                        ? '—'
                                        : '${pos - positions[i - 1]} mm',
                                    textAlign: TextAlign.end)),
                          ])),
                    );
                  },
                )),
                SafeArea(
                    top: false,
                    child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                            _tr('Układ orientacyjny. Sprawdź rysunek podpór.',
                                'Indicative layout. Check the support drawing.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariant)))),
              ])),
            )));
  }

  Widget _table(BuildContext tab) {
    final colors = Theme.of(context).colorScheme;
    return Column(children: [
      if (MediaQuery.sizeOf(tab).height >= 420)
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
                _tr('Wybierz rozstaw, aby ustawić DN i medium w kalkulatorze. Wartości bez zapasu.',
                    'Select a spacing to set size and service in the calculator. Values exclude margin.'),
                style:
                    TextStyle(fontSize: 13, color: colors.onSurfaceVariant))),
      Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            const Expanded(
                child: Text('DN / NPS', textAlign: TextAlign.center)),
            Expanded(
                child: Text(_tr('Woda', 'Water'), textAlign: TextAlign.center)),
            Expanded(
                child: Text(_tr('Gaz / para', 'Gas / vapor'),
                    textAlign: TextAlign.center)),
          ])),
      Expanded(
          child: ListView.builder(
        controller: _tableScroll,
        padding: EdgeInsets.fromLTRB(
            12, 0, 12, 24 + MediaQuery.viewPaddingOf(tab).bottom),
        itemCount: kSupportSpans.length,
        itemBuilder: (_, index) {
          final s = kSupportSpans[index];
          return Card(
            margin: const EdgeInsets.only(bottom: 6),
            clipBehavior: Clip.antiAlias,
            child: Row(children: [
              Expanded(
                  child: Column(children: [
                Text('DN${s.dn}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text('${s.nps}"',
                    style: TextStyle(
                        color: colors.onSurfaceVariant, fontSize: 13)),
              ])),
              for (final water in [true, false]) _cell(tab, s, water),
            ]),
          );
        },
      )),
    ]);
  }

  Widget _cell(BuildContext tab, SupportSpan s, bool water) {
    final colors = Theme.of(context).colorScheme;
    final value = water ? s.waterMm : s.vaporMm;
    final active = _dn == s.dn && _waterFilled == water;
    final service =
        water ? _tr("Woda", "Water") : _tr("Gaz / para", "Gas / vapor");
    return Expanded(
        child: Semantics(
      button: true,
      selected: active,
      label: 'DN${s.dn} · $service',
      child: Material(
        color: active ? colors.primaryContainer : Colors.transparent,
        child: CopyOnLongPress(
          key: ValueKey('support-table-${s.dn}-${water ? "water" : "gas"}'),
          value: '$value',
          label: 'DN${s.dn} $service',
          onTap: () {
            FocusScope.of(tab).unfocus();
            setState(() {
              _dn = s.dn;
              _waterFilled = water;
            });
            if (_scroll.hasClients) _scroll.jumpTo(0);
            DefaultTabController.of(tab).animateTo(0);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 3),
            child: Column(children: [
              Text('$value mm',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: value >= 10000 &&
                              MediaQuery.sizeOf(context).width < 360
                          ? 12
                          : 13,
                      fontWeight: FontWeight.w700,
                      color:
                          active ? colors.onPrimaryContainer : colors.primary)),
              Text('${_metres(value)} m',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12,
                      color: active
                          ? colors.onPrimaryContainer
                          : colors.onSurfaceVariant)),
            ]),
          ),
        ),
      ),
    ));
  }
}

// ─── TYPES ──────────────────────────────────────────────────────────────────

class _TypesTab extends StatelessWidget {
  const _TypesTab();
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isPl = context.language == AppLanguage.pl;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
      children: kSupportTypes.map((t) {
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child:
                        Icon(_iconFor(t.role), size: 20, color: colors.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      isPl ? t.namePl : t.nameEn,
                      style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                isPl ? t.descPl : t.descEn,
                style: TextStyle(
                    color: colors.onSurfaceVariant, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.place_outlined, size: 14, color: colors.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      isPl ? t.wherePl : t.whereEn,
                      style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                          height: 1.4),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  IconData _iconFor(SupportRole r) {
    switch (r) {
      case SupportRole.anchor:
        return Icons.anchor;
      case SupportRole.guide:
        return Icons.swap_horiz;
      case SupportRole.rest:
        return Icons.crop_landscape;
      case SupportRole.hanger:
        return Icons.vertical_align_top;
      case SupportRole.spring:
        return Icons.expand;
      case SupportRole.uBolt:
        return Icons.u_turn_left;
    }
  }
}

// ─── RULES ──────────────────────────────────────────────────────────────────

class _RulesTab extends StatelessWidget {
  const _RulesTab();
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isPl = context.language == AppLanguage.pl;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
      children: [
        Text(
          context.tr(
            pl: 'Co sprawdzić przed montażem i odbiorem',
            en: 'Checks before installation and inspection',
          ),
          style: TextStyle(
              color: colors.onSurfaceVariant, fontSize: 13, height: 1.45),
        ),
        const SizedBox(height: 12),
        ...kPlacementRules.asMap().entries.map((e) {
          final i = e.key;
          final r = e.value;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('${i + 1}',
                      style: TextStyle(
                          color: colors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isPl ? r.pl : r.en,
                    style: TextStyle(
                        color: colors.onSurface, fontSize: 13, height: 1.45),
                  ),
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.error.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.error.withValues(alpha: 0.35)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: colors.error, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr(
                    pl: 'Te zasady to dobre praktyki — wiążący rozkład podpór '
                        'jest na rysunku konstrukcyjnym podpór (support drawing) '
                        'i w raporcie ze stress analizy.',
                    en: 'These are best-practice rules — the binding support '
                        'layout is on the support drawing and in the stress-analysis '
                        'report.',
                  ),
                  style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                      height: 1.4),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
