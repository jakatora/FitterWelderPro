// Ściąga odbioru VT wg PN-EN ISO 5817 — lista kontrolna przy spoinie.
//
// Kontroler wpisuje grubość, rodzaj złącza i wymagany poziom B/C/D, widzi
// limity z tablicy 1 i zaznacza brak albo pomiar. Werdykt (zgodna /
// niezgodna, osiągnięty poziom) zapisuje się do wpisu dziennika spoin.
// Liczby i zapis: lib/domain/vt_acceptance/vt_checklist.dart.

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../database/weld_journal_dao.dart';
import '../../domain/iso5817/iso5817_limits.dart';
import '../../domain/iso5817/iso5817_table.dart';
import '../../domain/vt_acceptance/vt_checklist.dart';
import '../../domain/weld_journal/weld_entry.dart';
import '../../domain/weld_journal/weld_numbering.dart';
import '../../i18n/app_language.dart';
import '../../services/welder_identity.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/field_caption.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/number_field.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workshop_calculation.dart';

class VtAcceptancePage extends StatelessWidget {
  final WeldJournalDao? dao;
  final DateTime Function()? clock;

  const VtAcceptancePage({super.key, this.dao, this.clock});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        builder: (_, session) => _VtBody(
          session: session,
          dao: dao ?? WeldJournalDao(owner: session.captureOwner),
          clock: clock,
        ),
      );
}

class _VtBody extends StatefulWidget {
  final LocalRecordSession session;
  final WeldJournalDao dao;
  final DateTime Function()? clock;

  const _VtBody({required this.session, required this.dao, this.clock});

  @override
  State<_VtBody> createState() => _VtBodyState();
}

class _VtBodyState extends State<_VtBody> {
  static const _uuid = Uuid();

  Iso5817Level _level = Iso5817Level.c;
  Iso5817WeldKind _kind = Iso5817WeldKind.butt;
  bool _circumferential = true;
  final _t = TextEditingController();
  final _b = TextEditingController();
  final _a = TextEditingController();
  final Map<String, VtMark> _marks = {};
  final Map<String, bool> _short = {};
  final Map<String, bool> _observed = {};
  late final Map<String, TextEditingController> _measured = {
    for (final row in kVtRows)
      if (row.kind == VtRowKind.measured) row.id: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    for (final c in [_t, _b, _a, ..._measured.values]) {
      c.addListener(_recalc);
    }
  }

