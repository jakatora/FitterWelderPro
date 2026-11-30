import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';

import '../assistant/core/tool_bridge.dart';
import '../data/support_spacing.dart';
import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/clipboard_helper.dart';
import '../widgets/number_field.dart';

const _kCard   = Color(0xFF141821);
const _kBorder = Color(0xFF2A3140);
const _kOrange = Color(0xFFFF8E1E);
const _kBlue   = Color(0xFF4A9EFF);
const _kGreen  = Color(0xFF2ECC71);
const _kRed    = Color(0xFFE74C3C);
const _kSec    = Color(0xFF9BA3C7);
const _kMuted  = kTextMut; // token motywu (kontrast ≥ 4,5:1)

/// Pipe support configuration — spacing calculator + reference + support
/// types + placement rules. The "must-have" knowledge fitters carry between
/// projects so they don't re-derive it on every site.
class SupportConfigScreen extends StatelessWidget {
  const SupportConfigScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: workshopAppBar(context,
          title: Text(context.tr(
              pl: 'Konfiguracja podpór', en: 'Support configuration')),
          bottom: TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: context.tr(pl: 'Kalkulator', en: 'Calculator')),
              Tab(text: context.tr(pl: 'Tabela MSS', en: 'MSS table')),
              Tab(text: context.tr(pl: 'Typy', en: 'Types')),
              Tab(text: context.tr(pl: 'Zasady', en: 'Rules')),
            ],
          ),
        ),
        body: WorkspaceBody(child: const TabBarView(
          children: [
            _CalcTab(),
            _TableTab(),
            _TypesTab(),
            _RulesTab(),
          ],
        )),
      ),
    );
  }
}

// ─── CALCULATOR ─────────────────────────────────────────────────────────────

class _CalcTab extends StatefulWidget {
  const _CalcTab();
  @override
  State<_CalcTab> createState() => _CalcTabState();
}

