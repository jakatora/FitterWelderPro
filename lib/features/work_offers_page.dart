import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../domain/work_offers.dart';
import '../i18n/app_language.dart';
import '../services/owned_prefs.dart';
import '../services/work_offer_store.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/number_field.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class WorkOffersPage extends StatelessWidget {
  const WorkOffersPage({super.key, this.deliver = deliverOfferCsv});
  final OfferDelivery deliver;
  @override
  Widget build(BuildContext context) => LocalRecordScope(
      builder: (_, session) => _Editor(session: session, deliver: deliver));
}

class _Editor extends StatefulWidget {
  const _Editor({required this.session, required this.deliver});
  final LocalRecordSession session;
  final OfferDelivery deliver;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final _scroll = ScrollController();
  final _fields = [
    for (int i = 0; i < 2; i++)
      {for (final f in F.values) f: TextEditingController()}
  ];
  final _mode = [PayBasis.hourly, PayBasis.hourly];
  final _expanded = [false, false], _validate = [false, false];
  OfferPeriod _period = OfferPeriod.month;
  String _currency = 'EUR';
  int _tab = 0;
  int _reset = 0;
  bool _busy = true,
      _saved = false,
      _damaged = false,
      _readFailed = false,
      _conflict = false,
      _dirty = false,
      _confirm = false;
  String? _notice;
  OfferStore? _store;
  bool get _active => mounted && widget.session.isCurrent;
  bool get _en => context.language == AppLanguage.en;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  String money(int cents) => '${offerMoney(cents, _en)} $_currency';
  WorkOffer offer(int i) => WorkOffer(
      basis: _mode[i], values: _fields[i].map((k, c) => MapEntry(k, c.text)));
  OfferPair get pair => OfferPair(offer(0), offer(1), _currency, _period);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final map in _fields) {
      for (final c in map.values) {
        c.dispose();
      }
    }
    _scroll.dispose();
    super.dispose();
  }

  void _replace(OfferPair? data) {
    _period = data?.period ?? OfferPeriod.month;
    _currency = data?.currency ?? 'EUR';
    for (int i = 0; i < 2; i++) {
      final o = i == 0 ? data?.a : data?.b;
      _alternateHours[i] = '';
      _mode[i] = o?.basis ?? PayBasis.hourly;
      for (final f in F.values) {
        _fields[i][f]!.text = o != null && o.active.contains(f) ? o[f] : '';
      }
      _expanded[i] = o != null && WorkOffer.extras.any((f) => o[f].isNotEmpty);
      _validate[i] = false;
    }
    _dirty = false;
    _saved = data != null;
    _confirm = false;
    _conflict = false;
    _readFailed = false;
    _damaged = false;
    _notice = null;
    _reset++;
    _tab = data == null ? 0 : 2;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _load() async {
    try {
      final prefs = await OwnedPrefs.instance(widget.session.captureOwner);
      final store = _store = OfferStore(prefs);
      final data = await store.load();
      if (_active) _replace(data);
    } on FormatException {
      if (_active) _damaged = true;
    } catch (_) {
      if (_active) _readFailed = true;
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _storePair(OfferPair? value) async {
    if (_busy || !_active || _store == null) return;
    setState(() {
      _busy = true;
      _notice = null;
      _confirm = false;
    });
    try {
      await _store!.write(value);
      if (!_active) return;
      _replace(value);
      _notice = value == null
          ? tr('Wyczyszczono porównanie.', 'Comparison cleared.')
          : tr('Zapisano na tym urządzeniu.', 'Saved on this device.');
    } on OfferChanged {
      if (_active) {
        _conflict = true;
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    } catch (_) {
      if (_active && _scroll.hasClients) _scroll.jumpTo(0);
      if (_active) {
        _notice = tr('Nie udało się zapisać zmiany. Spróbuj ponownie.',
            'Could not save the change. Try again.');
      }
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _export(OfferPair value) async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final result = await widget.deliver(offerCsv(value, _en),
          () => _active && ModalRoute.of(context)?.isCurrent == true);
      if (!_active) return;
      _notice = switch (result.status) {
        ShareResultStatus.success =>
          tr('Przekazano plik CSV.', 'CSV handed off.'),
        ShareResultStatus.dismissed =>
          tr('Anulowano udostępnianie.', 'Sharing cancelled.'),
        ShareResultStatus.unavailable => tr(
            'Nie można potwierdzić udostępnienia.',
            'Sharing could not be confirmed.'),
      };
    } catch (_) {
      if (_active) {
        _notice =
            tr('Nie udało się udostępnić CSV.', 'Could not share the CSV.');
      }
    } finally {
      if (_active) {
        setState(() => _busy = false);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    }
  }

  bool _dialogOpen = false;
  final _alternateHours = ['', ''];

  Future<void> _exit() async {
    if (_busy || !_active || !_dirty || _dialogOpen) return;
    FocusScope.of(context).unfocus();
    _dialogOpen = true;
    final canSave = !_readFailed &&
        !_damaged &&
        !_conflict &&
        pair.a.total != null &&
        pair.b.total != null;
    try {
      final result = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
                  scrollable: true,
                  insetPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
                  title: Text(tr('Niezapisane zmiany', 'Unsaved changes')),
                  content: Text(_saved
                      ? tr(
                          'Jeśli wyjdziesz bez zapisu, zachowasz poprzednie porównanie.',
                          'Leaving without saving keeps the previous comparison.')
                      : tr('Jeśli wyjdziesz bez zapisu, stracisz wpisane dane.',
                          'Leaving without saving discards your entries.')),
                  actions: [
                    TextButton(
                        key: const Key('offer-stay'),
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(tr('Wróć', 'Keep editing'))),
                    TextButton(
                        key: const Key('offer-discard'),
                        onPressed: () => Navigator.pop(ctx, 'discard'),
                        child: Text(tr('Porzuć zmiany', 'Discard edits'))),
                    if (canSave)
                      FilledButton(
                          key: const Key('offer-save-exit'),
                          onPressed: () => Navigator.pop(ctx, 'save'),
                          child: Text(tr('Zapisz i wyjdź', 'Save and exit'))),
                  ]));
      if (!_active || result == null) return;
      if (result == 'save') {
        await _storePair(pair);
        if (!_active || _dirty) return;
      }
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } finally {
      _dialogOpen = false;
    }
  }

  Future<void> _changeCurrency(String? next) async {
    if (next == null || next == _currency || !_active || _busy || _dialogOpen) {
      return;
    }
    const amounts = [
      F.rate,
      F.extraRate,
      F.diRate,
      F.weldRate,
      F.allowance,
      F.lodging,
      F.travel,
      F.other
    ];
    if (_fields.any(
        (fields) => amounts.any((f) => fields[f]!.text.trim().isNotEmpty))) {
      _dialogOpen = true;
      try {
        final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    scrollable: true,
                    insetPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 20),
                    title: Text(tr('Zmienić walutę?', 'Change currency?')),
                    content: Text(tr(
                        'Kwoty w obu ofertach pozostaną takie same. Zmienisz tylko oznaczenie z $_currency na $next.',
                        'Amounts in both offers will stay the same. Only the currency label changes from $_currency to $next.')),
                    actions: [
                      TextButton(
                          key: const Key('offer-currency-cancel'),
                          onPressed: () => Navigator.pop(ctx, false),
                          child: Text(tr('Anuluj', 'Cancel'))),
                      FilledButton(
                          key: const Key('offer-currency-confirm'),
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(tr('Zmień na $next', 'Use $next'))),
                    ]));
        if (!_active || confirmed != true) return;
      } finally {
        _dialogOpen = false;
      }
    }
    _edit(() => _currency = next);
  }

  void _edit([VoidCallback? change]) {
    setState(() {
      change?.call();
      _notice = null;
      _dirty = true;
      _confirm = false;
    });
  }

  void _go(int index, {bool check = false}) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (check) _validate[_tab] = true;
      if (index == 2) {
        for (var i = 0; i < 2; i++) {
          if (offer(i).total == null) {
            _validate[i] = true;
            index = i;
            break;
          }
        }
      }
      if (check && offer(_tab).total == null) index = _tab;
      if (index < 2 &&
          _validate[index] &&
          WorkOffer.extras.any((f) => offer(index).issue(f, _en) != null)) {
        _expanded[index] = true;
        _reset++;
      }
      _tab = index;
      _notice = null;
      _confirm = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _title(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium));
  Widget _input(int i, F f, WorkOffer o) {
    final error = _validate[i] || o[f].isNotEmpty ? o.issue(f, _en) : null;
    final hint = switch (f) {
      F.country => tr('np. Holandia', 'e.g. Netherlands'),
      F.method => tr('np. TIG 141', 'e.g. TIG 141'),
      F.extraRate =>
        tr('Z dodatkiem, nie sam dodatek', 'Including the premium'),
      _ => null,
    };
    return Padding(
        padding: const EdgeInsets.only(bottom: 13),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(f.label(_en, _mode[i]),
              style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 5),
          TextField(
              key: ValueKey('offer-$i-${f.name}'),
              controller: _fields[i][f],
              readOnly: _busy,
              keyboardType: f.text
                  ? TextInputType.text
                  : numberKeyboard(decimal: !f.count),
              inputFormatters:
                  f.text ? null : numberInputFormatters(decimal: !f.count),
              maxLength: f.text ? 60 : null,
              textInputAction: TextInputAction.next,
              onChanged: (_) => _edit(),
              decoration: InputDecoration(
                  counterText: '',
                  hintText: hint,
                  hintMaxLines: 2,
                  suffixText: f.text || f.count
                      ? null
                      : switch (f) {
                          F.hours || F.extraHours => 'h',
                          F.diCount => 'DI',
                          _ => _currency
                        },
                  errorText: error,
                  errorMaxLines: 4)),
        ]));
  }

  Widget _inputs(int i, List<F> fields, WorkOffer o) {
    return LayoutBuilder(builder: (context, c) {
      final two =
          c.maxWidth >= 460 && MediaQuery.textScalerOf(context).scale(14) <= 18;
      return Wrap(spacing: 16, children: [
        for (final f in fields)
          SizedBox(
              width: two ? (c.maxWidth - 16) / 2 : c.maxWidth,
              child: _input(i, f, o))
      ]);
    });
  }

  Widget _summary(String label, String number, {bool main = false}) {
    final theme = Theme.of(context);
    return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: main
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.surfaceContainerLow),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: theme.textTheme.bodyMedium?.copyWith(
                  color: main
                      ? theme.colorScheme.onPrimaryContainer
                      : theme.colorScheme.onSurface)),
          const SizedBox(height: 4),
          FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(number,
                  maxLines: 1,
                  style: theme.textTheme.titleLarge?.copyWith(
                      color: main
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onSurface))),
        ]));
  }

  Widget _form(int i) {
    final o = offer(i);
    final totals = o.total;
    final hasError = WorkOffer.extras.any((f) => o.issue(f, _en) != null);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (i == 0) ...[
        _title(tr('Wspólne dla obu ofert', 'Use for both offers')),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final p in OfferPeriod.values)
            ChoiceChip(
                label: Text(periodName(p, _en)),
                selected: _period == p,
                onSelected: (_) {
                  if (_period != p) _edit(() => _period = p);
                }),
        ]),
        Row(children: [
          Expanded(child: Text(tr('Waluta obu ofert', 'Currency for both'))),
          DropdownButton<String>(
              key: const Key('offer-currency'),
              value: _currency,
              items: [
                for (final v in offerCurrencies)
                  DropdownMenuItem(value: v, child: Text(v))
              ],
              onChanged: _changeCurrency),
        ]),
        Text(tr(
            'Wpisz kwoty za taki sam okres, w jednej walucie. Zmiana waluty nie przelicza stawek.',
            'Use the same period and currency. Changing the currency does not convert amounts.')),
      ],
      _title(
          '${i == 0 ? "A" : "B"}  ·  ${periodName(_period, _en)}  ·  $_currency'),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final m in PayBasis.values)
          ChoiceChip(
              key: ValueKey('basis-$i-${m.name}'),
              label: Text(basisName(m, _en)),
              selected: o.basis == m,
              onSelected: (_) {
                if (o.basis == m) return;
                FocusScope.of(context).unfocus();
                _edit(() {
                  if (m == PayBasis.hourly || o.basis == PayBasis.hourly) {
                    final hours = _fields[i][F.hours]!;
                    final previous = hours.text;
                    hours.text = _alternateHours[i];
                    _alternateHours[i] = previous;
                  }
                  _mode[i] = m;
                  _validate[i] = false;
                });
              }),
      ]),
      if (o.basis != PayBasis.hourly)
        Text(tr(
            'Wpisz planowaną produkcję za cały okres. Godziny służą tylko do obliczenia stawki efektywnej.',
            'Enter expected output for the whole period. Hours are used only for the effective rate.')),
      const SizedBox(height: 12),
      _inputs(i, o.core.take(4).toList(), o),
      if (o.basis == PayBasis.hourly)
        Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(tr(
                'Nadgodziny wpisz osobno. Jeśli ich nie ma, zostaw oba pola puste.',
                'Enter overtime separately. Leave both fields blank for none.'))),
      _inputs(i, o.core.skip(4).toList(), o),
      Card(
          margin: EdgeInsets.zero,
          child: ExpansionTile(
              key: ValueKey('offer-extras-$i-$_reset'),
              initiallyExpanded: _expanded[i] || hasError && _validate[i],
              onExpansionChanged: (v) => _expanded[i] = v,
              title: Text(tr('Diety i koszty', 'Allowances and costs')),
              subtitle: Text(hasError
                  ? tr('Sprawdź dane', 'Check values')
                  : totals == null ||
                          (totals.allowances == 0 && totals.costs == 0)
                      ? tr(
                          'Noclegi, dojazdy i inne', 'Lodging, travel and more')
                      : [
                          if (totals.allowances > 0)
                            '+${money(totals.allowances)}',
                          if (totals.costs > 0) '−${money(totals.costs)}'
                        ].join('   ')),
              childrenPadding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              children: [
                Text(tr(
                    'Tylko koszty, które ponosisz. Puste pola liczymy jako zero.',
                    'Only include costs you pay. Blanks count as zero.')),
                const SizedBox(height: 12),
                _inputs(i, WorkOffer.extras, o)
              ])),
      const SizedBox(height: 14),
      if (totals != null) ...[
        _summary(tr('Po kosztach', 'After costs'), money(totals.balance),
            main: true),
        const SizedBox(height: 8),
        Text('${money(totals.hourly)}/h · ${offerNote(_en)}'),
      ] else if (_validate[i])
        Text(tr('Uzupełnij zaznaczone pola.', 'Check the marked fields.'),
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
      const SizedBox(height: 16),
      FilledButton(
          key: const Key('offer-next'),
          onPressed: () =>
              _go(i == 0 && offer(1).total == null ? 1 : 2, check: true),
          child: Text(i == 0 && offer(1).total == null
              ? tr('Przejdź do oferty B', 'Enter offer B')
              : tr('Porównaj', 'Compare'))),
    ]);
  }

  Widget _results(OfferPair p) {
    final rows = offerRows(p, _en);
    final diff = rows.first.a - rows.first.b;
    final per = rows[1].a - rows[1].b;
    String lead(int delta) => delta == 0
        ? tr('Tyle samo', 'Equal')
        : '${delta > 0 ? 'A' : 'B'}   +${money(delta.abs())}';
    final theme = Theme.of(context);
    String label(WorkOffer offer) => [
          offer[F.country],
          offer[F.method],
          basisName(offer.basis, _en)
        ].where((s) => s.isNotEmpty).join(' · ');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title('${periodName(_period, _en)}  ·  $_currency'),
      _summary(tr('Różnica po kosztach', 'Difference after costs'), lead(diff),
          main: true),
      const SizedBox(height: 8),
      _summary(tr('Różnica na godzinę', 'Difference per hour'), lead(per)),
      const SizedBox(height: 10),
      Text(offerNote(_en)),
      if (diff * per.sign < 0) ...[
        const SizedBox(height: 6),
        Text(
            tr('Inna oferta wygrywa za cały okres, a inna za godzinę. Sprawdź liczbę godzin.',
                'The higher total and higher hourly rate belong to different offers. Check the hours.'),
            style: theme.textTheme.titleSmall),
      ],
      if (rows.first.a < 0 || rows.first.b < 0) ...[
        const SizedBox(height: 6),
        Text(
            tr('Ujemny wynik oznacza, że koszty przewyższają przychód.',
                'A negative result means costs exceed income.'),
            style: TextStyle(color: theme.colorScheme.error)),
      ],
      const Divider(height: 24),
      Text('A   ${label(p.a)}', style: theme.textTheme.titleSmall),
      const SizedBox(height: 6),
      Text('B   ${label(p.b)}', style: theme.textTheme.titleSmall),
      const SizedBox(height: 10),
      for (final (index, row) in rows.indexed)
        Container(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
            color: index.isEven ? theme.colorScheme.surfaceContainerLow : null,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(row.label, style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              LayoutBuilder(builder: (context, constraints) {
                final longest = offerMoney(row.a, _en).length >
                        offerMoney(row.b, _en).length
                    ? offerMoney(row.a, _en)
                    : offerMoney(row.b, _en);
                final minWidth = MediaQuery.textScalerOf(context).scale(16) *
                    (longest.length * .56 + 1.6);
                final half = (constraints.maxWidth - 8) / 2;
                return Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final (letter, value) in [('A', row.a), ('B', row.b)])
                    SizedBox(
                        width: half >= minWidth ? half : constraints.maxWidth,
                        child: Text('$letter   ${offerMoney(value, _en)}',
                            key: ValueKey('result-$index-$letter'),
                            style: index < 2
                                ? theme.textTheme.titleMedium
                                : theme.textTheme.bodyLarge)),
                ]);
              })
            ])),
      const SizedBox(height: 16),
      Text(tr(
          'Zapis obejmuje jedną parę ofert na tym urządzeniu. Plik CSV zawiera również wpisane dane.',
          'One pair of offers is stored on this device. The CSV also contains your inputs.')),
      const SizedBox(height: 12),
      if (!_damaged && !_readFailed && !_conflict)
        FilledButton.icon(
            key: const Key('offer-save'),
            onPressed: _dirty || !_saved ? () => _storePair(p) : null,
            icon: const Icon(Icons.save_outlined),
            label: Text(_saved && !_dirty
                ? tr('Zapisano', 'Saved')
                : _saved
                    ? tr('Zapisz zmiany', 'Save changes')
                    : tr('Zapisz porównanie', 'Save comparison'))),
      const SizedBox(height: 8),
      OutlinedButton.icon(
          key: const Key('offer-export'),
          onPressed: () => _export(p),
          icon: const Icon(Icons.share_outlined),
          label: Text(tr('Udostępnij CSV', 'Share CSV'))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = [
      tr('Oferta A', 'Offer A'),
      tr('Oferta B', 'Offer B'),
      tr('Wynik', 'Result')
    ];
    return PopScope<Object?>(
        canPop: !_dirty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _exit();
        },
        child: Scaffold(
            appBar: workshopAppBar(context,
                feedbackId: 'work_offers',
                title: Text(tr('Oferty pracy', 'Job offers'))),
            body: SafeArea(
                child: WorkspaceBody(
                    maxWidth: 680,
                    child: AbsorbPointer(
                        absorbing: _busy,
                        child: SingleChildScrollView(
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (_busy) const LinearProgressIndicator(),
                                  if (!_busy || _store != null) ...[
                                    Wrap(spacing: 8, runSpacing: 6, children: [
                                      for (int i = 0; i < 3; i++)
                                        ChoiceChip(
                                            key: ValueKey('offer-tab-$i'),
                                            labelPadding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 3),
                                            label: Text(entries[i]),
                                            selected: _tab == i,
                                            showCheckmark: false,
                                            onSelected: (_) => _go(i)),
                                    ]),
                                    if (_readFailed ||
                                        _conflict ||
                                        _damaged) ...[
                                      const SizedBox(height: 10),
                                      Text(
                                          _damaged
                                              ? tr(
                                                  'Zapis jest uszkodzony. Nie nadpiszemy go. Możesz go usunąć poniżej.',
                                                  'The saved pair is damaged. It will not be overwritten. You can delete it below.')
                                              : _conflict
                                                  ? tr(
                                                      'Zapis zmienił się w innym oknie. Przed wczytaniem możesz wyeksportować swoje dane.',
                                                      'Another window changed the saved comparison. Export your edits before reloading.')
                                                  : tr(
                                                      'Nie udało się odczytać zapisu. Porównanie działa bez zapisu.',
                                                      'Could not read the saved pair. You can still compare without saving.'),
                                          style: TextStyle(
                                              color: theme.colorScheme.error)),
                                      if (!_damaged)
                                        OutlinedButton(
                                            onPressed: () {
                                              setState(() => _busy = true);
                                              _load();
                                            },
                                            child: Text(_dirty
                                                ? tr('Wczytaj i porzuć zmiany',
                                                    'Reload and discard edits')
                                                : tr('Ponów odczyt',
                                                    'Retry loading'))),
                                    ],
                                    if (_notice != null)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(top: 10),
                                          child: Semantics(
                                              liveRegion: true,
                                              child: Text(_notice!,
                                                  style: theme
                                                      .textTheme.titleSmall))),
                                    if (_tab == 2)
                                      _results(pair)
                                    else
                                      _form(_tab),
                                    if (_saved || _dirty || _damaged) ...[
                                      const SizedBox(height: 10),
                                      if (!_confirm)
                                        TextButton(
                                            key: const Key('offer-clear'),
                                            onPressed: () =>
                                                setState(() => _confirm = true),
                                            child: Text(tr('Wyczyść porównanie',
                                                'Clear comparison')))
                                      else ...[
                                        Text(tr(
                                            'Usunąć oba formularze i lokalny zapis tej pary?',
                                            'Clear both forms and this saved comparison?')),
                                        Wrap(spacing: 12, children: [
                                          OutlinedButton(
                                              key: const Key('offer-keep'),
                                              onPressed: () => setState(
                                                  () => _confirm = false),
                                              child:
                                                  Text(tr('Zachowaj', 'Keep'))),
                                          TextButton(
                                              key: const Key('offer-delete'),
                                              onPressed: () {
                                                if (_saved || _damaged) {
                                                  _storePair(null);
                                                } else {
                                                  setState(
                                                      () => _replace(null));
                                                }
                                              },
                                              child:
                                                  Text(tr('Usuń', 'Delete'))),
                                        ])
                                      ]
                                    ]
                                  ]
                                ])))))));
  }
}
