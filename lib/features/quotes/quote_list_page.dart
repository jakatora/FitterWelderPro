// Wyceny spawalnicze — lista ofert: status, klient, kwota; nowa wycena,
// duplikat („jak poprzednio"), kosz z przywracaniem, „Moje stawki i firma".

import '../../widgets/account_session_popup.dart';
import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';
import 'package:uuid/uuid.dart';

import '../../database/weld_quote_dao.dart';
import '../../domain/quotes/quote_calculator.dart';
import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../services/quote_settings.dart';
import '../../theme/app_theme.dart';
import '../../widgets/help_button.dart';
import '../../utils/search_text.dart';
import 'quote_edit_page.dart';
import 'quote_help.dart';
import 'quote_settings_page.dart';
import '../../widgets/local_record_scope.dart';

/// v34: wyceny należą do konta — po zmianie konta lista startuje od nowa,
/// a odczyt i zapis idą do właściciela tej sesji.
class QuoteListPage extends StatelessWidget {
  final WeldQuoteDao? dao;
  final QuoteSettingsStore store;

  const QuoteListPage({
    super.key,
    this.dao,
    this.store = const QuoteSettingsStore(),
  });

  @override
  Widget build(BuildContext context) => LocalRecordScope(
      builder: (_, session) => _QuoteList(
          dao: dao ?? WeldQuoteDao(captureOwner: session.captureOwner),
          store: store));
}

class _QuoteList extends StatefulWidget {
  final WeldQuoteDao dao;
  final QuoteSettingsStore store;

  const _QuoteList({required this.dao, required this.store});

  @override
  State<_QuoteList> createState() => _QuoteListPageState();
}

typedef _QuoteTotals = ({int? netGrosze, int weldCount});

