// Zakładka „Spoiny": pozycje złączy i pozycje dodatkowe wyceny.

import '../../widgets/account_session_popup.dart';
import '../../services/cut_quote_import.dart';
import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import 'package:uuid/uuid.dart';

import '../../domain/quotes/quote_calculator.dart';
import '../../domain/quotes/quote_labels.dart';
import '../../domain/quotes/quote_rounding.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/number_field.dart';
import 'quote_edit_page.dart' show QuoteChanged;
import 'quote_import_sheet.dart';
import 'quote_joint_page.dart';
import 'quote_widgets.dart';

class QuoteScopeTab extends StatelessWidget {
  final WeldQuote quote;
  final QuoteResult? result;
  final QuoteChanged onChanged;

  /// Zmiana liczona od AKTUALNEJ wyceny — dla akcji, które wracają po
  /// czasie (okno pozycji, „Cofnij" w SnackBarze), a ten widżet trzyma
  /// wycenę z chwili zbudowania.
  final void Function(WeldQuote Function(WeldQuote current)) onUpdate;
  final VoidCallback onOpenDetails;

  const QuoteScopeTab({
    super.key,
    required this.quote,
    required this.result,
    required this.onChanged,
    required this.onUpdate,
    required this.onOpenDetails,
  });

  Future<void> _editJoint(BuildContext context, [QuoteJoint? j]) async {
    final saved = await Navigator.of(context).push<QuoteJoint>(
      ownerBoundPageRoute(
          builder: (_) => QuoteJointPage(quote: quote, joint: j)),
    );
    if (saved == null) return;
    onUpdate((cur) {
      final list = [...cur.joints];
      final i = list.indexWhere((x) => x.id == saved.id);
      if (i >= 0) {
        list[i] = saved;
      } else {
        list.add(saved);
      }
      return cur.copyWith(joints: list);
    });
  }

