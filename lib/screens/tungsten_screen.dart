import '../widgets/workshop_app_bar.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/tungsten.dart';

import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kArc, kTextSec, kText, kBorder;
import '../utils/clipboard_helper.dart';
import '../utils/haptic.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/workspace_body.dart';
import '../widgets/field_caption.dart';

// SharedPreferences keys (P2-14 persistence)
const _kPrefOverrides = 'prefs_tungsten_overrides';
const _kPrefInStock = 'prefs_tungsten_in_stock';

// ── P2-14: per-diameter cup / argon flow / tip-angle reference ──────────────
// Table lives in lib/data/tungsten.dart (kTungstenExtrasByDia) — the same one
// Pipes → AMP / Starting points use for the torch gas.
TungstenExtras? _extrasFor(double diaMm) => tungstenExtrasFor(diaMm);

/// In-memory override record for a single user pick decision.
/// Persisted as JSON in `prefs_tungsten_overrides` (capped list, newest first).
class TungstenOverride {
  final double suggestedDiaMm; // what sizeForCurrent() proposed
  final double usedDiaMm; // what the welder actually picked
  final String reason; // free-text (length-capped)
  final double amps; // current at decision time
  final int ts; // ms since epoch

  final String joint;
  final String stamp;

  const TungstenOverride({
    this.joint = '',
    this.stamp = '',
    required this.suggestedDiaMm,
    required this.usedDiaMm,
    required this.reason,
    required this.amps,
    required this.ts,
  });

  Map<String, dynamic> toJson() => {
        if (joint.isNotEmpty) 'joint': joint,
        if (stamp.isNotEmpty) 'stamp': stamp,
        'suggested': suggestedDiaMm,
        'used': usedDiaMm,
        'reason': reason,
        'amps': amps,
        'ts': ts,
      };

  static TungstenOverride? fromJson(Map<String, dynamic> j) {
    if (j
        case {
          'suggested': num s,
          'used': num u,
          'reason': String r,
          'amps': num a,
          'ts': int t
        }) {
      if (!a.isFinite ||
          a < 0 ||
          !s.isFinite ||
          !u.isFinite ||
          tungstenExtrasFor(u.toDouble()) == null ||
          tungstenExtrasFor(s.toDouble()) == null ||
          r.trim().isEmpty ||
          r.characters.length > 80) {
        return null;
      }
      return TungstenOverride(
          suggestedDiaMm: s.toDouble(),
          usedDiaMm: u.toDouble(),
          reason: r,
          amps: a.toDouble(),
          ts: t,
          joint: j['joint'] is String ? j['joint'] : '',
          stamp: j['stamp'] is String ? j['stamp'] : '');
    }
    return null;
  }
}

String _ampsLabel(double amps, bool pl) {
  final raw = amps.toString().replaceFirst(RegExp(r'\.0$'), '');
  return pl ? raw.replaceAll('.', ',') : raw;
}

// Local help content — global kHelp* lives in lib/data/help_entries.dart;
// added inline because tungsten was not in the original catalog.
final _kHelpTungsten = ScreenHelp(
  titlePl: 'Elektroda wolframowa (DC-)',
  titleEn: 'Tungsten electrode (DC-)',
  bodyPl:
      'Wpisz prąd TIG DC− dla stali nierdzewnej. Gdy pasują dwie średnice, tabela wskazuje większą. Porównaj z WPS i kartą elektrody.',
  bodyEn:
      'Enter the TIG DC− current for stainless steel. When two diameters match, the table highlights the larger one. Check the WPS and electrode data.',
  stepsPl: [
    HelpStep('1',
        'Dotknij pasującej średnicy, aby dodać notatkę. Przy zmianie średnicy podaj powód.'),
    HelpStep('2',
        'Ikona magazynu oznacza dostępność. Nie zmienia wskazania tabeli.'),
    HelpStep('3',
        'Ostatnie 20 zapisów pozostaje na tym urządzeniu. Rozwiń historię, aby skopiować notatkę.'),
    HelpStep('4',
        'Pasma prądu dla DC− odpowiadają tabeli B2.2 Lincoln Electric SVM178 dla elektrod torowanych. Dysza, przepływ i szlif są odrębnymi przykładami warsztatowymi.'),
  ],
  stepsEn: [
    HelpStep('1',
        'Tap a matching size to make a note. Give a reason when changing the size.'),
    HelpStep('2',
        'Mark availability with the stock icon. It does not change the table lookup.'),
    HelpStep('3',
        'The last 20 entries stay on this device. Expand history to copy a note.'),
    HelpStep('4',
        'The DC− current bands match Lincoln Electric SVM178 Table B2.2 for thoriated electrodes. Cup, flow and grind values are separate workshop examples.'),
  ],
);