  void _recalc() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [_t, _b, _a, ..._measured.values]) {
      c.dispose();
    }
    super.dispose();
  }

  VtChecklistInput get _input => VtChecklistInput(
        t: parseDecimal(_t.text),
        faceWidth: parseDecimal(_b.text),
        throat: parseDecimal(_a.text),
        required: _level,
        kind: _kind,
        circumferential: _circumferential,
        readings: {
          for (final row in kVtRows)
            row.id: VtReading(
              mark: _marks[row.id] ?? VtMark.unset,
              measured: parseDecimal(_measured[row.id]?.text ?? ''),
              isShort: _short[row.id] ?? false,
              observed: _observed[row.id] ?? false,
            ),
        },
      );

  VtVerdict get _verdict => evaluateVtChecklist(_input);

  String _date() {
    final d = (widget.clock ?? DateTime.now)();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
  }

  String _stamp() => WelderIdentityService.instance.current?.stamp ?? '';

  Future<void> _openSave() async {
    if (!widget.session.isCurrent) return;
    final verdict = _verdict;
    if (!verdict.canSave) return;
    final en = context.language == AppLanguage.en;
    final date = _date();
    List<WeldEntry> welds;
    try {
      welds = (await widget.dao.listAll()).where((e) => !e.isDeleted).toList();
    } catch (e) {
      debugPrint('vt journal load failed: $e');
      if (!mounted || !widget.session.isCurrent) return;
      _snack(context.tr(
          pl: 'Nie udało się wczytać dziennika.',
          en: 'Could not load the journal.'));
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    final request = await showModalBottomSheet<_SaveRequest>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.calcCard,
      builder: (_) => LocalRecordScope(
        restartOnAccountChange: false,
        originSession: widget.session,
        builder: (_, __) => _SaveSheet(
          welds: welds,
          verdict: verdict,
          date: date,
          en: en,
        ),
      ),
    );
    if (request == null || !mounted || !widget.session.isCurrent) return;
    await _write(request, verdict, date, en);
  }

  Future<void> _write(
      _SaveRequest request, VtVerdict verdict, String date, bool en) async {
    try {
      final fresh = await widget.dao.listAll();
      if (!mounted || !widget.session.isCurrent) return;
      if (request.weldId != null) {
        WeldEntry? current;
        for (final e in fresh) {
          if (e.id == request.weldId && !e.isDeleted) current = e;
        }
        if (current == null) {
          _snack(context.tr(
              pl: 'Nie ma już tej spoiny w dzienniku.',
              en: 'That weld is no longer in the journal.'));
          return;
        }
        final plan = applyVtAssessment(current, verdict, date: date, en: en);
        if (plan.rejected) return;
        if (plan.duplicate) {
          _snack(context.tr(
              pl: 'Ta ocena jest już przy spoinie ${current.weldNo}.',
              en: 'This assessment is already on weld ${current.weldNo}.'));
          return;
        }
        await widget.dao.update(plan.entry, by: _stamp(), expected: current);
      } else {
        final plan = planVtWeld(
          existing: fresh,
          projectName: request.project,
          weldNo: request.weldNo,
          id: _uuid.v4(),
          verdict: verdict,
          date: date,
          en: en,
        );
        if (plan.duplicateNumber) {
          _snack(context.tr(
              pl: 'Numer ${plan.weldNo} jest już w tym projekcie.',
              en: 'Number ${plan.weldNo} is already used in this project.'));
          return;
        }
        final entry = plan.entry;
        if (plan.rejected || entry == null) return;
        await widget.dao.insert(entry, by: _stamp());
      }
    } on WeldEntryChanged {
      if (!mounted || !widget.session.isCurrent) return;
      _snack(context.tr(
          pl: 'Spoina zmieniła się w międzyczasie. Otwórz zapis jeszcze raz.',
          en: 'The weld changed in the meantime. Open the save again.'));
      return;
    } catch (e) {
      debugPrint('vt journal save failed: $e');
      if (!mounted || !widget.session.isCurrent) return;
      _snack(context.tr(
          pl: 'Nie udało się zapisać w dzienniku.',
          en: 'Could not save to the journal.'));
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    _snack(context.tr(
        pl: 'Ocena VT zapisana w dzienniku spoin.',
        en: 'VT assessment saved in the weld journal.'));
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final verdict = _verdict;
    final rows = vtRowsFor(_kind);
    return Scaffold(
      backgroundColor: context.calcBg,
      appBar: workshopAppBar(
        context,
        title: Text(
            context.tr(pl: 'Ściąga odbioru VT', en: 'VT acceptance sheet')),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            key: const ValueKey('vt-save'),
            style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: verdict.canSave ? _openSave : null,
            child: Text(context.tr(
                pl: 'Zapisz do dziennika spoin',
                en: 'Save to the weld journal')),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Text(
            context.tr(
              pl: 'Lista VT przy spoinie. Limity B / C / D z PN-EN ISO 5817:2014, '
                  'tablica 1, zależą od grubości i rodzaju złącza.',
              en: 'VT list for one weld. B / C / D limits from EN ISO 5817:2014, '
                  'Table 1, depend on thickness and joint type.',
            ),
            style: TextStyle(
                color: context.calcTextSec, fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 12),
          _VerdictBanner(verdict: verdict, en: en),
          const SizedBox(height: 16),
          Text(context.tr(pl: 'Złącze', en: 'Joint'),
              style: TextStyle(
                  color: context.calcTextSec,
                  fontSize: 13,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          _LevelPicker(
            level: _level,
            onChanged: (l) {
              Haptic.tap();
              setState(() => _level = l);
            },
          ),
          const SizedBox(height: 10),
          _KindPicker(
            kind: _kind,
            onChanged: (k) {
              if (k == _kind) return;
              Haptic.tap();
              setState(() => _kind = k);
            },
          ),
          if (_kind == Iso5817WeldKind.butt) ...[
            const SizedBox(height: 10),
            _AlignPicker(
              circumferential: _circumferential,
              onChanged: (v) {
                if (v == _circumferential) return;
                Haptic.tap();
                setState(() => _circumferential = v);
              },
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                context.tr(
                  pl: 'Brak przetopu i przesunięcie liniowe dotyczą spoin czołowych.',
                  en: 'Incomplete root penetration and linear misalignment apply to butt welds.',
                ),
                key: const ValueKey('vt-fillet-note'),
                style: TextStyle(color: context.calcTextMut, fontSize: 12),
              ),
            ),
          const SizedBox(height: 12),
          _num(
            key: const ValueKey('vt-t'),
            controller: _t,
            label: context.tr(pl: 'Grubość t (mm)', en: 'Thickness t (mm)'),
            helper: context.tr(
                pl: 'Cieńszy element, gdy grubości się różnią. Norma od 0,5 mm.',
                en: 'The thinner part when thicknesses differ. The standard starts at 0.5 mm.'),
          ),
          _num(
            key: const ValueKey('vt-b'),
            controller: _b,
            label: context.tr(
                pl: 'Szerokość lica b (mm)', en: 'Face width b (mm)'),
            helper: context.tr(
                pl: 'Potrzebna, gdy mierzysz nadlew.',
                en: 'Required when you measure excess weld metal.'),
          ),
          if (_kind == Iso5817WeldKind.fillet)
            _num(
              key: const ValueKey('vt-a'),
              controller: _a,
              label: context.tr(
                  pl: 'Grubość spoiny a (mm)', en: 'Throat thickness a (mm)'),
              helper: context.tr(
                  pl: 'Potrzebna, gdy mierzysz por na spoinie pachwinowej.',
                  en: 'Required when you measure a pore on a fillet weld.'),
            ),
          const SizedBox(height: 8),
          for (final row in rows) ...[
            _RowCard(
              row: row,
              result: verdict.row(row.id),
              en: en,
              measured: _measured[row.id],
              isShort: _short[row.id] ?? false,
              onMark: (m) {
                Haptic.tap();
                setState(() => _marks[row.id] = m);
              },
              onShort: (v) {
                Haptic.tap();
                setState(() => _short[row.id] = v);
              },
              onObserved: (v) {
                Haptic.tap();
                setState(() => _observed[row.id] = v);
              },
            ),
            const SizedBox(height: 10),
          ],
          const _Disclaimer(),
        ],
      ),
    );
  }

  Widget _num({
    required Key key,
    required TextEditingController controller,
    required String label,
    required String helper,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: FieldCaption(
        label: label,
        helper: helper,
        builder: (fieldLabel, fieldHelper) => TextField(
          key: key,
          controller: controller,
          keyboardType: numberKeyboard(),
          inputFormatters: numberInputFormatters(),
          decoration: InputDecoration(
            labelText: fieldLabel,
            helperText: fieldHelper,
            helperMaxLines: 3,
          ),
        ),
      ),
    );
  }
}

class _LevelPicker extends StatelessWidget {
  final Iso5817Level level;
  final ValueChanged<Iso5817Level> onChanged;
  const _LevelPicker({required this.level, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
              context.tr(pl: 'Poziom z rysunku', en: 'Level on the drawing'),
              style: TextStyle(color: context.calcText, fontSize: 14)),
        ),
        SegmentedButton<Iso5817Level>(
          key: const ValueKey('vt-level'),
          showSelectedIcon: false,
          style: const ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size(56, kMinTapTarget)),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          segments: [
            for (final l in Iso5817Level.values)
              ButtonSegment(
                value: l,
                label: Text(l.letter,
                    key: ValueKey('vt-level-${l.letter}'),
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
              ),
          ],
          selected: {level},
          onSelectionChanged: (s) => onChanged(s.first),
        ),
      ],
    );
  }
}

