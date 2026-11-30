/// Create or edit one test coupon of the coupon log: date, welder, machine,
/// size, weld program and its parameters, the O₂ reading of the purge, the
/// heat tint level on the AWS D18.2 scale, the result and who accepted it.
///
/// v25: a new coupon starts "to be assessed" (no default OK); saving an OK
/// above the project heat-tint limit or without "accepted by" asks first;
/// changing a coupon that welds are linked to says which welds get the new
/// reference (the DAO rewrites it with a history row on each weld).
library;

import 'package:flutter/material.dart';
import 'journal_session_view.dart';

import '../../data/heat_tint.dart';
import '../../database/coupon_dao.dart';
import '../../domain/weld_journal/coupon_entry.dart';
import '../../domain/weld_journal/weld_dates.dart';
import '../../i18n/app_language.dart';
import '../../services/welder_identity.dart';
import '../../theme/app_theme.dart';
import 'wj_ui.dart';
import '../number_field.dart';
import '../local_record_scope.dart';

/// Opens the editor; returns the saved coupon or null.
Future<CouponEntry?> showCouponEditor(
  BuildContext context, {
  required CouponEntry initial,
  required bool isNew,
  CouponDao? dao,
}) =>
    showJournalModalBottomSheet<CouponEntry>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => LocalRecordScope(
          restartOnAccountChange: false,
          builder: (_, session) => _CouponEditor(
              initial: initial,
              isNew: isNew,
              dao: dao ?? CouponDao(captureOwner: session.captureOwner))),
    );

/// Ten sam kolor oceny co na ekranie przebarwień.
Color _verdictColor(HeatTintVerdict v) => heatTintVerdictColor(v);

class _CouponEditor extends StatefulWidget {
  final CouponEntry initial;
  final bool isNew;
  final CouponDao dao;
  const _CouponEditor(
      {required this.initial, required this.isNew, required this.dao});

  @override
  State<_CouponEditor> createState() => _CouponEditorState();
}

class _CouponEditorState extends State<_CouponEditor> {
  late final CouponEntry _c = widget.initial;
  late final _date = TextEditingController(text: _c.date);
  late final _welder = TextEditingController(text: _c.welder);
  late final _machine = TextEditingController(text: _c.machine);
  late final _size = TextEditingController(text: _c.size);
  late final _program = TextEditingController(text: _c.programNo);
  late final _params = TextEditingController(text: _c.programParams);
  late final _o2 = TextEditingController(text: formatO2Ppm(_c.o2Ppm));
  late final _notes = TextEditingController(text: _c.notes);
  late final _acceptedBy = TextEditingController(text: _c.acceptedBy);
  late final _acceptedAt = TextEditingController(text: _c.acceptedAt);
  // Nowy kupon: „do oceny” — nigdy domyślne OK.
  late String _result = CouponResult.normalize(_c.result);
  int _tintLimit = kDefaultHeatTintLimit;
  String? _acceptedAtError;
  late int? _tint = _c.heatTint;
  bool _saving = false;
  bool _closing = false;
  String? _dateError;
  String? _o2Error;
  late final CouponEntry _snapshot0;

  @override
  void initState() {
    super.initState();
    _snapshot0 = _build(_c.o2Ppm);
    loadHeatTintLimit().then((v) {
      if (mounted) setState(() => _tintLimit = v);
    });
  }