/// Tungsten electrode picker — enter the welding current, get the electrode
/// diameter, plus a reference of electrode types for stainless DC TIG.
class TungstenScreen extends StatefulWidget {
  const TungstenScreen({super.key});

  @override
  State<TungstenScreen> createState() => _TungstenScreenState();
}

class _TungstenScreenState extends State<TungstenScreen> {
  final _amps = TextEditingController();
  bool _ready = false;
  bool _busy = false;
  TungstenOverride? _active;
  bool get _pl => context.language == AppLanguage.pl;
  ColorScheme get _cs => Theme.of(context).colorScheme;
  bool get _dark => _cs.brightness == Brightness.dark;
  Color get _accent => _dark ? _cs.primary : kArc;
  Color get _muted => _dark ? _cs.onSurfaceVariant : kTextSec;
  Color get _text => _dark ? _cs.onSurface : kText;
  Color get _line => _dark ? _cs.outlineVariant : kBorder;
  Color get _card => _dark ? _cs.surfaceContainerLow : Colors.white;

  /// Diameter (mm) of electrodes flagged "in stock / preferred" by this user.
  /// Hydrated from `prefs_tungsten_in_stock` on initState.
  final Set<double> _inStock = <double>{};

  /// Last 20 decisions stored on this device.
  final List<TungstenOverride> _overrides = <TungstenOverride>[];

  @override
  void initState() {
    super.initState();
    _hydrate();
  }

  @override
  void dispose() {
    _amps.dispose();
    super.dispose();
  }