class _KindPicker extends StatelessWidget {
  final Iso5817WeldKind kind;
  final ValueChanged<Iso5817WeldKind> onChanged;
  const _KindPicker({required this.kind, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<Iso5817WeldKind>(
        key: const ValueKey('vt-kind'),
        showSelectedIcon: false,
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(0, kMinTapTarget)),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        segments: [
          ButtonSegment(
            value: Iso5817WeldKind.butt,
            label: Text(context.tr(pl: 'Czołowa', en: 'Butt'),
                key: const ValueKey('vt-kind-butt')),
          ),
          ButtonSegment(
            value: Iso5817WeldKind.fillet,
            label: Text(context.tr(pl: 'Pachwinowa', en: 'Fillet'),
                key: const ValueKey('vt-kind-fillet')),
          ),
        ],
        selected: {kind},
        onSelectionChanged: (s) => onChanged(s.first),
      ),
    );
  }
}

class _AlignPicker extends StatelessWidget {
  final bool circumferential;
  final ValueChanged<bool> onChanged;
  const _AlignPicker({required this.circumferential, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<bool>(
        key: const ValueKey('vt-align'),
        showSelectedIcon: false,
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(0, kMinTapTarget)),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        segments: [
          ButtonSegment(
            value: true,
            label: Text(context.tr(pl: 'Obwodowa', en: 'Circumferential'),
                key: const ValueKey('vt-align-circ')),
          ),
          ButtonSegment(
            value: false,
            label: Text(context.tr(pl: 'Wzdłużna', en: 'Longitudinal'),
                key: const ValueKey('vt-align-long')),
          ),
        ],
        selected: {circumferential},
        onSelectionChanged: (s) => onChanged(s.first),
      ),
    );
  }
}