class _QuoteListPageState extends State<_QuoteList> {
  void _onStoreChanged() {
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
      unawaited(_load());
    }
  }

  late final WeldQuoteDao _dao = widget.dao;
  final _search = TextEditingController();
  List<WeldQuote> _all = const [];
  QuoteSettings _settings = const QuoteSettings();
  QuoteStatus? _filter;
  bool _trash = false;
  bool _loading = true;
  bool _failed = false;
  int _loadRevision = 0;
  Map<String, _QuoteTotals> _totals = const {};
  bool _openingNew = false;

  @override
  void initState() {
    super.initState();
    WeldQuoteDao.changes.addListener(_onStoreChanged);
    _search.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    WeldQuoteDao.changes.removeListener(_onStoreChanged);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    final bin = _trash;
    try {
      final settings = await widget.store.load();
      final quotes = await _dao.listAll(onlyDeleted: bin);
      if (!mounted || revision != _loadRevision) return;
      final totals = <String, _QuoteTotals>{};
      for (final quote in quotes) {
        final cost = tryComputeQuote(quote);
        totals[quote.id] =
            (netGrosze: cost?.netGrosze, weldCount: cost?.weldCount ?? 0);
      }
      setState(() {
        _settings = settings;
        _all = quotes;
        _totals = totals;
        _failed = false;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || revision != _loadRevision) return;
      setState(() {
        _all = const [];
        _failed = true;
        _loading = false;
      });
    }
  }

  List<WeldQuote> get _visible {
    final terms = _search.text.trim().toLowerCase().split(RegExp(r'\s+'));
    return _all.where((w) {
      if (!_trash && _filter != null && w.status != _filter) return false;
      if (terms.first.isEmpty) return true;
      final hay =
          [w.number, w.title, w.client, w.notes].join(' ').toLowerCase();
      final folded = foldSearchText(hay).replaceAll(' ', '');
      return terms.every((term) {
        if (hay.contains(term)) return true;
        // A non-Latin term must not turn into a match for every customer.
        if (!RegExp(r'^[a-z0-9ąćęłńóśźż./_-]+$').hasMatch(term)) return false;
        final key = foldSearchText(term).replaceAll(' ', '');
        return key.isNotEmpty && folded.contains(key);
      });
    }).toList();
  }

  void _clearFilters() {
    _search.clear();
    setState(() => _filter = null);
  }

  Future<void> _open(WeldQuote q, {int tab = 1, bool isNew = false}) async {
    await Navigator.of(context).push(ownerBoundPageRoute(
      builder: (_) => QuoteEditPage(
          quote: q,
          settings: _settings,
          initialTab: tab,
          dao: _dao,
          isNew: isNew),
    ));
    await _load();
  }

  Future<void> _new() async {
    if (_openingNew) return;
    setState(() => _openingNew = true);
    try {
      await _openNewDraft();
    } finally {
      if (mounted) setState(() => _openingNew = false);
    }
  }

  Future<void> _openNewDraft() async {
    final now = DateTime.now();
    String number;
    try {
      number = await _dao.nextNumber(now);
    } catch (_) {
      if (mounted) {
        _showFailure(context.tr(
          pl: 'Nie udało się pobrać numeru wyceny. Spróbuj ponownie.',
          en: 'Could not get the next quote number. Please try again.',
        ));
      }
      return;
    }
    final s = _settings;
    final q = WeldQuote(
      id: const Uuid().v4(),
      number: number,
      material: s.material,
      scheme: s.scheme,
      site: s.site,
      purge: s.material.purgeByDefault,
      validityDays: s.validityDays,
      rates: s.ratesFor(s.material),
      createdAt: now.millisecondsSinceEpoch,
      updatedAt: now.millisecondsSinceEpoch,
    );
    if (!mounted) return;
    await _open(q, isNew: true);
  }

  Future<void> _duplicate(WeldQuote q) async {
    late final WeldQuote copy;
    try {
      copy = await _dao.duplicate(q,
          titleSuffix: context.tr(pl: '(kopia)', en: '(copy)'));
    } catch (_) {
      if (mounted) {
        _showFailure(context.tr(
            pl: 'Nie udało się utworzyć kopii wyceny.',
            en: 'Could not duplicate the quote.'));
      }
      return;
    }
    await _load();
    if (!mounted) return;
    await _open(copy, tab: 0);
  }

  Future<void> _delete(WeldQuote q) async {
    try {
      await _dao.softDelete(q.id);
    } catch (_) {
      if (mounted) {
        _showFailure(context.tr(
            pl: 'Nie udało się przenieść wyceny do kosza.',
            en: 'Could not move the quote to the bin.'));
      }
      return;
    }
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        persist: false,
        content: Text(context.tr(
            pl: 'Wycena przeniesiona do kosza.',
            en: 'Quote moved to the bin.')),
        action: SnackBarAction(
          label: context.tr(pl: 'Cofnij', en: 'Undo'),
          onPressed: () {
            if (mounted) unawaited(_restore(q));
          },
        ),
      ));
  }

  Future<void> _restore(WeldQuote q) async {
    try {
      await _dao.restore(q.id);
    } catch (_) {
      if (mounted) {
        _showFailure(context.tr(
            pl: 'Nie udało się przywrócić wyceny.',
            en: 'Could not restore the quote.'));
      }
      return;
    }
    await _load();
  }

  void _showFailure(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openSettings() async {
    final s = await Navigator.of(context).push<QuoteSettings>(
      ownerBoundPageRoute(
          builder: (_) =>
              QuoteSettingsPage(settings: _settings, store: widget.store)),
    );
    if (mounted && s != null) setState(() => _settings = s);
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final visible = _visible;
    final filtering =
        _search.text.trim().isNotEmpty || (!_trash && _filter != null);
    final counted = filtering
        ? visible
        : visible.where((q) => q.status == QuoteStatus.accepted);
    final amounts = counted.map((q) => _totals[q.id]!.netGrosze);
    final incomplete = amounts.contains(null);
    final totalColor = incomplete ? context.calcFail : context.calcPass;
    final net = amounts
        .whereType<int>()
        .fold<BigInt>(BigInt.zero, (sum, v) => sum + BigInt.from(v));
    final amount = formatPlnTotal(net, english: en);
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(_trash
            ? context.tr(pl: 'Kosz wycen', en: 'Quote bin')
            : context.tr(pl: 'Wyceny', en: 'Quotes')),
        actions: [
          HelpButton(help: kHelpQuotes),
          IconButton(
            key: const ValueKey('quote-settings'),
            tooltip: context.tr(
                pl: 'Moje stawki i firma', en: 'My rates and company'),
            icon: const Icon(Icons.tune),
            onPressed: _loading || _failed ? null : _openSettings,
          ),
          IconButton(
            key: const ValueKey('quote-trash'),
            tooltip: _trash
                ? context.tr(pl: 'Wróć do wycen', en: 'Back to quotes')
                : context.tr(pl: 'Kosz', en: 'Bin'),
            icon: Icon(_trash ? Icons.list_alt : Icons.delete_outline),
            onPressed: () {
              setState(() {
                _trash = !_trash;
                _search.clear();
                _loading = true;
              });
              unawaited(_load());
            },
          ),
        ],
      ),
      floatingActionButton: _trash || _all.isEmpty || _loading || _failed
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('new-quote'),
              backgroundColor: kArc,
              foregroundColor: kOnArc,
              onPressed: _openingNew ? null : _new,
              icon: const Icon(Icons.add),
              label: Text(context.tr(pl: 'Nowa wycena', en: 'New quote'),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
      body: WorkspaceBody(
          child: _loading
              ? Center(child: CircularProgressIndicator(color: context.calcArc))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    if (_failed) ...[
                      Text(
                        context.tr(
                            pl: 'Nie udało się odczytać wycen z bazy.',
                            en: 'Could not read quotes from the database.'),
                        style: TextStyle(color: context.calcFail),
                      ),
                      Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () {
                              setState(() => _loading = true);
                              unawaited(_load());
                            },
                            icon: const Icon(Icons.refresh),
                            label: Text(context.tr(pl: 'Ponów', en: 'Retry')),
                          )),
                    ],
                    if (!_trash && _all.isEmpty && !_failed) ...[
                      const SizedBox(height: 12),
                      Icon(Icons.request_quote_outlined,
                          size: 56, color: context.calcTextMut),
                      const SizedBox(height: 12),
                      Text(
                        context.tr(
                            pl: 'Pierwsza wycena', en: 'Your first quote'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.tr(
                          pl: 'Dodaj spoiny i stawki, aby obliczyć koszt pracy i materiałów. Gotową ofertę zapiszesz jako PDF.',
                          en: 'Add welds and rates to calculate labour and materials. You can save the finished quote as a PDF.',
                        ),
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(color: context.calcTextSec, height: 1.45),
                      ),
                      const SizedBox(height: 16),
                      Center(
                          child: FilledButton.icon(
                        key: const ValueKey('new-quote'),
                        onPressed: _openingNew ? null : _new,
                        icon: const Icon(Icons.add),
                        label: Text(
                            context.tr(pl: 'Nowa wycena', en: 'New quote')),
                      )),
                      const SizedBox(height: 8),
                      if (_settings.company.isEmpty)
                        Center(
                            child: TextButton.icon(
                          onPressed: _loading || _failed ? null : _openSettings,
                          icon: const Icon(Icons.tune),
                          label: Text(context.tr(
                              pl: 'Ustaw stawki i dane firmy',
                              en: 'Set rates and company details')),
                        )),
                    ],
                    if (!_failed && _trash && _all.isEmpty)
                      Text(
                          context.tr(
                              pl: 'Kosz jest pusty.', en: 'The bin is empty.'),
                          style: TextStyle(color: context.calcTextSec)),
                    if (_all.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(
                          key: const ValueKey('quote-search'),
                          controller: _search,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    key: const ValueKey('quote-clear-search'),
                                    tooltip: context.tr(
                                        pl: 'Wyczyść wyszukiwanie',
                                        en: 'Clear search'),
                                    onPressed: _search.clear,
                                    icon: const Icon(Icons.close)),
                            labelText: context.tr(
                                pl: 'Szukaj w wycenach', en: 'Search quotes'),
                            hintText: context.tr(
                                pl: 'Klient, numer, przedmiot…',
                                en: 'Client, number, subject…'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      if (!_trash)
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            ChoiceChip(
                              label:
                                  Text(context.tr(pl: 'Wszystkie', en: 'All')),
                              selected: _filter == null,
                              onSelected: (_) => setState(() => _filter = null),
                            ),
                            for (final s in QuoteStatus.values) ...[
                              ChoiceChip(
                                key: ValueKey('filter-${s.code}'),
                                label: Text(en ? s.labelEn : s.labelPl),
                                selected: _filter == s,
                                onSelected: (_) => setState(
                                    () => _filter = _filter == s ? null : s),
                              ),
                            ],
                          ],
                        ),
                      const SizedBox(height: 10),
                      if (!_trash && counted.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: totalColor.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: totalColor.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                  incomplete
                                      ? Icons.error_outline
                                      : filtering
                                          ? Icons.filter_alt_outlined
                                          : Icons.handshake_outlined,
                                  color: totalColor),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  incomplete
                                      ? context.tr(
                                          pl:
                                              'Suma niedostępna. Sprawdź kwoty wycen.',
                                          en:
                                              'Total unavailable. Check quote amounts.')
                                      : filtering
                                          ? context.tr(
                                              pl:
                                                  'Wyświetlono ${visible.length} z ${_all.length} · $amount netto',
                                              en:
                                                  'Showing ${visible.length} of ${_all.length} · $amount net')
                                          : context.tr(
                                              pl: 'Przyjęte: ${counted.length} · $amount netto',
                                              en: 'Accepted: ${counted.length} · $amount net'),
                                  key: const ValueKey('quote-subtotal'),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    if (_all.isNotEmpty && visible.isEmpty)
                      ListTile(
                        title: Text(context.tr(
                            pl: 'Brak pasujących wycen',
                            en: 'No matching quotes')),
                        subtitle: Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: _clearFilters,
                              child: Text(context.tr(
                                  pl: 'Wyczyść filtry', en: 'Clear filters')),
                            )),
                      ),
                    for (final q in visible)
                      _QuoteCard(
                        key: ValueKey('quote-${q.id}'),
                        quote: q,
                        result: _totals[q.id]!,
                        trash: _trash,
                        onOpen: () => _open(q, tab: 3),
                        onDuplicate: () => _duplicate(q),
                        onDelete: () => _delete(q),
                        onRestore: () => _restore(q),
                      ),
                  ],
                )),
    );
  }
}