  Future<void> _hydrate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final stockRaw = prefs.getStringList(_kPrefInStock) ?? const <String>[];
      final overridesRaw = prefs.getString(_kPrefOverrides);
      final loadedStock = <double>{};
      for (final s in stockRaw) {
        final v = double.tryParse(s);
        if (v != null && tungstenExtrasFor(v) != null) loadedStock.add(v);
      }
      final loadedOverrides = <TungstenOverride>[];
      if (overridesRaw != null && overridesRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(overridesRaw);
          if (decoded is List) {
            for (final e in decoded) {
              if (e is Map) {
                final ov = TungstenOverride.fromJson(e.cast<String, dynamic>());
                if (ov != null) loadedOverrides.add(ov);
                if (loadedOverrides.length == 20) break;
              }
            }
          }
        } catch (e) {
          debugPrint('tungsten: overrides decode failed: $e');
        }
      }
      if (!mounted) return;
      setState(() {
        _ready = true;
        _inStock
          ..clear()
          ..addAll(loadedStock);
        _overrides
          ..clear()
          ..addAll(loadedOverrides);
      });
    } catch (e) {
      debugPrint('tungsten: prefs hydrate failed: $e');
    }
  }

  Future<bool> _write(Future<bool> Function(SharedPreferences prefs) write,
      {VoidCallback? retry}) async {
    if (_busy || !_ready) return false;
    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        if (await write(prefs)) return true;
      } catch (_) {
        // A platform write can fail after updating the in-process cache.
      }
      await prefs.reload();
    } catch (_) {
      // Keep the last confirmed state if storage is unavailable.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) {
      _message(context.tr(pl: 'Nie zapisano zmian.', en: 'Changes not saved.'),
          retry: retry);
    }
    return false;
  }

  void _message(String text, {VoidCallback? retry}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(text),
          action: retry == null
              ? null
              : SnackBarAction(
                  label: context.tr(pl: 'Ponów', en: 'Retry'),
                  onPressed: retry)));
  }

  Future<void> _toggleInStock(TungstenSize s) async {
    final next = {..._inStock};
    final now = next.add(s.diaMm);
    if (!now) next.remove(s.diaMm);
    if (!await _write((prefs) => prefs.setStringList(
            _kPrefInStock, next.map((d) => d.toString()).toList())) ||
        !mounted) {
      return;
    }
    setState(() => _inStock
      ..clear()
      ..addAll(next));
    _message(
        'Ø ${s.diaMm} mm · ${now ? context.tr(pl: "W magazynie", en: "In stock") : context.tr(pl: "Usunięto z magazynu", en: "Removed from stock")}');
    await Haptic.tap();
  }

  String _report(TungstenOverride note) {
    final pl = _pl;
    final size = kTungstenSizes.firstWhere((s) => s.diaMm == note.usedDiaMm);
    final extras = _extrasFor(size.diaMm)!;
    final inBand = tungstenMatches(note.amps).contains(size);
    return [
      'TIG DC− · ${_ampsLabel(note.amps, pl)} A',
      if (note.joint.isNotEmpty) '${pl ? "Złącze" : "Joint"}: ${note.joint}',
      if (note.stamp.isNotEmpty) '${pl ? "Stempel" : "Stamp"}: ${note.stamp}',
      '${pl ? "Wybór" : "Selected"}: Ø ${size.diaMm} mm (${size.diaImp}) · ${size.minA}–${size.maxA} A',
      if (note.suggestedDiaMm != size.diaMm)
        '${pl ? "Z tabeli" : "From table"}: Ø ${note.suggestedDiaMm} mm',
      if (note.reason.isNotEmpty) '${pl ? "Notatka" : "Note"}: ${note.reason}',
      if (inBand)
        '${pl ? "Dysza" : "Cup"} ${extras.cup} · Ar ${extras.argonFlow} · ${pl ? "Szlif" : "Tip angle"} ${extras.tipAngle}'
      else
        context.tr(
            pl: 'Zapis historyczny poza zakresem tabeli.',
            en: 'Historical entry outside the table range.'),
      context.tr(
          pl: 'Orientacyjnie. Sprawdź WPS i kartę elektrody.',
          en: 'For reference. Check the WPS and electrode data.'),
    ].join('\n');
  }

  Future<void> _record(
      TungstenSize tapped, TungstenSize suggested, double amps) async {
    FocusScope.of(context).unfocus();
    final note = await showDialog<TungstenOverride>(
      context: context,
      builder: (_) =>
          _NoteDialog(tapped: tapped, suggested: suggested, amps: amps),
    );
    if (!mounted || note == null) return;
    await _save(note);
  }

  Future<void> _save(TungstenOverride note) async {
    if (!mounted || _busy) return;
    final next = [note, ..._overrides.take(19)];
    if (!await _write(
            (prefs) => prefs.setString(_kPrefOverrides, jsonEncode(next)),
            retry: () => _save(note)) ||
        !mounted) {
      return;
    }
    setState(() {
      _overrides
        ..clear()
        ..addAll(next);
      if (note.amps == parseDecimal(_amps.text)) _active = note;
    });
    _message(context.tr(
        pl: 'Notatka zapisana na urządzeniu.',
        en: 'Note saved on this device.'));
    await Haptic.saved();
  }

  Widget _result(TungstenOverride record, List<TungstenSize> matches) {
    final size = record.usedDiaMm;
    final other = matches.where((s) => s.diaMm != size).firstOrNull;
    final isManual = record.usedDiaMm != record.suggestedDiaMm;
    return Container(
        key: const ValueKey('tungsten-result'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: _accent.withValues(alpha: .09),
            border: Border.all(color: _accent),
            borderRadius: BorderRadius.circular(14)),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(
                      isManual
                          ? context.tr(pl: 'Twój wybór', en: 'Your choice')
                          : context.tr(
                              pl: 'Z tabeli DC−', en: 'From the DC− table'),
                      style: TextStyle(
                          color: _muted,
                          fontWeight: FontWeight.w600,
                          fontSize: 13)),
                  Text('Ø $size mm',
                      key: const ValueKey('tungsten-dia'),
                      style: TextStyle(
                          color: _accent,
                          fontWeight: FontWeight.w800,
                          fontSize: 26)),
                ])),
            IconButton(
                key: const ValueKey('tungsten-copy'),
                tooltip: context.tr(pl: 'Kopiuj wynik', en: 'Copy result'),
                onPressed: () => copyToClipboard(context, _report(record)),
                icon: Icon(Icons.copy_rounded, color: _accent)),
          ]),
          if (other != null)
            Text(
                context.tr(
                    pl: 'W zakresie jest też Ø ${other.diaMm} mm.',
                    en: 'Ø ${other.diaMm} mm also matches.'),
                style: TextStyle(color: _text, fontSize: 14)),
          if (_inStock.contains(size))
            Text(context.tr(pl: 'W magazynie', en: 'In stock'),
                style: TextStyle(color: _accent, fontWeight: FontWeight.w700)),
          if (_active != null)
            Text(_summary(record), style: TextStyle(color: _muted)),
        ]));
  }

  String _summary(TungstenOverride note) => [
        if (note.joint.isNotEmpty) note.joint,
        if (note.stamp.isNotEmpty) note.stamp,
        note.reason,
      ].where((v) => v.isNotEmpty).join(' · ');

  Widget _row(TungstenSize s, TungstenSize? suggested, TungstenSize? pick,
      double? amps) {
    final extras = _extrasFor(s.diaMm)!;
    final hit = pick == s;
    final stocked = _inStock.contains(s.diaMm);
    final enabled = _ready && !_busy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: hit
            ? Color.alphaBlend(_accent.withValues(alpha: .09), _card)
            : _card,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side:
                BorderSide(color: hit ? _accent : _line, width: hit ? 1.5 : 1)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('tungsten-row-${s.diaMm}'),
          onTap: enabled && suggested != null
              ? () => _record(s, suggested, amps!)
              : null,
          onLongPress: enabled ? () => _toggleInStock(s) : null,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 5, 8, 11),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Wrap(
                              spacing: 8,
                              runSpacing: 3,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                            if (hit)
                              Icon(Icons.check_circle,
                                  color: _accent, size: 18),
                            Text('Ø ${s.diaMm} mm',
                                style: TextStyle(
                                    color: hit ? _accent : _text,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800)),
                            Text('${s.minA}–${s.maxA} A',
                                style: TextStyle(
                                    fontSize: 14,
                                    color: _text,
                                    fontWeight: FontWeight.w600)),
                            Text(s.diaImp,
                                style: TextStyle(color: _muted, fontSize: 13)),
                          ])),
                      IconButton(
                          key: ValueKey('stock-${s.diaMm}'),
                          tooltip: stocked
                              ? context.tr(
                                  pl: 'Usuń z magazynu',
                                  en: 'Remove from stock')
                              : context.tr(
                                  pl: 'Oznacz w magazynie',
                                  en: 'Mark in stock'),
                          isSelected: stocked,
                          onPressed: enabled ? () => _toggleInStock(s) : null,
                          color: stocked ? _accent : _muted,
                          selectedIcon: const Icon(Icons.inventory_2),
                          icon: const Icon(Icons.inventory_2_outlined)),
                    ]),
                    Text(
                        '${_pl ? "Dysza" : "Cup"} ${extras.cup} · Ar ${extras.argonFlow}',
                        style: TextStyle(fontSize: 13, color: _muted)),
                    Text(
                        '${_pl ? "Kąt szlifu" : "Tip angle"} ${extras.tipAngle}${stocked ? (_pl ? " · W magazynie" : " · In stock") : ""}',
                        style: TextStyle(
                            fontSize: 13,
                            color: stocked ? _accent : _muted,
                            fontWeight: stocked ? FontWeight.w700 : null)),
                  ])),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPl = _pl;
    final a = parseDecimal(_amps.text);
    final invalid =
        _amps.text.trim().isNotEmpty && (a == null || !a.isFinite || a <= 0);
    final matches = tungstenMatches(a ?? double.nan);
    final suggested = matches.lastOrNull;
    final record = suggested == null
        ? null
        : _active ??
            TungstenOverride(
                suggestedDiaMm: suggested.diaMm,
                usedDiaMm: suggested.diaMm,
                reason: '',
                amps: a!,
                ts: 0);
    final pick = matches.where((s) => s.diaMm == record?.usedDiaMm).firstOrNull;
    final bounds = '${kTungstenSizes.first.minA}–${kTungstenSizes.last.maxA} A';
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(context.tr(
                pl: 'Elektroda wolframowa', en: 'Tungsten electrode')),
            actions: [
              IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                  onPressed: () => setState(() {
                        _amps.clear();
                        _active = null;
                      })),
              HelpButton(help: _kHelpTungsten),
            ]),
        body: WorkspaceBody(
            child: ListView(
                padding: EdgeInsets.fromLTRB(
                    16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
                children: [
              FieldCaption(
                  label: context.tr(
                      pl: 'Prąd spawania (A, DC-)',
                      en: 'Welding current (A, DC-)'),
                  builder: (fieldLabel, _) => TextField(
                        key: const ValueKey('tungsten-amps'),
                        controller: _amps,
                        keyboardType: numberKeyboard(),
                        inputFormatters: numberInputFormatters(),
                        decoration: InputDecoration(
                            labelText: fieldLabel,
                            hintText: bounds,
                            errorMaxLines: 3,
                            errorText: invalid
                                ? context.tr(
                                    pl: 'Wpisz dodatni prąd w amperach.',
                                    en: 'Enter a positive current in amperes.')
                                : null),
                        onChanged: (_) => setState(() => _active = null),
                      )),
              const SizedBox(height: 10),
              if (record != null)
                _result(record, matches)
              else if (a != null && !invalid)
                Text(
                    context.tr(
                        pl:
                            '${_ampsLabel(a, true)} A poza zakresem $bounds. Sprawdź prąd i biegunowość.',
                        en:
                            '${_ampsLabel(a, false)} A outside $bounds. Check the current and polarity.'),
                    key: const ValueKey('tungsten-range'),
                    style: TextStyle(
                        color: _cs.error, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                  context.tr(
                      pl: 'Stal nierdzewna · TIG DC−. Dane orientacyjne. Obowiązują WPS i karta elektrody.',
                      en: 'Stainless steel · TIG DC−. For reference only, the WPS and the electrode maker’s data are binding.'),
                  style: TextStyle(fontSize: 13, color: _muted)),
              if (!_ready)
                TextButton(
                    onPressed: _hydrate,
                    child: Text(context.tr(
                        pl: 'Wczytaj historię i magazyn',
                        en: 'Load history and stock'))),
              if (_overrides.isNotEmpty)
                ExpansionTile(
                    key: const ValueKey('tungsten-history'),
                    tilePadding: EdgeInsets.zero,
                    title: Text(context.tr(
                        pl: 'Notatki (${_overrides.length})',
                        en: 'Notes (${_overrides.length})')),
                    children: [
                      for (final entry in _overrides)
                        ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                                'Ø ${entry.usedDiaMm} mm · ${_ampsLabel(entry.amps, isPl)} A'),
                            subtitle: Text(_summary(entry)),
                            trailing: IconButton(
                                tooltip: context.tr(
                                    pl: 'Kopiuj notatkę', en: 'Copy note'),
                                onPressed: () =>
                                    copyToClipboard(context, _report(entry)),
                                icon: const Icon(Icons.copy_rounded))),
                    ]),
              const SizedBox(height: 14),
              Text(
                  context.tr(
                      pl: 'Średnice i dostępność', en: 'Sizes and stock'),
                  style: TextStyle(
                      color: _text, fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(
                  suggested == null
                      ? context.tr(
                          pl:
                              'Wpisz prąd z tabeli, aby dodać notatkę. Ikoną pudełka oznaczysz zapas.',
                          en:
                              'Enter a current in range to add a note. Tap the box to mark stock.')
                      : context.tr(
                          pl: 'Dotknij pasującej średnicy, aby dodać notatkę. Ikoną pudełka oznaczysz zapas.',
                          en: 'Tap a matching size to add a note. Tap the box to mark stock.'),
                  style: TextStyle(color: _muted, fontSize: 13)),
              const SizedBox(height: 10),
              for (final s in kTungstenSizes) _row(s, suggested, pick, a),
              const SizedBox(height: 10),
              Text(
                  context.tr(
                      pl: 'Typ i kolor elektrody',
                      en: 'Electrode type and colour'),
                  style: TextStyle(
                      color: _text, fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              for (final t in kTungstenTypes)
                Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: _card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: _line)),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Container(
                                    width: 16,
                                    height: 16,
                                    decoration: BoxDecoration(
                                        color: t.colorDot,
                                        shape: BoxShape.circle,
                                        border: Border.all(color: _muted))),
                                Text(
                                    t.isoCode == t.code
                                        ? t.code
                                        : '${t.code} (${t.isoCode})',
                                    style: TextStyle(
                                        color: _text,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800)),
                                Text(tungstenTipColor(t, english: !isPl),
                                    style: TextStyle(color: _muted)),
                              ]),
                          const SizedBox(height: 4),
                          Text(
                              [
                                isPl ? t.namePl : t.nameEn,
                                if (t.bestForSs)
                                  isPl ? 'Nierdzewna DC−' : 'Stainless DC−'
                              ].join(' · '),
                              style: TextStyle(
                                  color: _accent, fontWeight: FontWeight.w600)),
                          Text(isPl ? t.notePl : t.noteEn,
                              style: TextStyle(
                                  color: _muted, fontSize: 13, height: 1.4)),
                        ])),
            ])));
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog(
      {required this.tapped, required this.suggested, required this.amps});
  final TungstenSize tapped, suggested;
  final double amps;
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final _reason = TextEditingController();
  final _joint = TextEditingController();
  final _stamp = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    _joint.dispose();
    _stamp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.tapped;
    final suggested = widget.suggested;
    final different = s != suggested;
    final fits = tungstenMatches(widget.amps).contains(s);
    final pl = context.language == AppLanguage.pl;
    final current = _ampsLabel(widget.amps, pl);
    final ready = _reason.text.trim().isNotEmpty;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      scrollable: true,
      title: Text('Ø ${s.diaMm} mm · $current A',
          style: Theme.of(context)
              .textTheme
              .titleMedium
              ?.copyWith(fontWeight: FontWeight.w700)),
      content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (different)
              Text(context.tr(
                  pl: 'Z tabeli: Ø ${suggested.diaMm} mm — wybierasz Ø ${s.diaMm} mm.',
                  en: 'From table: Ø ${suggested.diaMm} mm — you are picking Ø ${s.diaMm} mm.')),
            if (!fits) ...[
              const SizedBox(height: 10),
              Text(
                  context.tr(
                      pl:
                          'Prąd poza pasmem tej średnicy (${s.minA}–${s.maxA} A). Wróć i sprawdź WPS.',
                      en:
                          'Current outside this size range (${s.minA}–${s.maxA} A). Go back and check the WPS.'),
                  key: const ValueKey('tungsten-mismatch'),
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w700)),
            ] else ...[
              const SizedBox(height: 12),
              TextField(
                  key: const ValueKey('tungsten-reason'),
                  controller: _reason,
                  maxLength: 80,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                      labelText: different
                          ? context.tr(pl: 'Powód', en: 'Reason')
                          : context.tr(pl: 'Notatka', en: 'Note'),
                      counterText: ''),
                  onChanged: (_) => setState(() {})),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final label in [
                  context.tr(pl: 'Zgodnie z WPS', en: 'Per WPS'),
                  context.tr(pl: 'Cienka ścianka', en: 'Thin wall'),
                  context.tr(pl: 'Orbital TIG', en: 'Orbital TIG')
                ])
                  OutlinedButton(
                      onPressed: () => setState(() => _reason.text = label),
                      child: Text(label, textAlign: TextAlign.center)),
              ]),
              const SizedBox(height: 10),
              FieldCaption(
                  label: context.tr(
                      pl: 'Nr złącza (opcj.)', en: 'Joint ID (optional)'),
                  builder: (label, _) => TextField(
                      key: const ValueKey('tungsten-joint'),
                      controller: _joint,
                      maxLength: 40,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                          labelText: label,
                          counterText: '',
                          hintText: 'W-001'))),
              const SizedBox(height: 12),
              FieldCaption(
                  label:
                      context.tr(pl: 'Stempel (opcj.)', en: 'Stamp (optional)'),
                  builder: (label, _) => TextField(
                      key: const ValueKey('tungsten-stamp'),
                      controller: _stamp,
                      maxLength: 24,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                          labelText: label,
                          counterText: '',
                          hintText: 'JK-12'))),
              const SizedBox(height: 10),
              Text(
                  context.tr(
                      pl: 'Ostatnie 20 notatek jest dostępnych na tym urządzeniu.',
                      en: 'The last 20 notes are available on this device.'),
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(fits
                ? context.tr(pl: 'Anuluj', en: 'Cancel')
                : context.tr(pl: 'Wróć', en: 'Back'))),
        if (fits)
          FilledButton(
              onPressed: !ready
                  ? null
                  : () => Navigator.of(context).pop(TungstenOverride(
                        suggestedDiaMm: suggested.diaMm,
                        usedDiaMm: s.diaMm,
                        reason: _reason.text.trim(),
                        joint: _joint.text.trim(),
                        stamp: _stamp.text.trim(),
                        amps: widget.amps,
                        ts: DateTime.now().millisecondsSinceEpoch,
                      )),
              child: Text(context.tr(pl: 'Zapisz', en: 'Save'))),
      ],
    );
  }
}