class _VerdictBanner extends StatelessWidget {
  final VtVerdict verdict;
  final bool en;
  const _VerdictBanner({required this.verdict, required this.en});

  @override
  Widget build(BuildContext context) {
    final color = switch (verdict.kind) {
      VtVerdictKind.conforming => context.calcPass,
      VtVerdictKind.nonConforming => context.calcFail,
      VtVerdictKind.incomplete => context.calcTextSec,
    };
    final icon = switch (verdict.kind) {
      VtVerdictKind.conforming => Icons.check_circle_outline,
      VtVerdictKind.nonConforming => Icons.cancel_outlined,
      VtVerdictKind.incomplete => Icons.edit_outlined,
    };
    final sub = vtIndicativeSubline(verdict, en: en);
    return Container(
      key: const ValueKey('vt-verdict'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.55), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: color, size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  vtHeadline(verdict, en: en),
                  key: const ValueKey('vt-headline'),
                  style: TextStyle(
                      color: color,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      height: 1.3),
                ),
              ),
            ],
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(sub,
                key: const ValueKey('vt-subline'),
                style: TextStyle(color: context.calcText, fontSize: 13)),
          ],
        ],
      ),
    );
  }
}

class _RowCard extends StatelessWidget {
  final VtRow row;
  final VtRowResult result;
  final bool en;
  final TextEditingController? measured;
  final bool isShort;
  final ValueChanged<VtMark> onMark;
  final ValueChanged<bool> onShort;
  final ValueChanged<bool> onObserved;

  const _RowCard({
    required this.row,
    required this.result,
    required this.en,
    required this.measured,
    required this.isShort,
    required this.onMark,
    required this.onShort,
    required this.onObserved,
  });

  @override
  Widget build(BuildContext context) {
    final item = result.item;
    final ref = item == null ? '' : '${item.no} · ${item.codes.join(', ')}';
    final hint = en ? row.hintEn : row.hintPl;
    return Material(
      key: ValueKey('vt-row-${row.id}'),
      color: context.calcCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: context.calcBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(en ? row.nameEn : row.namePl,
                style: TextStyle(
                    color: context.calcText,
                    fontSize: 16,
                    fontWeight: FontWeight.w800)),
            if (ref.isNotEmpty)
              Text(ref,
                  style: TextStyle(color: context.calcTextMut, fontSize: 12)),
            if (row.kind == VtRowKind.indicative) ...[
              const SizedBox(height: 6),
              Container(
                key: ValueKey('vt-indicative-${row.id}'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: context.calcWarn.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  context.tr(pl: 'Orientacyjne', en: 'Indicative'),
                  style: TextStyle(
                      color: context.calcWarn,
                      fontWeight: FontWeight.w800,
                      fontSize: 12),
                ),
              ),
            ] else if (result.limits.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                key: ValueKey('vt-limits-${row.id}'),
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final level in Iso5817Level.values)
                    Text(
                      '${level.letter} ${iso5817LimitValueText(result.limits[level]!, en: en)}',
                      key: ValueKey('vt-limit-${row.id}-${level.letter}'),
                      style: TextStyle(
                          color: context.calcText,
                          fontSize: 13,
                          fontWeight: FontWeight.w700),
                    ),
                ],
              ),
            ],
            if (hint.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(hint,
                  style: TextStyle(
                      color: context.calcTextSec, fontSize: 12, height: 1.35)),
            ],
            const SizedBox(height: 8),
            if (row.kind == VtRowKind.indicative)
              SwitchListTile(
                key: ValueKey('vt-observed-${row.id}'),
                contentPadding: EdgeInsets.zero,
                value: result.indicativeObserved,
                onChanged: onObserved,
                title: Text(
                  context.tr(pl: 'Zaobserwowano', en: 'Observed'),
                  style: TextStyle(color: context.calcText, fontSize: 14),
                ),
              )
            else ...[
              _MarkPicker(row: row, mark: result.mark, onChanged: onMark),
              if (row.kind == VtRowKind.measured &&
                  result.mark == VtMark.found &&
                  measured != null) ...[
                const SizedBox(height: 8),
                FieldCaption(
                  label: context.tr(pl: 'Pomiar (mm)', en: 'Measurement (mm)'),
                  builder: (label, _) => TextField(
                    key: ValueKey('vt-measure-${row.id}'),
                    controller: measured,
                    keyboardType: numberKeyboard(),
                    inputFormatters: numberInputFormatters(),
                    decoration: InputDecoration(labelText: label),
                  ),
                ),
              ],
              if (result.asksShort)
                SwitchListTile(
                  key: ValueKey('vt-short-${row.id}'),
                  contentPadding: EdgeInsets.zero,
                  value: isShort,
                  onChanged: onShort,
                  title: Text(
                    context.tr(
                        pl: 'Niezgodność krótka', en: 'Short imperfection'),
                    style: TextStyle(color: context.calcText, fontSize: 14),
                  ),
                ),
            ],
            const SizedBox(height: 4),
            Text(vtRowNote(result, en: en),
                key: ValueKey('vt-note-${row.id}'),
                style: TextStyle(
                    color: context.calcTextSec, fontSize: 13, height: 1.35)),
          ],
        ),
      ),
    );
  }
}