class _CalcTabState extends State<_CalcTab>
    with ToolHandleHost<_CalcTab>
    implements InputToolHandle {
  int _dn = 50;
  bool _waterFilled = true;

  @override
  String get toolId => 'pipe_supports';
  @override
  Set<String> get supportedFields => const {'dn', 'service', 'run_m'};
  @override
  Map<String, Object?> get inputFields => Map.unmodifiable({
        'dn': _dn,
        'service': _waterFilled ? 'water' : 'vapor',
        'run_m': parseDecimal(_length.text),
        'own_margin': _ownMargin,
      });

  @override
  void initState() {
    super.initState();
    markReady();
  }

  /// Asystent: DN z tabeli, czynnik i (opcjonalnie) długość odcinka; bez
  /// własnego zapasu, żeby ekran pokazał liczbę z odpowiedzi.
  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    if (!mounted || fields.keys.any((k) => !supportedFields.contains(k))) {
      return fields.keys.toSet();
    }
    final dn = fields['dn'];
    final run = fields['run_m'];
    final rejected = <String>{
      if (dn is! num || supportSpanForDn(dn.toInt()) == null || dn != dn.toInt())
        'dn',
      if (fields['service'] != 'water' && fields['service'] != 'vapor')
        'service',
      if (fields.containsKey('run_m') &&
          (run is! num || !run.isFinite || run <= 0 || run > 500))
        'run_m',
    };
    if (rejected.isNotEmpty) return rejected;
    setState(() {
      _dn = (dn as num).toInt();
      _waterFilled = fields['service'] == 'water';
      // Odpowiedź asystenta podaje wartość z tabeli — ekran pokazuje tę samą.
      _ownMargin = false;
      if (run is num) _length.text = run.toString();
    });
    return {};
  }
  /// User's own, non-normative margin (off by default — the table already
  /// assumes insulated pipe per ASME B31.1 Table 121.5).
  bool _ownMargin = false;
  static const double _kOwnMarginPct = 10;
  final _length = TextEditingController();

  @override
  void dispose() {
    _length.dispose();
    super.dispose();
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  Widget build(BuildContext context) {
    final spacingMm = maxSupportSpacingMm(
      _dn,
      liquidFilled: _waterFilled,
      ownMarginPct: _ownMargin ? _kOwnMarginPct : 0,
    );
    final lengthText = _length.text;
    final lengthMm = runLengthMm(lengthText);
    // Sanity cap: longest realistic straight pipe run is ~500 m. Larger values
    // almost always mean a unit slip (mm typed as m) — surface it, don't
    // silently emit a count of thousands of supports.
    final lengthErr = lengthText.isEmpty
        ? null
        : ((lengthMm == null || lengthMm <= 0)
            ? _tr('Wpisz > 0', 'Enter > 0')
            : (lengthMm > 500000
                ? _tr('Maks. 500 m (sprawdź jednostki)',
                    'Max 500 m (check units)')
                : null));
    final supportCount = (lengthErr == null && lengthMm != null)
        ? supportsOnRun(lengthMm, spacingMm)
        : null;
    final spacingText = formatMmAsMetres(spacingMm);
    final lengthShown = lengthMm == null ? '' : formatMmAsMetres(lengthMm);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        // ── DN selector ───────────────────────────────────────────────────
        Text(_tr('ŚREDNICA NOMINALNA', 'NOMINAL DIAMETER'),
            style: const TextStyle(
                color: _kMuted,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1)),
        const SizedBox(height: 8),
        DropdownButtonFormField<int>(
          // Klucz z wartością: zmiana DN z asystenta przebudowuje pole.
          key: ValueKey('support-dn-$_dn'),
          initialValue: _dn,
          isExpanded: true,
          itemHeight: null,
          items: kSupportSpans
              .map((s) => DropdownMenuItem(
                    value: s.dn,
                    child: Text('DN${s.dn}  (NPS ${s.nps}")'),
                  ))
              .toList(),
          onChanged: (v) => setState(() => _dn = v ?? 50),
        ),
        const SizedBox(height: 14),

        // ── Service ───────────────────────────────────────────────────────
        Text(_tr('CZYNNIK', 'SERVICE'),
            style: const TextStyle(
                color: _kMuted,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _Choice(
                label: _tr('Ciecz / pełna', 'Liquid / full'),
                selected: _waterFilled,
                onTap: () => setState(() => _waterFilled = true),
                color: _kBlue,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _Choice(
                label: _tr('Gaz / para', 'Gas / vapor'),
                selected: !_waterFilled,
                onTap: () => setState(() => _waterFilled = false),
                color: _kOrange,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _ownMargin,
          onChanged: (v) => setState(() => _ownMargin = v),
          title: Text(
            _tr('Własny zapas −10 % (nie z normy)',
                'Own margin −10 % (not from the standard)'),
            style: const TextStyle(fontSize: 13),
          ),
          subtitle: Text(
            _tr(
                'Tabela B31.1 121.5 zakłada już rurę izolowaną — izolacja nie '
                    'wymaga obniżki. Zapas to Twoja decyzja, nie wymóg normy.',
                'B31.1 Table 121.5 already assumes insulated pipe — insulation '
                    'needs no reduction. The margin is your call, not a code '
                    'requirement.'),
            style: const TextStyle(fontSize: 11, color: _kMuted),
          ),
        ),
        const SizedBox(height: 14),

        // ── Optional length ───────────────────────────────────────────────
        Text(_tr('DŁUGOŚĆ LINII (opcjonalnie)', 'LINE LENGTH (optional)'),
            style: const TextStyle(
                color: _kMuted,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1)),
        const SizedBox(height: 8),
        TextField(
          controller: _length,
          keyboardType: numberKeyboard(),
          inputFormatters: numberInputFormatters(),
          decoration: InputDecoration(
            labelText: _tr('Długość prostego odcinka', 'Straight run length'),
            suffixText: 'm',
            errorText: lengthErr,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 18),

        // ── RESULT ────────────────────────────────────────────────────────
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _kCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _kOrange.withValues(alpha: 0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(_tr('Maks. rozstaw', 'Max. spacing'),
                        style: const TextStyle(color: _kSec, fontSize: 13)),
                  ),
                  _CopyValue(
                    value: spacingMm.toString(),
                    label: 'DN$_dn ${_waterFilled ? "water" : "vapor"}',
                    suffix: ' mm',
                    color: _kOrange,
                    big: true,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '$spacingText m',
                style: const TextStyle(color: _kMuted, fontSize: 12),
              ),
              if (supportCount != null) ...[
                const Divider(height: 18, color: _kBorder),
                Row(
                  children: [
                    // Expanded: na wąskim telefonie etykieta się zawija
                    // zamiast wypychać liczbę poza ekran.
                    Expanded(
                      child: Text(
                          _tr('Liczba podpór na linii', 'Supports on the run'),
                          style: const TextStyle(color: _kSec, fontSize: 13)),
                    ),
                    _CopyValue(
                      value: supportCount.toString(),
                      label: 'supports',
                      suffix: _tr(' szt.', ' pcs'),
                      color: _kGreen,
                      big: true,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _tr(
                      '⌈$lengthShown m ÷ $spacingText m⌉ + 1 (pierwsza)',
                      '⌈$lengthShown m ÷ $spacingText m⌉ + 1 (start)'),
                  style: const TextStyle(color: _kMuted, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _kBlue.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kBlue.withValues(alpha: 0.3)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info_outline, size: 16, color: _kBlue),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _tr(
                    'MSS SP-58 Tab. 4 (dawniej SP-69) / ASME B31.1 Tab. 121.5: '
                    'rura stalowa ścianka standard i grubsza, odcinek poziomy, '
                    '≤ 400 °C. Nie dotyczy obciążeń skupionych (zawory, '
                    'kołnierze) ani rur cienkościennych (5S/10S, sanitarne), '
                    'miedzi i tworzyw. Wiążący rozstaw podaje stress engineer.',
                    'MSS SP-58 Table 4 (formerly SP-69) / ASME B31.1 Table '
                    '121.5: standard-wall and heavier steel pipe, horizontal '
                    'run, ≤ 400 °C. Not for concentrated loads (valves, '
                    'flanges) or thin-wall pipe (5S/10S, sanitary), copper or '
                    'plastics. The binding spacing is set by the stress engineer.',
                  ),
                  style: const TextStyle(color: _kSec, fontSize: 12, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color color;
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.color,
  });
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.14) : _kCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? color : _kBorder,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: selected ? color : _kSec,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _CopyValue extends StatelessWidget {
  final String value;
  final String label;
  final String suffix;
  final Color color;
  final bool big;
  const _CopyValue({
    required this.value,
    required this.label,
    required this.suffix,
    required this.color,
    this.big = false,
  });
  @override
  Widget build(BuildContext context) {
    return CopyOnLongPress(
      value: value,
      label: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(value,
              style: TextStyle(
                  color: color,
                  fontSize: big ? 22 : 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.3)),
          Text(suffix,
              style: TextStyle(
                  color: color, fontSize: 13, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

// ─── TABLE ──────────────────────────────────────────────────────────────────

class _TableTab extends StatelessWidget {
  const _TableTab();
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: _kCard,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _kBorder),
          ),
          child: Row(
            children: [
              const SizedBox(width: 70,
                  child: Text('DN / NPS',
                      style: TextStyle(
                          color: _kMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w800))),
              Expanded(
                child: Text(context.tr(pl: 'GAZ / PARA', en: 'GAS / VAPOR'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: _kOrange,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5)),
              ),
              Expanded(
                child: Text(context.tr(pl: 'CIECZ', en: 'LIQUID'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: _kBlue,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5)),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
            itemCount: kSupportSpans.length,
            itemBuilder: (_, i) {
              final s = kSupportSpans[i];
              return Container(
                margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: _kCard,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _kBorder),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 70,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DN${s.dn}',
                              style: const TextStyle(
                                  color: Color(0xFFE7ECF3),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800)),
                          Text('${s.nps}"',
                              style: const TextStyle(
                                  color: _kMuted, fontSize: 11)),
                        ],
                      ),
                    ),
                    _Cell(value: s.vaporMm, color: _kOrange,
                        label: 'DN${s.dn} vapor'),
                    _Cell(value: s.waterMm, color: _kBlue,
                        label: 'DN${s.dn} water'),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  final int value;
  final Color color;
  final String label;
  const _Cell({required this.value, required this.color, required this.label});
  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: CopyOnLongPress(
        value: value.toString(),
        label: label,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              Text('$value mm',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: color,
                      fontSize: 13,
                      fontWeight: FontWeight.w800)),
              Text('${(value / 1000).toStringAsFixed(1)} m',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: _kSec, fontSize: 11, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── TYPES ──────────────────────────────────────────────────────────────────

class _TypesTab extends StatelessWidget {
  const _TypesTab();
  @override
  Widget build(BuildContext context) {
    final isPl = context.language == AppLanguage.pl;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
      children: kSupportTypes.map((t) {
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _kCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _kBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36, height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _kOrange.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(_iconFor(t.role), size: 20, color: _kOrange),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      isPl ? t.namePl : t.nameEn,
                      style: const TextStyle(
                          color: Color(0xFFE7ECF3),
                          fontSize: 15,
                          fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                isPl ? t.descPl : t.descEn,
                style: const TextStyle(color: _kSec, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.place_outlined, size: 14, color: _kBlue),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      isPl ? t.wherePl : t.whereEn,
                      style: const TextStyle(
                          color: _kMuted, fontSize: 11, height: 1.4),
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
      case SupportRole.anchor: return Icons.anchor;
      case SupportRole.guide:  return Icons.swap_horiz;
      case SupportRole.rest:   return Icons.crop_landscape;
      case SupportRole.hanger: return Icons.vertical_align_top;
      case SupportRole.spring: return Icons.expand;
      case SupportRole.uBolt:  return Icons.u_turn_left;
    }
  }
}

// ─── RULES ──────────────────────────────────────────────────────────────────

class _RulesTab extends StatelessWidget {
  const _RulesTab();
  @override
  Widget build(BuildContext context) {
    final isPl = context.language == AppLanguage.pl;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
      children: [
        Text(
          context.tr(
            pl: 'Zasady umieszczania podpór, na które patrzy odbiorca:',
            en: 'Support placement rules a QA inspector looks for:',
          ),
          style: const TextStyle(color: _kSec, fontSize: 13, height: 1.45),
        ),
        const SizedBox(height: 12),
        ...kPlacementRules.asMap().entries.map((e) {
          final i = e.key;
          final r = e.value;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _kBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 24, height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _kOrange.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('${i + 1}',
                      style: const TextStyle(
                          color: _kOrange,
                          fontSize: 12,
                          fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isPl ? r.pl : r.en,
                    style: const TextStyle(
                        color: Color(0xFFE7ECF3),
                        fontSize: 13,
                        height: 1.45),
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
            color: _kRed.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kRed.withValues(alpha: 0.35)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.warning_amber_rounded, color: _kRed, size: 18),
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
                  style: const TextStyle(color: _kSec, fontSize: 12, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