  /// Import ze skanu ISO / dziennika spoin / projektu CUT. Pozycje dochodzą
  /// do AKTUALNEJ wyceny (okno wraca po czasie), a „Cofnij" zdejmuje tylko
  /// je.
  Future<void> _import(BuildContext context) async {
    final added = await showQuoteImport(context, quote: quote);
    if (!context.mounted || added == null || added.isEmpty) return;
    // A row edited after import is no longer the same immutable object.
    // Undo must not delete the user's revised quantity or description.
    final untouched = Set<QuoteJoint>.identity()..addAll(added);
    onUpdate((cur) => cur.copyWith(joints: [...cur.joints, ...added]));
    if (!context.mounted) return;
    final welds = added.fold(0, (a, j) => a + j.count);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        persist: false,
        content: Text(context.tr(
            pl: 'Dodano pozycji: ${added.length} (spoin: $welds).',
            en: 'Added items: ${added.length} (welds: $welds).')),
        action: SnackBarAction(
          label: context.tr(pl: 'Cofnij', en: 'Undo'),
          onPressed: () => onUpdate((cur) => cur.copyWith(
              joints: cur.joints.where((x) => !untouched.contains(x)).toList())),
        ),
      ));
  }

  void _duplicate(QuoteJoint j) {
    final list = [...quote.joints];
    final i = list.indexWhere((x) => x.id == j.id);
    list.insert(
        i + 1, j.copyWith(id: const Uuid().v4(), cutOrigin: () => null));
    onChanged(quote.copyWith(joints: list));
  }

  void _removeJoint(BuildContext context, QuoteJoint j) {
    final index = quote.joints.indexWhere((x) => x.id == j.id);
    onUpdate((cur) =>
        cur.copyWith(joints: cur.joints.where((x) => x.id != j.id).toList()));
    Haptic.tap();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        persist: false,
        content: Text(context.tr(pl: 'Usunięto pozycję.', en: 'Item removed.')),
        action: SnackBarAction(
          label: context.tr(pl: 'Cofnij', en: 'Undo'),
          // Wraca tylko ta pozycja — inne zmiany zrobione po usunięciu
          // zostają.
          onPressed: () => onUpdate((cur) {
            if (cur.joints.any((x) => x.id == j.id)) return cur;
            final list = [...cur.joints];
            list.insert(index.clamp(0, list.length), j);
            return cur.copyWith(joints: list);
          }),
        ),
      ));
  }

  Future<void> _editExtra(BuildContext context, [QuoteExtra? e]) async {
    final saved = await showOwnerBoundDialog<QuoteExtra>(
      context: context,
      builder: (_) =>
          _ExtraDialog(extra: e, quote: quote, checkTotal: result != null),
    );
    if (saved == null) return;
    onUpdate((cur) {
      final list = [...cur.extras];
      final i = list.indexWhere((x) => x.id == saved.id);
      if (i >= 0) {
        list[i] = saved;
      } else {
        list.add(saved);
      }
      return cur.copyWith(extras: list);
    });
  }

  void _removeExtra(QuoteExtra e) => onUpdate((cur) =>
      cur.copyWith(extras: cur.extras.where((x) => x.id != e.id).toList()));

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final joints = result?.joints ??
        [for (final j in quote.joints) computeJoint(quote, j)];
    final invalid = joints.where((j) => !j.isValid).length;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        // Kontekst wyceny — jedno dotknięcie do zakładki Dane.
        InkWell(
          key: const ValueKey('quote-context'),
          onTap: onOpenDetails,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(Icons.tune, size: 18, color: context.calcTextMut),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    [
                      en ? quote.material.labelEn : quote.material.labelPl,
                      if (joints.any((r) => r.scheme != quote.scheme))
                        context.tr(
                            pl: 'Domyślnie ${quote.scheme.label}',
                            en: 'Default ${quote.scheme.label}')
                      else
                        quote.scheme.label,
                      en ? quote.site.labelEn : quote.site.labelPl,
                      if (quote.purge)
                        context.tr(pl: 'formowanie', en: 'purge'),
                    ].join('  ·  '),
                    style:
                        TextStyle(fontSize: 12.5, color: context.calcTextSec),
                  ),
                ),
                const SizedBox(width: 10),
                Text(context.tr(pl: 'Zmień', en: 'Change'),
                    style: TextStyle(
                        color: context.calcArc, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (quote.joints.any((j) => j.cutOrigin != null)) _CutStatus(quote),
        if (invalid > 0)
          QuoteNotice(
            adaptToDark: true,
            color: context.calcFail,
            icon: Icons.error_outline,
            text: context.tr(
                pl: 'Pozycje z błędem ($invalid) nie są liczone — popraw je.',
                en: 'Items with errors ($invalid) are not counted — fix them.'),
          ),
        if (quote.joints.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              context.tr(
                pl: 'Dodaj spoiny, które masz wykonać: np. 24 spoiny DN100 '
                    'Sch 40 w pozycji 5G. Aplikacja policzy stopiwo, czas, '
                    'spoiwo, gaz i prąd, a z Twoich stawek — cenę.',
                en: 'Add the welds you have to make: e.g. 24 welds DN100 '
                    'Sch 40 in 5G. The app works out deposit, time, filler, '
                    'gas and power, and — from your rates — the price.',
              ),
              style: TextStyle(color: context.calcTextSec, height: 1.45),
            ),
          ),
        for (final (i, j) in quote.joints.indexed)
          _JointCard(
            key: ValueKey('joint-${j.id}'),
            index: i,
            joint: j,
            result: joints.length > i ? joints[i] : null,
            onEdit: () => _editJoint(context, j),
            onDuplicate: () => _duplicate(j),
            onDelete: () => _removeJoint(context, j),
          ),
        const SizedBox(height: 4),
        FilledButton.icon(
          key: const ValueKey('add-joint'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            backgroundColor: kArc,
            foregroundColor: kOnArc,
          ),
          onPressed: () => _editJoint(context),
          icon: const Icon(Icons.add),
          label: Text(context.tr(pl: 'Dodaj spoiny', en: 'Add welds'),
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('import-joints'),
          style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(kMinTapTarget)),
          onPressed: () => _import(context),
          icon: const Icon(Icons.move_to_inbox_outlined),
          label: Text(context.tr(
              pl: 'Importuj spoiny (ISO, CUT, dziennik)',
              en: 'Import welds (ISO, CUT, journal)')),
        ),
        const SizedBox(height: 20),
        QuoteSection(
          adaptToDark: true,
          title: context.tr(pl: 'Pozycje dodatkowe', en: 'Additional items'),
          subtitle: context.tr(
              pl: 'Dojazd, wynajem agregatu, materiał, PWHT u podwykonawcy, '
                  'rusztowanie…',
              en: 'Travel, generator hire, material, subcontracted PWHT, '
                  'scaffolding…'),
          children: [
            for (final e in quote.extras)
              ListTile(
                key: ValueKey('extra-${e.id}'),
                contentPadding: EdgeInsets.zero,
                onTap: () => _editExtra(context, e),
                title: Text(e.description.trim().isEmpty
                    ? context.tr(pl: '(bez opisu)', en: '(no description)')
                    : e.description),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${formatQuoteInput(e.quantity, en: en)} ${e.unit} × ${formatQuoteInput(e.unitPrice, en: en, minDecimals: 2)} zł'
                      '${e.withMarkup ? '' : context.tr(pl: '  ·  bez narzutu', en: '  ·  no markup')}',
                      style:
                          TextStyle(fontSize: 12, color: context.calcTextMut),
                    ),
                    if (_extraCost(quote, e) case final amount?)
                      FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(formatPln(amount, english: en),
                              style: TextStyle(
                                  color: context.calcText,
                                  fontWeight: FontWeight.w700)))
                    else
                      Text(
                          context.tr(
                              pl: 'Kwota poza zakresem',
                              en: 'Amount out of range'),
                          style: TextStyle(color: context.calcFail)),
                  ],
                ),
                trailing: IconButton(
                  tooltip: context.tr(pl: 'Usuń', en: 'Delete'),
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: () => _removeExtra(e),
                ),
              ),
            OutlinedButton.icon(
              key: const ValueKey('add-extra'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(kMinTapTarget)),
              onPressed: () => _editExtra(context),
              icon: const Icon(Icons.playlist_add),
              label: Text(context.tr(pl: 'Dodaj pozycję', en: 'Add item')),
            ),
          ],
        ),
      ],
    );
  }
}