Color _statusColor(BuildContext context, QuoteStatus s) => switch (s) {
      QuoteStatus.draft => context.calcTextMut,
      QuoteStatus.sent => Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF9BCBFF)
          : const Color(0xFF14518A),
      QuoteStatus.accepted => context.calcPass,
      QuoteStatus.rejected => context.calcFail,
    };

class _QuoteCard extends StatelessWidget {
  final WeldQuote quote;
  final _QuoteTotals result;
  final bool trash;
  final VoidCallback onOpen;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;
  final VoidCallback onRestore;

  const _QuoteCard({
    super.key,
    required this.quote,
    required this.result,
    required this.trash,
    required this.onOpen,
    required this.onDuplicate,
    required this.onDelete,
    required this.onRestore,
  });

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final r = result;
    final d = DateTime.fromMillisecondsSinceEpoch(quote.updatedAt);
    String two(int v) => v.toString().padLeft(2, '0');
    final date = '${two(d.day)}.${two(d.month)}.${d.year}';
    final color = _statusColor(context, quote.status);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: context.calcCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: context.calcBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: trash ? null : onOpen,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            quote.number.isEmpty ? '—' : quote.number,
                            style: TextStyle(
                                fontSize: 12,
                                color: context.calcTextMut,
                                fontWeight: FontWeight.w700),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              en ? quote.status.labelEn : quote.status.labelPl,
                              style: TextStyle(
                                  fontSize: 11,
                                  color: color,
                                  fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        quote.title.trim().isEmpty
                            ? context.tr(
                                pl: 'Wycena bez nazwy', en: 'Untitled quote')
                            : quote.title.trim(),
                        style: const TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w700),
                      ),
                      if (quote.client.trim().isNotEmpty)
                        Text(quote.client.trim(),
                            style: TextStyle(
                                fontSize: 13, color: context.calcTextSec)),
                      const SizedBox(height: 6),
                      Text(
                        r.netGrosze == null
                            ? context.tr(
                                pl: 'Sprawdź kwotę · $date',
                                en: 'Check amount · $date')
                            : '${formatPln(r.netGrosze!, english: en)} ${context.tr(pl: 'netto', en: 'net')}'
                                '  ·  ${r.weldCount} ${context.tr(pl: 'spoin', en: 'welds')}'
                                '  ·  $date',
                        style: TextStyle(
                          fontSize: 13,
                          color: r.netGrosze == null
                              ? context.calcFail
                              : context.calcText,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (trash)
                        TextButton.icon(
                          key: ValueKey('restore-${quote.id}'),
                          onPressed: onRestore,
                          icon: const Icon(Icons.restore),
                          label:
                              Text(context.tr(pl: 'Przywróć', en: 'Restore')),
                        ),
                    ],
                  ),
                ),
                if (!trash)
                  PopupMenuButton<String>(
                    tooltip: context.tr(pl: 'Więcej', en: 'More'),
                    onSelected: (v) => switch (v) {
                      'dup' => onDuplicate(),
                      'del' => onDelete(),
                      _ => onOpen(),
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                          value: 'open',
                          child: Text(context.tr(pl: 'Otwórz', en: 'Open'))),
                      PopupMenuItem(
                          value: 'dup',
                          child: Text(context.tr(
                              pl: 'Duplikuj (nowa oferta)',
                              en: 'Duplicate (new quote)'))),
                      PopupMenuItem(
                          value: 'del',
                          child: Text(
                              context.tr(pl: 'Do kosza', en: 'Move to bin'))),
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