  @override
  void dispose() {
    for (final c in [
      _date, _welder, _machine, _size, _program, _params, _o2, _notes,
      _acceptedBy, _acceptedAt,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  CouponEntry _build(double? o2) => _c.copyWith(
        date: _date.text.trim(),
        welder: _welder.text.trim(),
        machine: _machine.text.trim(),
        size: _size.text.trim(),
        programNo: _program.text.trim(),
        programParams: _params.text.trim(),
        o2Ppm: o2,
        heatTint: _tint,
        result: _result,
        notes: _notes.text.trim(),
        acceptedBy: _acceptedBy.text.trim(),
        acceptedAt: _acceptedAt.text.trim(),
      );

  bool get _dirty {
    final now = _build(parseO2Ppm(_o2.text));
    final a = now.toRow();
    final b = _snapshot0.toRow();
    return a.keys.any((k) => a[k] != b[k]) ||
        (_o2.text.trim().isNotEmpty && parseO2Ppm(_o2.text) == null);
  }

  Future<void> _close() async {
    if (_saving || _closing) return;
    final nav = Navigator.of(context);
    if (!_dirty) {
      nav.pop();
      return;
    }
    _closing = true;
    final discard = await showJournalDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr(pl: 'Porzucić zmiany?', en: 'Discard changes?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ctx.tr(pl: 'Wróć do edycji', en: 'Keep editing'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ctx.tr(pl: 'Porzuć', en: 'Discard'))),
        ],
      ),
    );
    _closing = false;
    if (discard == true && mounted) nav.pop();
  }

  Future<bool> _confirm(String title, List<String> lines, String okLabel) async {
    final ok = await showJournalDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(l, style: const TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.tr(pl: 'Popraw', en: 'Fix')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(okLabel),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _save() async {
    final date = normalizeWeldDate(_date.text);
    final accepted = normalizeWeldDate(_acceptedAt.text);
    final rawO2 = _o2.text.trim();
    final o2 = parseO2Ppm(rawO2);
    setState(() {
      _dateError = date == null
          ? context.tr(
              pl: 'Data RRRR-MM-DD lub DD.MM.RRRR',
              en: 'Date YYYY-MM-DD or DD.MM.YYYY')
          : null;
      _acceptedAtError = accepted == null
          ? context.tr(pl: 'Nieprawidłowa data', en: 'Invalid date')
          : null;
      _o2Error = rawO2.isNotEmpty && o2 == null
          ? context.tr(pl: 'Liczba ppm ≥ 0', en: 'A ppm value ≥ 0')
          : null;
    });
    if (date == null || accepted == null || _o2Error != null) return;
    _date.text = date;
    _acceptedAt.text = accepted;
    final c = _build(o2).copyWith(date: date, acceptedAt: accepted);
    final en = AppLanguageController.isEnglish;
    final warnings = couponWarnings(c, tintLimit: _tintLimit, en: en);
    if (warnings.isNotEmpty &&
        !await _confirm(
            context.tr(pl: 'Sprawdź wynik kuponu', en: 'Check the coupon'),
            warnings,
            context.tr(pl: 'Zapisz mimo to', en: 'Save anyway'))) {
      return;
    }
    if (!mounted) return;
    // Kupon podpięty do spoin: zmiana odnośnika (np. wynik OK → NOK) trafi
    // do każdej z nich — mówimy do których.
    if (!widget.isNew && c.reference != widget.initial.reference) {
      var linked = const <(String, String)>[];
      try {
        linked = await widget.dao.linkedWelds(c.id);
      } catch (e) {
        debugPrint('CouponLog linked welds failed: $e');
      }
      if (!mounted) return;
      if (linked.isNotEmpty &&
          !await _confirm(
              context.tr(
                  pl: 'Kupon podpięty do spoin (${linked.length})',
                  en: 'Coupon linked to welds (${linked.length})'),
              [
                context.tr(
                    pl: 'Odnośnik w spoinach zmieni się na: ${c.reference}. '
                        'Zmiana trafi do historii każdej spoiny:',
                    en: 'The reference in the welds becomes: ${c.reference}. '
                        'The change goes to the history of each weld:'),
                linked.map((w) => w.$2).join(', '),
              ],
              context.tr(pl: 'Zapisz', en: 'Save'))) {
        return;
      }
    }
    if (!mounted) return;
    final by = WelderIdentityService.instance.current?.stamp ?? '';
    setState(() => _saving = true);
    try {
      if (widget.isNew) {
        await widget.dao.insert(c, by: by);
      } else {
        await widget.dao.update(c, by: by);
      }
      if (!mounted) return;
      Navigator.pop(context, c);
    } catch (e) {
      debugPrint('CouponLog save error: $e');
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie zapisano kuponu. Spróbuj ponownie.',
            en: 'Coupon not saved. Try again.')),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final o2 = parseO2Ppm(_o2.text);
    final suggested = o2 == null ? null : heatTintLevelForO2Ppm(o2);
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) await _close();
      },
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.9,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      widget.isNew
                          ? context.tr(
                              pl: 'Nowy kupon próbny', en: 'New test coupon')
                          : context.tr(pl: 'Edytuj kupon', en: 'Edit coupon'),
                      style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: kText),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: kTextSec),
                    tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
                    onPressed: _saving ? null : _close,
                  ),
                ]),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      WjRow([
                        TextField(
                          controller: _date,
                          keyboardType: TextInputType.datetime,
                          decoration: InputDecoration(
                            labelText: context.tr(pl: 'Data', en: 'Date'),
                            errorText: _dateError,
                          ),
                        ),
                        TextField(
                          controller: _welder,
                          decoration: InputDecoration(
                              labelText:
                                  context.tr(pl: 'Spawacz', en: 'Welder')),
                        ),
                      ]),
                      WjRow([
                        TextField(
                          controller: _machine,
                          decoration: InputDecoration(
                              labelText: context.tr(
                                  pl: 'Maszyna / głowica',
                                  en: 'Machine / head')),
                        ),
                        TextField(
                          controller: _size,
                          decoration: InputDecoration(
                              labelText: context.tr(
                                  pl: 'Wymiar (OD×t)', en: 'Size (OD×t)'),
                              hintText: '2"×1.65'),
                        ),
                      ]),
                      WjRow([
                        TextField(
                          controller: _program,
                          decoration: InputDecoration(
                              labelText: context.tr(
                                  pl: 'Nr programu', en: 'Program no.')),
                        ),
                        TextField(
                          controller: _o2,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: context.tr(
                                pl: 'Odczyt O₂ (ppm)',
                                en: 'O₂ reading (ppm)'),
                            errorText: _o2Error,
                          ),
                        ),
                      ]),
                      TextField(
                        controller: _params,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: context.tr(
                              pl: 'Parametry programu',
                              en: 'Program parameters'),
                          hintText: context.tr(
                              pl: 'np. 85/45 A, 2.1 obr/min, gaz 8 l/min',
                              en: 'e.g. 85/45 A, 2.1 rpm, gas 8 l/min'),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        context.tr(
                            pl: 'Przebarwienie (próbka AWS D18.2)',
                            en: 'Heat tint (AWS D18.2 sample)'),
                        style: const TextStyle(fontSize: 12, color: kTextSec),
                      ),
                      if (suggested != null)
                        Text(
                          context.tr(
                            pl: 'Wzorzec nr ${suggested.level} wykonano przy '
                                '${formatO2Ppm(suggested.o2Ppm)} ppm O₂. To wartość najbliższa odczytowi. '
                                'Dobierz poziom kuponu, porównując jego kolor ze wzorcem.',
                            en: 'Reference sample ${suggested.level} used '
                                '${formatO2Ppm(suggested.o2Ppm)} ppm O₂, closest to your reading. '
                                'Select the coupon level by comparing its colour with the reference.',
                          ),
                          style:
                              const TextStyle(fontSize: 12, color: kTextMut),
                        ),
                      const SizedBox(height: 6),
                      _tintPicker(context),
                      const SizedBox(height: 14),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final r in [
                          (
                            CouponResult.pending,
                            context.tr(pl: 'Do oceny', en: 'To assess'),
                            kArc
                          ),
                          (CouponResult.ok, 'OK', kPass),
                          (CouponResult.nok, 'NOK', kFail),
                        ])
                          WjChoiceChip(
                            label: r.$2,
                            color: r.$3,
                            selected: _result == r.$1,
                            onTap: () => setState(() => _result = r.$1),
                          ),
                      ]),
                      const SizedBox(height: 10),
                      WjRow([
                        TextField(
                          controller: _acceptedBy,
                          decoration: InputDecoration(
                              labelText: context.tr(
                                  pl: 'Przyjął (kto)', en: 'Accepted by')),
                        ),
                        TextField(
                          controller: _acceptedAt,
                          keyboardType: TextInputType.datetime,
                          decoration: InputDecoration(
                            labelText: context.tr(
                                pl: 'Data przyjęcia', en: 'Accepted on'),
                            hintText: 'RRRR-MM-DD',
                            errorText: _acceptedAtError,
                          ),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _notes,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: context.tr(pl: 'Uwagi', en: 'Notes'),
                          hintText: context.tr(
                              pl: 'np. boroskop poz. 2, przetop OK',
                              en: 'e.g. borescope lvl 2, full penetration OK'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: EdgeInsets.fromLTRB(
                    16, 8, 16, 8 + MediaQuery.viewPaddingOf(context).bottom),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: kBorder)),
                ),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                    backgroundColor: kArc,
                    foregroundColor: kOnArc,
                  ),
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_saving
                      ? context.tr(pl: 'Zapisywanie...', en: 'Saving...')
                      : context.tr(pl: 'Zapisz', en: 'Save')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Ten swatches, 48 dp each, plus "none".
  Widget _tintPicker(BuildContext context) {
    final en = AppLanguageController.isEnglish;
    final picked = kHeatTintLevels.where((l) => l.level == _tint).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _tintChip(
              key: const ValueKey('heat-tint-none'),
              selected: _tint == null,
              color: kBg,
              label: '—',
              onTap: () => setState(() => _tint = null),
            ),
            for (final l in kHeatTintLevels)
              _tintChip(
                key: ValueKey('heat-tint-${l.level}'),
                selected: _tint == l.level,
                color: l.swatch,
                label: '${l.level}',
                onTap: () => setState(() => _tint = l.level),
              ),
          ],
        ),
        if (picked != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${picked.level} — ${en ? picked.nameEn : picked.namePl} '
              '(${en ? 'reference gas' : 'gaz wzorca'} ${picked.approxO2} O₂)'
              '${picked.level > _tintLimit ? (en ? ' — above the project limit ≤ $_tintLimit' : ' — ponad limit projektu ≤ $_tintLimit') : ''}',
              style: TextStyle(
                  fontSize: 12,
                  color: picked.level > _tintLimit
                      ? kFail
                      : _verdictColor(picked.verdict)),
            ),
          ),
      ],
    );
  }

  Widget _tintChip({
    required Key key,
    required bool selected,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) =>
      Semantics(
        key: key,
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: kMinTapTarget,
            height: kMinTapTarget,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                  color: selected ? kArc : kBorder, width: selected ? 3 : 1),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: color.computeLuminance() > 0.35
                    ? Colors.black
                    : Colors.white,
              ),
            ),
          ),
        ),
      );
}