class _MarkPicker extends StatelessWidget {
  final VtRow row;
  final VtMark mark;
  final ValueChanged<VtMark> onChanged;
  const _MarkPicker({
    required this.row,
    required this.mark,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final selected = mark == VtMark.unset ||
            mark == VtMark.notApplicable && !row.allowsNotApplicable
        ? <VtMark>{}
        : {mark};
    return SegmentedButton<VtMark>(
      key: ValueKey('vt-mark-${row.id}'),
      showSelectedIcon: false,
      emptySelectionAllowed: true,
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, kMinTapTarget)),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      segments: [
        ButtonSegment(
          value: VtMark.clear,
          label: Text(context.tr(pl: 'Brak', en: 'None'),
              key: ValueKey('vt-clear-${row.id}')),
        ),
        ButtonSegment(
          value: VtMark.found,
          label: Text(context.tr(pl: 'Jest', en: 'Found'),
              key: ValueKey('vt-found-${row.id}')),
        ),
        if (row.allowsNotApplicable)
          ButtonSegment(
            value: VtMark.notApplicable,
            label: Text('N/d', key: ValueKey('vt-na-${row.id}')),
          ),
      ],
      selected: selected,
      onSelectionChanged: (s) {
        if (s.isEmpty) return;
        onChanged(s.first);
      },
    );
  }
}

class _Disclaimer extends StatelessWidget {
  const _Disclaimer();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('vt-disclaimer'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.calcCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.calcBorder),
      ),
      child: Text(
        iso5817Disclaimer(en: context.language == AppLanguage.en),
        style: TextStyle(color: context.calcTextMut, fontSize: 11, height: 1.4),
      ),
    );
  }
}

class _SaveRequest {
  final String? weldId;
  final String project;
  final String weldNo;
  const _SaveRequest.existing(this.weldId)
      : project = '',
        weldNo = '';
  const _SaveRequest.created(this.project, this.weldNo) : weldId = null;
}

class _SaveSheet extends StatefulWidget {
  final List<WeldEntry> welds;
  final VtVerdict verdict;
  final String date;
  final bool en;
  const _SaveSheet({
    required this.welds,
    required this.verdict,
    required this.date,
    required this.en,
  });