class _JointCard extends StatelessWidget {
  final int index;
  final QuoteJoint joint;
  final JointResult? result;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;

  const _JointCard({
    super.key,
    required this.index,
    required this.joint,
    required this.result,
    required this.onEdit,
    required this.onDuplicate,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final r = result;
    final bad = r == null || !r.isValid;
    // Ink zamiast dekoracji Containera — fala dotknięcia ma być widoczna.
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Ink(
        decoration: BoxDecoration(
          color: context.calcCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: bad
                  ? context.calcFail.withValues(alpha: 0.6)
                  : context.calcBorder),
        ),
        child: InkWell(
          onTap: onEdit,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.calcArc.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('${joint.count}×',
                      style: TextStyle(
                          color: context.calcArc,
                          fontWeight: FontWeight.w900,
                          fontSize: 15)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(jointKindShort(joint.kind, en: en),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                      Text(jointSizeLabel(joint, en: en),
                          style: TextStyle(
                              fontSize: 12.5, color: context.calcTextSec)),
                      if (joint.label.trim().isNotEmpty)
                        Text(joint.label.trim(),
                            style: TextStyle(
                                fontSize: 12.5, color: context.calcTextSec)),
                      const SizedBox(height: 4),
                      if (bad)
                        Text(
                          (r?.problems ?? joint.problems)
                              .map((p) => jointProblemText(p, en: en))
                              .join(' · '),
                          style:
                              TextStyle(fontSize: 12, color: context.calcFail),
                        )
                      else
                        Text(
                          [
                            r.scheme.label,
                            joint.position.code,
                            '${formatQty(r.depositedKg, english: en)} kg',
                            context.tr(
                              pl: '${formatHours(r.weldHours + r.prepHours)} pracy',
                              en: '${formatHours(r.weldHours + r.prepHours)} labour',
                            ),
                          ].join('  ·  '),
                          style: TextStyle(
                              fontSize: 12, color: context.calcTextMut),
                        ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: context.tr(pl: 'Więcej', en: 'More'),
                  onSelected: (v) => switch (v) {
                    'dup' => onDuplicate(),
                    'del' => onDelete(),
                    _ => onEdit(),
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                        value: 'edit',
                        child: Text(context.tr(pl: 'Edytuj', en: 'Edit'))),
                    PopupMenuItem(
                        value: 'dup',
                        child:
                            Text(context.tr(pl: 'Duplikuj', en: 'Duplicate'))),
                    PopupMenuItem(
                        value: 'del',
                        child: Text(context.tr(pl: 'Usuń', en: 'Delete'))),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

int? _extraCost(WeldQuote quote, QuoteExtra extra) {
  try {
    return quote.rounding.cost(extra.quantity, extra.unitPrice, checked: true);
  } on QuoteAmountOverflow {
    return null;
  }
}

class _ExtraDialog extends StatefulWidget {
  final QuoteExtra? extra;
  final WeldQuote quote;
  final bool checkTotal;
  const _ExtraDialog(
      {this.extra, required this.quote, required this.checkTotal});

  @override
  State<_ExtraDialog> createState() => _ExtraDialogState();
}

class _ExtraDialogState extends State<_ExtraDialog> {
  late final QuoteExtra _e = widget.extra ?? QuoteExtra(id: const Uuid().v4());
  late final _desc = TextEditingController(text: _e.description);
  late final _qty = TextEditingController(
      text: formatQuoteInput(_e.quantity, en: AppLanguageController.isEnglish));
  late final _unit = TextEditingController(text: _e.unit);
  late final _price = TextEditingController(
      text: _e.unitPrice == 0
          ? ''
          : formatQuoteInput(_e.unitPrice,
              en: AppLanguageController.isEnglish));
  late bool _markup = _e.withMarkup;

  @override
  void dispose() {
    for (final c in [_desc, _qty, _unit, _price]) {
      c.dispose();
    }
    super.dispose();
  }

  double? get _qtyV => parseDecimal(_qty.text);
  double? get _priceV => parseDecimal(_price.text);

  // With a damaged legacy quote, allow correcting one item at a time.
  late final _otherItemsFit = tryComputeQuote(widget.quote.copyWith(extras: [
        for (final other in widget.quote.extras)
          if (other.id != _e.id) other,
      ])) !=
      null;

  (double?, double?, bool)? _lastInput;
  bool _lastOverflow = false;
  bool get _invalidAmount {
    final input = (_qtyV, _priceV, _markup);
    if (_lastInput != input) {
      _lastOverflow = _overflow;
      _lastInput = input;
    }
    return _lastOverflow;
  }

  bool get _overflow {
    if (_qtyV == null || _priceV == null) return false;
    final next =
        _e.copyWith(quantity: _qtyV, unitPrice: _priceV, withMarkup: _markup);
    final quote = widget.quote;
    if (_extraCost(quote, next) == null) return true;
    if (!widget.checkTotal && !_otherItemsFit) {
      return tryComputeQuote(
              quote.copyWith(joints: const [], extras: [next])) ==
          null;
    }
    return tryComputeQuote(quote.copyWith(extras: [
          for (final other in quote.extras)
            if (other.id != next.id) other,
          next,
        ])) ==
        null;
  }

  @override
  Widget build(BuildContext context) {
    final overflow = _invalidAmount;
    final canSave = !overflow &&
        _desc.text.trim().isNotEmpty &&
        (_qtyV ?? -1) >= 0 &&
        _priceV != null;
    InputDecoration dec(String l, {String? suffix}) => InputDecoration(
        labelText: l,
        suffixText: suffix == null ? null : ' $suffix',
        isDense: true,
        border: const OutlineInputBorder());
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      scrollable: true,
      titleTextStyle: Theme.of(context)
          .textTheme
          .titleLarge
          ?.copyWith(fontSize: 19, fontWeight: FontWeight.w700),
      title: Text(widget.extra == null
          ? context.tr(pl: 'Pozycja dodatkowa', en: 'Additional item')
          : context.tr(pl: 'Edycja pozycji', en: 'Edit item')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('extra-desc'),
            controller: _desc,
            autofocus: widget.extra == null,
            textCapitalization: TextCapitalization.sentences,
            decoration: dec(context.tr(pl: 'Opis', en: 'Description')),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                key: const ValueKey('extra-qty'),
                controller: _qty,
                minLines: 1,
                maxLines: 2,
                textInputAction: TextInputAction.done,
                keyboardType: numberKeyboard(),
                inputFormatters: numberInputFormatters(),
                decoration: dec(context.tr(pl: 'Ilość', en: 'Qty')),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: TextField(
                controller: _unit,
                decoration: dec(context.tr(pl: 'Jedn.', en: 'Unit')),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('extra-price'),
            controller: _price,
            minLines: 1,
            maxLines: 2,
            textInputAction: TextInputAction.done,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: dec(
                context.tr(pl: 'Cena jedn. netto', en: 'Unit price net'),
                suffix: 'zł'),
            onChanged: (_) => setState(() {}),
          ),
          if (overflow)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Text(
                  context.tr(
                      pl: 'Kwota poza zakresem. Sprawdź ilość i cenę.',
                      en: 'Amount out of range. Check quantity and price.'),
                  style: TextStyle(
                      color: context.calcFail, fontWeight: FontWeight.w600)),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _markup,
            onChanged: (v) => setState(() => _markup = v),
            title: Text(context.tr(
                pl: 'Doliczaj narzut i zysk', en: 'Apply overhead and profit')),
            subtitle: Text(
              context.tr(
                  pl: 'Wyłącz dla kosztów przenoszonych 1:1 (np. opłaty, '
                      'które klient zwraca bez marży).',
                  en: 'Turn off for pass-through costs (e.g. fees the client '
                      'refunds without margin).'),
              style: TextStyle(fontSize: 12, color: context.calcTextMut),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey('extra-save'),
          onPressed: canSave
              ? () => Navigator.pop(
                    context,
                    _e.copyWith(
                      description: _desc.text.trim(),
                      quantity: _qtyV,
                      unit: _unit.text.trim().isEmpty
                          ? 'szt.'
                          : _unit.text.trim(),
                      unitPrice: _priceV,
                      withMarkup: _markup,
                    ),
                  )
              : null,
          child: Text(context.tr(pl: 'Zapisz', en: 'Save')),
        ),
      ],
    );
  }
}

/// Check linked projects when opening the quote. Editing a price must not
/// trigger a scan or replace the frozen quantities of a sent quote.
class _CutStatus extends StatefulWidget {
  final WeldQuote quote;
  const _CutStatus(this.quote);

  @override
  State<_CutStatus> createState() => _CutStatusState();
}

class _CutStatusState extends State<_CutStatus> {
  late Future<Set<String>> _stale = _read();

  Set<(String, String)> _sources(WeldQuote quote) => {
        for (final j in quote.joints)
          if (j.cutOrigin case final source?)
            (source.projectId, source.revision),
      };

  Future<Set<String>> _read() async {
    final refs = _sources(widget.quote);
    final projects = await loadCutProjectsForImport(
        projectIds: refs.map((r) => r.$1).toSet());
    final latest = {
      for (final p in projects)
        if (!p.readError) p.project.id: cutQuoteRevision(p),
    };
    return {
      for (final (id, hash) in refs)
        if (latest[id] != hash) id
    };
  }

  @override
  void didUpdateWidget(_CutStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = _sources(oldWidget.quote);
    final current = _sources(widget.quote);
    if (current.length != old.length || !current.containsAll(old)) {
      _stale = _read();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Set<String>>(
        future: _stale,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox.shrink();
          }
          final stale = snapshot.data;
          if (stale != null && stale.isEmpty) return const SizedBox.shrink();
          final names = {
            for (final j in widget.quote.joints)
              if (j.cutOrigin != null &&
                  (stale == null || stale.contains(j.cutOrigin!.projectId)))
                j.label.trim().isEmpty ? 'Ø${j.odMm} mm' : j.label.trim(),
          }.join(', ');
          return QuoteNotice(
            key: const ValueKey('quote-cut-outdated'),
            adaptToDark: true,
            icon: Icons.warning_amber,
            text: context.tr(
              pl: 'Źródło CUT zmieniło się lub jest niedostępne. Przed wysłaniem oferty sprawdź pozycje: $names. Kwoty pozostały bez zmian.',
              en: 'The CUT source changed or is unavailable. Before sending, review these items: $names. Amounts are unchanged.',
            ),
          );
        },
      );
}