  @override
  State<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends State<_SaveSheet> {
  final _project = TextEditingController();
  final _no = TextEditingController();
  bool _create = false;
  bool _touched = false;
  bool _syncing = false;
  String? _picked;

  @override
  void initState() {
    super.initState();
    _create = widget.welds.isEmpty;
    _project.addListener(_onProject);
    _no.addListener(_onNo);
  }

  void _onProject() {
    if (!_create) return;
    if (!_touched) {
      _syncing = true;
      _no.text = _project.text.trim().isEmpty
          ? ''
          : suggestNextWeldNo(widget.welds, projectName: _project.text);
      _syncing = false;
    }
    setState(() {});
  }

  void _onNo() {
    if (_syncing) return;
    _touched = true;
    setState(() {});
  }

  @override
  void dispose() {
    _project.dispose();
    _no.dispose();
    super.dispose();
  }

  WeldEntry? get _current {
    for (final w in widget.welds) {
      if (w.id == _picked) return w;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final en = widget.en;
    final current = _current;
    final existingPlan = current == null
        ? null
        : applyVtAssessment(current, widget.verdict, date: widget.date, en: en);
    final created = _create
        ? planVtWeld(
            existing: widget.welds,
            projectName: _project.text,
            weldNo: _no.text,
            id: 'preview',
            verdict: widget.verdict,
            date: widget.date,
            en: en,
          )
        : null;
    final duplicateExisting = existingPlan?.duplicate ?? false;
    final duplicateNew = created?.duplicateNumber ?? false;
    final canExisting = !_create && current != null && !duplicateExisting;
    final canNew = _create && created != null && created.entry != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr(
                  pl: 'Zapisz ocenę VT do spoiny',
                  en: 'Save the VT assessment to a weld'),
              style: TextStyle(
                  color: context.calcArc,
                  fontSize: 16,
                  fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(vtHeadline(widget.verdict, en: en),
                style: TextStyle(color: context.calcText, fontSize: 13)),
            const SizedBox(height: 12),
            SegmentedButton<bool>(
              key: const ValueKey('vt-save-mode'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(0, kMinTapTarget)),
              ),
              segments: [
                ButtonSegment(
                  value: false,
                  label: Text(context.tr(pl: 'Istniejąca', en: 'Existing'),
                      key: const ValueKey('vt-mode-existing')),
                ),
                ButtonSegment(
                  value: true,
                  label: Text(context.tr(pl: 'Nowa', en: 'New'),
                      key: const ValueKey('vt-mode-new')),
                ),
              ],
              selected: {_create},
              onSelectionChanged: (s) => setState(() => _create = s.first),
            ),
            const SizedBox(height: 12),
            if (!_create)
              widget.welds.isEmpty
                  ? Text(context.tr(
                      pl: 'Dziennik jest pusty — załóż nową spoinę.',
                      en: 'The journal is empty — create a new weld.'))
                  : DropdownButtonFormField<String>(
                      key: const ValueKey('vt-weld-pick'),
                      initialValue: _picked,
                      isExpanded: true,
                      decoration: InputDecoration(
                          labelText: context.tr(pl: 'Spoina', en: 'Weld')),
                      items: [
                        for (final w in widget.welds.take(200))
                          DropdownMenuItem(
                            value: w.id,
                            child: Text(
                              [w.weldNo, w.projectName]
                                  .where((s) => s.trim().isNotEmpty)
                                  .join(' · '),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => setState(() => _picked = v),
                    )
            else ...[
              TextField(
                key: const ValueKey('vt-project'),
                controller: _project,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                    labelText: context.tr(pl: 'Projekt', en: 'Project')),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('vt-weld-no'),
                controller: _no,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: context.tr(pl: 'Numer spoiny', en: 'Weld number'),
                  helperText: context.tr(
                      pl: 'Pusty numer dostaje następny wolny, od W-001.',
                      en: 'An empty number takes the next free one, from W-001.'),
                ),
              ),
            ],
            if (duplicateExisting || duplicateNew) ...[
              const SizedBox(height: 8),
              Text(
                duplicateNew
                    ? context.tr(
                        pl: 'Ten numer jest już w projekcie.',
                        en: 'This number is already used in the project.')
                    : context.tr(
                        pl: 'Ta ocena jest już zapisana przy tej spoinie.',
                        en: 'This assessment is already saved on this weld.'),
                key: const ValueKey('vt-duplicate'),
                style: TextStyle(color: context.calcFail, fontSize: 13),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('vt-confirm'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(kMinTapTarget)),
              onPressed: canExisting || canNew
                  ? () {
                      if (!mounted) return;
                      Navigator.pop(
                        context,
                        _create
                            ? _SaveRequest.created(
                                _project.text.trim(), _no.text.trim())
                            : _SaveRequest.existing(_picked!),
                      );
                    }
                  : null,
              child: Text(context.tr(pl: 'Zapisz', en: 'Save')),
            ),
          ],
        ),
      ),
    );
  }
}
